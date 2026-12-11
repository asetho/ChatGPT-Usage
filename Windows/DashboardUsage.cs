using System.Globalization;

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

internal static class DashboardUsage
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;

    public static int Remaining(int usedPercent) => 100 - Math.Clamp(usedPercent, 0, 100);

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
