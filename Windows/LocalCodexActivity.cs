using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ChatGPTUsage.Windows;

internal sealed class LocalCodexActivity
{
    internal sealed record Model(string Name, long Tokens);

    private readonly Dictionary<string, long> tokensByModel = new(StringComparer.Ordinal);
    private DateTimeOffset? newestRequest;
    private double? cost;
    private bool hasUnpricedRequests;

    public int Requests { get; private set; }
    public string? NewestModel { get; private set; }
    public long Tokens { get; private set; }
    public double? EstimatedCost => Requests == 0 ? null : cost;
    public bool IsCostPartial => EstimatedCost.HasValue && hasUnpricedRequests;
    public IReadOnlyList<Model> Models => tokensByModel.OrderByDescending(item => item.Value)
        .ThenBy(item => item.Key, StringComparer.Ordinal).Select(item => new Model(item.Key, item.Value)).ToArray();

    internal void Merge(LocalCodexActivity other)
    {
        Requests += other.Requests;
        Tokens += Math.Min(other.Tokens, long.MaxValue - Tokens);
        foreach (var (model, amount) in other.tokensByModel)
        {
            var prior = tokensByModel.GetValueOrDefault(model);
            tokensByModel[model] = prior + Math.Min(amount, long.MaxValue - prior);
        }
        if (other.newestRequest is { } date && (newestRequest is null || date >= newestRequest))
        {
            newestRequest = date;
            NewestModel = other.NewestModel;
        }
        if (other.EstimatedCost is { } estimate) cost = (cost ?? 0) + estimate;
        hasUnpricedRequests |= other.hasUnpricedRequests;
    }

    private void Record(TokenUsage usage, string? model, DateTimeOffset date)
    {
        var label = model ?? "Unknown model";
        var prior = tokensByModel.GetValueOrDefault(label);
        tokensByModel[label] = prior + Math.Min(usage.TotalTokens, long.MaxValue - prior);
        Tokens += Math.Min(usage.TotalTokens, long.MaxValue - Tokens);
        Requests++;
        if (newestRequest is null || date >= newestRequest)
        {
            newestRequest = date;
            NewestModel = model;
        }
        if (usage.Estimate(label) is { } estimate) cost = (cost ?? 0) + estimate;
        else hasUnpricedRequests = true;
    }

    internal sealed class SessionLog
    {
        internal Dictionary<DateOnly, LocalCodexActivity> Days { get; } = [];
        internal bool HasFutureRecords { get; private set; }
        private string? model;
        private long? previousTotal;

        internal void Ingest(ReadOnlySpan<byte> line, DateOnly start, DateTimeOffset now, TimeZoneInfo zone)
        {
            if (line.IndexOf("\"turn_context\""u8) < 0 && line.IndexOf("\"token_count\""u8) < 0) return;
            SessionEvent? item;
            try { item = JsonSerializer.Deserialize<SessionEvent>(line); }
            catch (JsonException) { return; }
            if (item?.Payload is not { } payload) return;
            if (item.Type == "turn_context")
            {
                model = payload.Model is { Length: > 0 and <= 80 } name ? name : null;
                return;
            }

            if (item.Type != "event_msg" || payload.Type != "token_count" ||
                payload.Info is not { Total: { } total, Last: { TotalTokens: > 0 } usage } ||
                !DateTimeOffset.TryParse(item.Timestamp, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var date)) return;
            // Repeated cumulative totals can be emitted with quota changes and do not add a request.
            if (previousTotal is { } previous && total.TotalTokens <= previous) return;
            previousTotal = total.TotalTokens;
            if (date > now)
            {
                HasFutureRecords = true;
                return;
            }
            var day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(date, zone).DateTime);
            if (day < start) return;
            if (!Days.TryGetValue(day, out var activity)) Days[day] = activity = new LocalCodexActivity();
            activity.Record(usage, model, date);
        }
    }

    private sealed record SessionEvent(
        [property: JsonPropertyName("timestamp")] string? Timestamp,
        [property: JsonPropertyName("type")] string? Type,
        [property: JsonPropertyName("payload")] EventPayload? Payload);

    private sealed record EventPayload(
        [property: JsonPropertyName("type")] string? Type,
        [property: JsonPropertyName("model")] string? Model,
        [property: JsonPropertyName("info")] TokenInfo? Info);

    private sealed record TokenInfo(
        [property: JsonPropertyName("total_token_usage")] TokenSummary? Total,
        [property: JsonPropertyName("last_token_usage")] TokenUsage? Last);

    private sealed record TokenSummary([property: JsonPropertyName("total_tokens")] long TotalTokens);

    private sealed record TokenUsage(
        [property: JsonPropertyName("total_tokens")] long TotalTokens,
        [property: JsonPropertyName("input_tokens")] long? Input,
        [property: JsonPropertyName("cached_input_tokens")] long? Cached,
        [property: JsonPropertyName("output_tokens")] long? Output)
    {
        public double? Estimate(string model)
        {
            // Match the Mac dashboard's Standard API estimate. Unpriced models stay unpriced.
            (double Input, double Cached, double Output, bool HasLongRate)? rates = model switch
            {
                "gpt-6.3-astra" or "gpt-6.2-astra" => (8, .4, 40, true),
                "gpt-6-astra" => (10, 1, 50, true),
                "gpt-6.2-sol" or "gpt-6.1-sol" => (2, .1, 10, true),
                "gpt-6-sol" => (2, .2, 10, true),
                "gpt-6.1-terra" => (1, .05, 5, true),
                "gpt-6-luna" => (.1, .01, .5, true),
                "gpt-5.6-sol" or "gpt-5.6" or "gpt-5.5" or "gpt-5.5-2026-04-23" => (5, .5, 30, true),
                "gpt-5.6-terra" => (2, .2, 12, true),
                "gpt-5.6-luna" => (.2, .02, 1.2, true),
                "gpt-5.4" or "gpt-5.4-2026-03-05" => (2.5, .25, 15, true),
                "gpt-5.4-mini" or "gpt-5.4-mini-2026-03-17" => (.75, .075, 4.5, false),
                "gpt-5.3-codex" => (1.75, .175, 14, false),
                _ => null,
            };
            if (rates is not { } rate || Input is not (>= 0) || Cached is not (>= 0) ||
                Cached > Input || Output is not (>= 0)) return null;
            var longContext = rate.HasLongRate && Input > 272_000;
            return ((Input - Cached) * rate.Input * (longContext ? 2 : 1) +
                Cached * rate.Cached * (longContext ? 2 : 1) +
                Output * rate.Output * (longContext ? 1.5 : 1)) / 1_000_000;
        }
    }
}


internal sealed record LocalCodexHistory(
    LocalCodexHistory.Activity? Today, IReadOnlyList<LocalCodexHistory.Day> Days, bool IsPartial)
{
    internal sealed record Activity(long Tokens, int Requests, string? NewestModel,
        double? EstimatedCost, IReadOnlyList<LocalCodexActivity.Model> Models, bool IsCostPartial = false);
    internal sealed record Day(DateOnly Date, long? Tokens);

    internal bool CanRestore() => !IsPartial && Days is { Count: 7 } &&
        Days.All(day => day is not null && day.Tokens is null or >= 0) &&
        (Today is null || (Today.Models is not null &&
            Today.Models.All(model => model is { Name.Length: > 0, Tokens: >= 0 })));

    private static readonly LocalCodexLogIndex Index = new();

    internal static string Home
    {
        get
        {
            var customHome = Environment.GetEnvironmentVariable("CODEX_HOME");
            return customHome is not null && Path.IsPathFullyQualified(customHome)
                ? customHome : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        }
    }

    public static LocalCodexHistory? ReadRecent() => Index.Read(Home, DateTimeOffset.Now, TimeZoneInfo.Local);
}

internal sealed class LocalCodexLogIndex
{
    private sealed record LogFile(string Path, long Size, DateTime Modified, DateTime Created);

    private sealed class Entry(LogFile file)
    {
        public LogFile File = file;
        public LocalCodexActivity.SessionLog Log { get; } = new();
        public long Offset;
        public bool NeedsRetry;
    }

    private const int ChunkSize = 256 * 1024;
    private const int RecordLimit = 2 * 1024 * 1024;
    private readonly object gate = new();
    private readonly Dictionary<string, Entry> entries = new(StringComparer.OrdinalIgnoreCase);
    private string? previousHome;
    private TimeZoneInfo? previousZone;
    private DateOnly? earliestDay;

    internal LocalCodexHistory? Read(string home, DateTimeOffset now, TimeZoneInfo zone)
    {
        lock (gate)
        {
            var today = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, zone).DateTime);
            var start = today.AddDays(-6);
            if (!string.Equals(home, previousHome, StringComparison.OrdinalIgnoreCase) ||
                !zone.Equals(previousZone) || start < earliestDay)
                entries.Clear();
            previousHome = home;
            previousZone = zone;
            earliestDay = start;

            var startTime = start.ToDateTime(TimeOnly.MinValue);
            var (files, partial) = FindLogs(home, new DateTimeOffset(startTime, zone.GetUtcOffset(startTime)));
            foreach (var id in entries.Keys.Where(id => !files.ContainsKey(id)).ToArray()) entries.Remove(id);
            var totals = new Dictionary<DateOnly, LocalCodexActivity>();
            foreach (var (id, file) in files)
            {
                var entry = entries.GetValueOrDefault(id) ?? new Entry(file);
                var previous = entry.File;
                var changed = previous.Modified != file.Modified || previous.Size != file.Size;
                if (!string.Equals(previous.Path, file.Path, StringComparison.OrdinalIgnoreCase) ||
                    previous.Created != file.Created || file.Size < previous.Size ||
                    (file.Size == previous.Size && changed) || entry.Log.HasFutureRecords)
                    entry = new Entry(file);

                if (entry.Offset == 0 || changed || entry.NeedsRetry)
                {
                    entry.NeedsRetry = false;
                    try { Scan(file, entry, start, now, zone); }
                    catch (IOException) { entry.NeedsRetry = true; }
                    catch (UnauthorizedAccessException) { entry.NeedsRetry = true; }
                }

                entry.File = file;
                foreach (var day in entry.Log.Days.Keys.Where(day => day < start).ToArray()) entry.Log.Days.Remove(day);
                entries[id] = entry;
                partial |= entry.NeedsRetry;
                foreach (var (date, activity) in entry.Log.Days)
                {
                    if (!totals.TryGetValue(date, out var dailyTotal)) totals[date] = dailyTotal = new LocalCodexActivity();
                    dailyTotal.Merge(activity);
                }
            }

            if (totals.Count == 0 && !partial) return null;
            var days = Enumerable.Range(0, 7).Select(index => start.AddDays(index))
                .Select(date => new LocalCodexHistory.Day(date, totals.GetValueOrDefault(date)?.Tokens ?? (partial ? null : 0)))
                .ToArray();
            var todayActivity = totals.TryGetValue(today, out var current)
                ? new LocalCodexHistory.Activity(current.Tokens, current.Requests, current.NewestModel,
                    current.EstimatedCost, current.Models, current.IsCostPartial)
                : partial ? null : new LocalCodexHistory.Activity(0, 0, null, null, []);
            return new LocalCodexHistory(todayActivity, days, partial);
        }
    }

    private static (Dictionary<string, LogFile> Files, bool IsPartial) FindLogs(string home, DateTimeOffset start)
    {
        var files = new Dictionary<string, LogFile>(StringComparer.OrdinalIgnoreCase);
        var partial = false;
        foreach (var folder in new[] { "sessions", "archived_sessions" })
        {
            try
            {
                var options = new EnumerationOptions
                {
                    RecurseSubdirectories = true,
                    AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden,
                    IgnoreInaccessible = false,
                };
                foreach (var file in new DirectoryInfo(Path.Combine(home, folder)).EnumerateFiles("*.jsonl", options))
                {
                    if (file.LastWriteTimeUtc < start.UtcDateTime || file.Length <= 0) continue;
                    var name = Path.GetFileNameWithoutExtension(file.Name);
                    // An archived rollout can share its session ID with an active file.
                    var key = name.StartsWith("rollout-", StringComparison.Ordinal) && name.Length >= 36 &&
                        Guid.TryParse(name.AsSpan(name.Length - 36), out var id) ? id.ToString() : file.FullName;
                    if (files.TryGetValue(key, out var existing) && existing.Size >= file.Length) continue;
                    files[key] = new LogFile(file.FullName, file.Length, file.LastWriteTimeUtc, file.CreationTimeUtc);
                }
            }
            catch (DirectoryNotFoundException) { }
            catch (IOException) { partial = true; }
            catch (UnauthorizedAccessException) { partial = true; }
        }
        return (files, partial);
    }

    private static void Scan(LogFile file, Entry entry, DateOnly start, DateTimeOffset now, TimeZoneInfo zone)
    {
        using var stream = new FileStream(file.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var pending = new MemoryStream();
        var buffer = new byte[ChunkSize];
        var position = entry.Offset;
        stream.Seek(position, SeekOrigin.Begin);
        var oversized = false;

        // Commit only completed JSONL records. An append can finish the last record on a later scan.
        while (position < file.Size)
        {
            var count = stream.Read(buffer, 0, (int)Math.Min(buffer.Length, file.Size - position));
            if (count == 0) throw new EndOfStreamException();
            var chunk = buffer.AsSpan(0, count);
            var first = 0;
            while (chunk[first..].IndexOf((byte)'\n') is var length && length >= 0)
            {
                var line = chunk.Slice(first, length);
                if (!oversized && pending.Length + length <= RecordLimit)
                {
                    if (pending.Length == 0) entry.Log.Ingest(line, start, now, zone);
                    else
                    {
                        pending.Write(line);
                        entry.Log.Ingest(pending.GetBuffer().AsSpan(0, (int)pending.Length), start, now, zone);
                    }
                }
                pending.SetLength(0);
                oversized = false;
                first += length + 1;
                entry.Offset = position + first;
            }
            if (!oversized)
            {
                if (pending.Length + count - first <= RecordLimit) pending.Write(chunk[first..]);
                else
                {
                    oversized = true;
                    pending.SetLength(0);
                }
            }
            position += count;
        }
    }
}
