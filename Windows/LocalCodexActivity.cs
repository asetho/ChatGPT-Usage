using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ChatGPTUsage.Windows;

internal sealed class LocalCodexActivity
{
    internal sealed record Model(string Name, long Tokens);

    private const int FileBudget = 8 * 1024 * 1024;
    private const int TotalBudget = 4 * FileBudget;
    private readonly Dictionary<string, long> tokensByModel = new(StringComparer.Ordinal);
    private DateTimeOffset? newestRequest;
    private double? cost = 0;

    public int Requests { get; private set; }
    public string? NewestModel { get; private set; }
    public bool IsPartial { get; private set; }
    public double? EstimatedCost => IsPartial || Requests == 0 ? null : cost;
    public IReadOnlyList<Model> Models => tokensByModel.OrderByDescending(item => item.Value)
        .ThenBy(item => item.Key, StringComparer.Ordinal).Select(item => new Model(item.Key, item.Value)).ToArray();

    public static LocalCodexActivity? ReadToday()
    {
        var customHome = Environment.GetEnvironmentVariable("CODEX_HOME");
        var home = customHome is not null && Path.IsPathFullyQualified(customHome)
            ? customHome : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        return Read(Path.Combine(home, "sessions"), DateTimeOffset.Now);
    }

    internal static LocalCodexActivity? Read(string sessions, DateTimeOffset now)
    {
        var start = new DateTimeOffset(now.Date, TimeZoneInfo.Local.GetUtcOffset(now.Date));
        var result = new LocalCodexActivity();
        var files = new List<FileInfo>();
        for (var day = 0; day < 7; day++)
        {
            var folder = Path.Combine(sessions, start.AddDays(-day).ToString("yyyy/MM/dd", CultureInfo.InvariantCulture));
            try
            {
                files.AddRange(new DirectoryInfo(folder).EnumerateFiles("*.jsonl", new EnumerationOptions
                {
                    AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden,
                    IgnoreInaccessible = false,
                }).Where(file => file.LastWriteTimeUtc >= start.UtcDateTime && file.Length > 0));
            }
            catch (DirectoryNotFoundException) { }
            catch (IOException) { result.IsPartial = true; }
            catch (UnauthorizedAccessException) { result.IsPartial = true; }
        }

        var remaining = TotalBudget;
        foreach (var file in files.OrderByDescending(file => file.LastWriteTimeUtc))
        {
            if (remaining == 0)
            {
                result.IsPartial = true;
                break;
            }

            try
            {
                using var stream = new FileStream(file.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var fileLength = stream.Length;
                var length = (int)Math.Min(fileLength, Math.Min(FileBudget, remaining));
                remaining -= length;
                var offset = fileLength - length;
                result.IsPartial |= offset > 0;
                stream.Seek(offset, SeekOrigin.Begin);
                var bytes = new byte[length];
                stream.ReadExactly(bytes);
                using var reader = new StringReader(Encoding.UTF8.GetString(bytes));
                if (offset > 0) _ = reader.ReadLine();
                result.Ingest(reader, start, now);
            }
            catch (IOException) { result.IsPartial = true; }
            catch (UnauthorizedAccessException) { result.IsPartial = true; }
        }
        return result.Requests > 0 ? result : null;
    }

    internal void Ingest(TextReader reader, DateTimeOffset start, DateTimeOffset now)
    {
        string? model = null;
        long? previousTotal = null;
        while (reader.ReadLine() is { } line)
        {
            if (!line.Contains("\"turn_context\"", StringComparison.Ordinal) &&
                !line.Contains("\"token_count\"", StringComparison.Ordinal)) continue;
            SessionEvent? item;
            try { item = JsonSerializer.Deserialize<SessionEvent>(line); }
            catch (JsonException) { continue; }
            if (item?.Payload is not { } payload) continue;
            if (item.Type == "turn_context")
            {
                model = payload.Model is { Length: > 0 and <= 80 } name ? name : null;
                continue;
            }
            if (item.Type != "event_msg" || payload.Type != "token_count" ||
                payload.Info is not { Total: { } total, Last: { TotalTokens: > 0 } usage }) continue;
            if (previousTotal is { } previous && total.TotalTokens <= previous) continue;
            previousTotal = total.TotalTokens;
            if (!DateTimeOffset.TryParse(item.Timestamp, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var date) ||
                date < start || date > now) continue;

            var label = model ?? "Unknown model";
            var prior = tokensByModel.GetValueOrDefault(label);
            tokensByModel[label] = prior + Math.Min(usage.TotalTokens, long.MaxValue - prior);
            Requests++;
            if (newestRequest is null || date >= newestRequest)
            {
                newestRequest = date;
                NewestModel = model;
            }
            cost = cost is double running && usage.Estimate(label) is double estimate ? running + estimate : null;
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
            (double Input, double Cached, double Output)? rates = model switch
            {
                "gpt-6.2-sol" or "gpt-6.1-sol" => (2, .1, 10),
                "gpt-6.2-astra" => (8, .4, 40),
                _ => null,
            };
            if (rates is not { } rate || Input is not (>= 0) || Cached is not (>= 0) ||
                Cached > Input || Output is not (>= 0)) return null;
            var longContext = Input > 272_000;
            return ((Input - Cached) * rate.Input * (longContext ? 2 : 1) +
                Cached * rate.Cached + Output * rate.Output * (longContext ? 1.5 : 1)) / 1_000_000;
        }
    }
}
