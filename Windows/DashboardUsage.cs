using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ChatGPTUsage.Windows;

public sealed record DashboardDay(string Label, string Tokens, string Description, int Filled, bool IsToday)
{
    public override string ToString() => Description;
}

public sealed record DashboardModel(string Name, string Tokens, string Percent, double Share, double Opacity)
{
    public override string ToString() => $"{Name}: {Tokens} tokens, {Percent}";
}
public sealed record DashboardSlice(double Share, double Opacity);

internal sealed record AccountTokenUsageDailyBucket(string? StartDate, long? Tokens);

internal sealed class AccountUsageResponse
{
    public AccountTokenUsageSummary Summary { get; init; } = new();

    [JsonConverter(typeof(OptionalDailyBucketsConverter))]
    public List<AccountTokenUsageDailyBucket?>? DailyUsageBuckets { get; init; }
}

internal sealed class OptionalDailyBucketsConverter : JsonConverter<List<AccountTokenUsageDailyBucket?>>
{
    public override List<AccountTokenUsageDailyBucket?>? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var value = JsonDocument.ParseValue(ref reader);
        try
        {
            return value.RootElement.Deserialize<List<AccountTokenUsageDailyBucket?>>(options);
        }
        catch (JsonException)
        {
            // Keep the independently reported summary if the optional history is unreadable.
            return null;
        }
    }

    public override void Write(Utf8JsonWriter writer, List<AccountTokenUsageDailyBucket?> value, JsonSerializerOptions options) =>
        JsonSerializer.Serialize(writer, value, options);
}

internal sealed class AccountTokenUsageSummary
{
    public long? CurrentStreakDays { get; init; }
    public long? LifetimeTokens { get; init; }
    public long? PeakDailyTokens { get; init; }
    public long? LongestStreakDays { get; init; }
    public long? LongestRunningTurnSec { get; init; }
}

public sealed record DashboardAccountMetric(string Caption, string Value);

internal enum WeeklyUsageLevel { Normal, Low, Critical, Depleted }

internal static class DashboardUsage
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;

    public static IReadOnlyList<LocalCodexHistory.Day>? AccountTokenDays(
        IReadOnlyList<AccountTokenUsageDailyBucket?>? buckets, DateOnly today)
    {
        if (buckets is not { Count: > 0 }) return null;

        var tokensByDate = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var bucket in buckets)
        {
            if (bucket is { StartDate: { } date, Tokens: long tokens } && tokens >= 0)
                tokensByDate[date] = tokens;
        }

        var days = Enumerable.Range(-6, 7).Select(offset =>
        {
            var date = today.AddDays(offset);
            return new LocalCodexHistory.Day(date,
                tokensByDate.TryGetValue(date.ToString("yyyy-MM-dd", Invariant), out long tokens) ? tokens : null);
        }).ToArray();
        return days.Any(day => day.Tokens.HasValue) ? days : null;
    }

    public static IReadOnlyList<DashboardAccountMetric> AccountMetrics(AccountTokenUsageSummary? summary)
    {
        if (summary is null) return [];

        var metrics = new List<DashboardAccountMetric>();
        if (summary.LifetimeTokens is long lifetime && lifetime >= 0)
            metrics.Add(new("lifetime", TokenCount(lifetime)));
        if (summary.CurrentStreakDays is long streak && streak >= 0)
            metrics.Add(new("current streak", streak == 1 ? "1 day" : $"{streak} days"));
        if (summary.PeakDailyTokens is long peak && peak >= 0)
            metrics.Add(new("peak day", TokenCount(peak)));
        if (summary.LongestStreakDays is long longest && longest >= 0)
            metrics.Add(new("longest streak", longest == 1 ? "1 day" : $"{longest} days"));
        if (summary.LongestRunningTurnSec is long seconds && seconds >= 0)
            metrics.Add(new("longest turn", TurnDuration(seconds)));
        return metrics;
    }

    private static string TurnDuration(long seconds)
    {
        var hours = seconds / 3_600;
        var minutes = seconds / 60 % 60;
        if (hours >= 24) return $"{hours / 24}d {hours % 24}h";
        if (hours > 0) return $"{hours}h {minutes}m";
        if (minutes > 0) return $"{minutes}m {seconds % 60}s";
        return $"{seconds}s";
    }

    public static int Remaining(int usedPercent) => 100 - Math.Clamp(usedPercent, 0, 100);

    public static WeeklyUsageLevel WeeklyLevel(int? remaining, bool isStale) => isStale
        ? WeeklyUsageLevel.Normal
        : remaining switch
        {
            0 => WeeklyUsageLevel.Depleted,
            >= 1 and <= 10 => WeeklyUsageLevel.Critical,
            >= 11 and <= 20 => WeeklyUsageLevel.Low,
            _ => WeeklyUsageLevel.Normal,
        };

    public static DateTimeOffset? LocalResetTime(long? seconds) =>
        seconds is long value && value >= DateTimeOffset.MinValue.ToUnixTimeSeconds() &&
        value <= DateTimeOffset.MaxValue.ToUnixTimeSeconds()
            ? DateTimeOffset.FromUnixTimeSeconds(value).ToLocalTime() : null;

    public static string DayLabel(DateTimeOffset date) => date.DayOfWeek == DayOfWeek.Thursday
        ? "thur"
        : date.ToString("ddd", Invariant).ToLowerInvariant();

    public static string Clock(DateTimeOffset date, bool uses24Hours) =>
        date.ToString(uses24Hours ? "HH:mm" : "h:mm tt", Invariant).ToLowerInvariant();

    public static string Gap(TimeSpan interval)
    {
        var hours = Math.Max(0, (int)interval.TotalHours);
        return hours >= 24 ? $"{hours / 24}d {hours % 24}h"
            : hours > 0 ? $"{hours}h" : $"{Math.Max(1, (int)interval.TotalMinutes)}m";
    }

    public static DateTimeOffset? ProjectedExhaustion(
        int remaining, DateTimeOffset reset, DateTimeOffset fetchedAt, TimeSpan duration)
    {
        var untilReset = reset - fetchedAt;
        if (remaining is <= 0 or >= 100 || untilReset <= TimeSpan.Zero || untilReset >= duration) return null;
        if (Math.Round(untilReset / duration * 100, MidpointRounding.AwayFromZero) <= remaining) return null;
        var elapsed = duration - untilReset;
        var result = fetchedAt + elapsed * (remaining / (100d - remaining));
        return result < reset ? result : null;
    }

    public static IReadOnlyList<int> SegmentCounts(IReadOnlyList<DashboardSlice> slices, int count, bool distribution)
    {
        if (count <= 0) return [];
        if (!distribution)
        {
            if (slices.Count == 0) return [];
            return [(int)Math.Round(Math.Clamp(slices[0].Share, 0, 1) * count, MidpointRounding.AwayFromZero)];
        }

        var slots = new int[slices.Count];
        var visible = Enumerable.Range(0, slices.Count).Where(index => slices[index].Share > 0).Take(count).ToArray();
        var used = 0;
        var cumulative = 0d;
        for (var rank = 0; rank < visible.Length; ++rank)
        {
            var index = visible[rank];
            cumulative += slices[index].Share;
            var modelsAfter = visible.Length - rank - 1;
            // Reserve a segment for each later model so tiny shares still appear.
            var end = modelsAfter == 0 ? count : Math.Clamp(
                (int)Math.Round(cumulative * count, MidpointRounding.AwayFromZero), used + 1, count - modelsAfter);
            slots[index] = end - used;
            used = end;
        }
        return slots;
    }

    public static string TokenCount(long? value)
    {
        if (value is not >= 0) return "—";
        if (value < 1_000) return value.Value.ToString("N0");

        // Promote a value that would otherwise round to 1,000 of the smaller unit.
        var (divisor, suffix) = value switch
        {
            >= 999_500_000 => (1_000_000_000, "B"),
            >= 999_500 => (1_000_000, "M"),
            _ => (1_000, "K"),
        };
        var scaled = (decimal)value.Value / divisor;
        var roundingUnit = (decimal)Math.Pow(10, Math.Floor(Math.Log10((double)scaled)) - 2);
        var rounded = Math.Round(scaled / roundingUnit, MidpointRounding.AwayFromZero) * roundingUnit;
        return rounded.ToString("#,0.##") + suffix;
    }
}
