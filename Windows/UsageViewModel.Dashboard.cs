using System.Globalization;
using System.Windows;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;

namespace ChatGPTUsage.Windows;

public sealed partial class UsageViewModel
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;
    private LocalCodexActivity? localActivity;
    private RateLimitWindow? WeeklyWindow => lastSnapshot?.CodexRateLimits.WeeklyWindow;
    private int? RemainingPercentage => WeeklyWindow is { } window ? DashboardUsage.Remaining(window.UsedPercent) : null;

    public string Plan => lastSnapshot?.CodexRateLimits.PlanType?.Replace('_', ' ').ToLowerInvariant() ?? "";
    public string DisplayPercentage => RemainingPercentage is int remaining
        ? (AppSettings.ShowsWeeklyUsageUsed ? 100 - remaining : remaining).ToString(Invariant) : "—";
    public string PercentSuffix => WeeklyWindow is null ? "" : AppSettings.ShowsWeeklyUsageUsed ? " % used" : " % left";
    public Visibility WeeklyVisibility => VisibleWhen(lastSnapshot is not null);
    public IReadOnlyList<DashboardSlice> WeeklySlices => RemainingPercentage is int remaining
        ? [new((AppSettings.ShowsWeeklyUsageUsed ? 100 - remaining : remaining) / 100d, 1)] : [];
    public Visibility LowUsageVisibility => VisibleWhen(!IsStale && RemainingPercentage is <= 20);

    public string WeeklyResetText
    {
        get
        {
            if (WeeklyDate is not { } reset) return "reset time unavailable";
            var until = reset - DateTimeOffset.Now;
            return $"resets {ShortTime(reset)}" + (until > TimeSpan.Zero ? $" · in {DashboardUsage.Gap(until)}" : "");
        }
    }

    public string WeeklyResetTooltip => WeeklyDate?.ToString($"MMM d, yyyy, {TimePattern}") ?? WeeklyResetText;

    public string Pace
    {
        get
        {
            if (IsStale || WeeklyDate is not { } reset || lastSuccessfulRefresh is not { } fetchedAt ||
                RemainingPercentage is not int remaining) return "";
            var estimate = DashboardUsage.ProjectedExhaustion(remaining, reset, fetchedAt, TimeSpan.FromDays(7));
            return estimate is { } date && date > DateTimeOffset.Now
                ? $"at this pace: {ShortTime(date)} · {DashboardUsage.Gap(reset - date)} early" : "";
        }
    }

    public Visibility PaceVisibility => VisibleWhen(Pace.Length > 0);
    public string UsageWarning => IsStale ? "" : CreditWarningVisibility == Visibility.Visible
        ? "Included usage unavailable. Eligible requests may use credits."
        : string.IsNullOrEmpty(lastSnapshot?.CodexRateLimits.RateLimitReachedType) ? "" : "A usage limit has been reached.";
    public Visibility UsageWarningVisibility => VisibleWhen(UsageWarning.Length > 0);
    public Visibility ResetSummaryVisibility => VisibleWhen(ResetVisibility == Visibility.Visible || CreditVisibility == Visibility.Visible);
    public bool IsRefreshing => isRefreshing;
    public Visibility RefreshVisibility => VisibleWhen(isRefreshing);
    public Visibility LoadingVisibility => VisibleWhen(isRefreshing && lastSnapshot is null && ErrorMessage.Length == 0);
    public Visibility EmptyVisibility => VisibleWhen(!isRefreshing && lastSnapshot is null && ErrorMessage.Length == 0);
    public Visibility ActivityVisibility => VisibleWhen(lastSnapshot?.AccountUsage is not null || localActivity is not null);
    public string TodayDate
    {
        get
        {
            var now = DateTimeOffset.Now;
            return $"{DashboardUsage.DayLabel(now)}, {now.ToString("MMM d", Invariant).ToLowerInvariant()}";
        }
    }

    public string TodayTokens => DashboardUsage.TokenCount(lastSnapshot?.TodayTokens);
    public string RequestLabel => localActivity?.IsPartial == true ? "recent requests" : "requests";
    public string TodayRequests => localActivity?.Requests.ToString("N0") ?? "—";
    public string TodayCost => localActivity?.EstimatedCost?.ToString("C2", CultureInfo.GetCultureInfo("en-US")) ?? "—";
    public string TodayModel => localActivity?.NewestModel ?? "—";
    public string ActivityPeriod => localActivity?.IsPartial == true ? "Recent activity" : "today";
    public IReadOnlyList<DashboardModel> Models { get; private set; } = [];
    public IReadOnlyList<DashboardSlice> ModelSlices { get; private set; } = [];
    public Visibility ModelVisibility => VisibleWhen(Models.Count > 0);
    public IReadOnlyList<DashboardDay> Days { get; private set; } = [];
    public string SevenDayTotal { get; private set; } = "—";
    public Visibility DaysVisibility => VisibleWhen(Days.Count > 0);
    public Visibility LifetimeVisibility => VisibleWhen(lastSnapshot?.AccountUsage is not null);
    public string LifetimeTokens => DashboardUsage.TokenCount(lastSnapshot?.AccountUsage?.Summary.LifetimeTokens);
    public string Streak => lastSnapshot?.AccountUsage?.Summary.CurrentStreakDays is long days ? $"{days} days" : "";
    public Visibility StreakVisibility => VisibleWhen(Streak.Length > 0);
    public string InstalledCodexVersion => installedCodexVersion?.ToString() ?? "—";
    public string LatestCodexVersion => latestCodexRelease?.Version.ToString() ?? "—";

    public Brush AccentBrush
    {
        get
        {
            int rgb = AppSettings.AccentRgb;
            var brush = new SolidColorBrush(Color.FromRgb((byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));
            brush.Freeze();
            return brush;
        }
    }

    internal void ApplyDashboardPreferences()
    {
        NotifyDashboard(nameof(AccentBrush), nameof(DisplayPercentage), nameof(PercentSuffix), nameof(WeeklySlices));
        ApplyTimeFormat();
    }

    private DateTimeOffset? WeeklyDate => WeeklyWindow?.ResetsAt is long value and >= -62135596800 and <= 253402300799
        ? DateTimeOffset.FromUnixTimeSeconds(value).ToLocalTime() : null;
    private static string ShortTime(DateTimeOffset date) =>
        $"{DashboardUsage.DayLabel(date)} {DashboardUsage.Clock(date, AppSettings.Uses24HourTime)}";
    private static Visibility VisibleWhen(bool value) => value ? Visibility.Visible : Visibility.Collapsed;

    private void ApplyDashboardSnapshot()
    {
        var models = localActivity?.Models ?? [];
        var total = models.Sum(model => (double)model.Tokens);
        Models = models.Select((model, index) =>
        {
            var share = total > 0 ? model.Tokens / total : 0;
            return new DashboardModel(model.Name, DashboardUsage.TokenCount(model.Tokens),
                $"{Math.Round(share * 100, MidpointRounding.AwayFromZero):0}%", share, 0.30 + 0.70 * Math.Pow(0.5, index));
        }).ToArray();
        ModelSlices = Models.Select(model => new DashboardSlice(model.Share, model.Opacity)).ToArray();

        var buckets = lastSnapshot?.AccountUsage?.DailyUsageBuckets;
        if (buckets is { Count: > 0 })
        {
            var dates = buckets.Where(bucket => bucket.Tokens >= 0).GroupBy(bucket => bucket.StartDate)
                .ToDictionary(group => group.Key, group => group.First().Tokens.GetValueOrDefault());
            var today = DateTime.Today;
            var week = Enumerable.Range(0, 7).Select(index => today.AddDays(index - 6))
                .Select(date => (Date: date, Tokens: dates.GetValueOrDefault(date.ToString("yyyy-MM-dd", Invariant), -1)))
                .ToArray();
            var peak = Math.Max(1, week.Max(day => day.Tokens));
            Days = week.Select(day => new DashboardDay(
                DashboardUsage.DayLabel(day.Date)[..1],
                DashboardUsage.TokenCount(day.Tokens),
                $"{day.Date:MMM d}: {(day.Tokens < 0 ? "Unavailable" : $"{DashboardUsage.TokenCount(day.Tokens)} tokens")}",
                day.Tokens <= 0 ? 0 : Math.Max(1, (int)Math.Round(32d * day.Tokens / peak, MidpointRounding.AwayFromZero)),
                day.Date == today)).ToArray();
            var sevenDayTokens = week.Where(day => day.Tokens >= 0)
                .Aggregate(0L, (sum, day) => sum + Math.Min(day.Tokens, long.MaxValue - sum));
            SevenDayTotal = DashboardUsage.TokenCount(sevenDayTokens);
        }
        else
        {
            Days = [];
            SevenDayTotal = "—";
        }

        NotifyDashboard(nameof(Plan), nameof(DisplayPercentage), nameof(PercentSuffix), nameof(WeeklyVisibility),
            nameof(WeeklySlices), nameof(ResetSummaryVisibility), nameof(ActivityVisibility), nameof(TodayDate),
            nameof(TodayTokens), nameof(RequestLabel), nameof(TodayRequests), nameof(TodayCost), nameof(TodayModel),
            nameof(ActivityPeriod), nameof(Models), nameof(ModelSlices), nameof(ModelVisibility), nameof(Days),
            nameof(SevenDayTotal), nameof(DaysVisibility), nameof(LifetimeVisibility), nameof(LifetimeTokens),
            nameof(Streak), nameof(StreakVisibility));
        NotifyDashboardFreshness();
    }

    private void NotifyDashboardFreshness() => NotifyDashboard(nameof(WeeklyResetText), nameof(WeeklyResetTooltip),
        nameof(Pace), nameof(PaceVisibility), nameof(LowUsageVisibility), nameof(UsageWarning),
        nameof(UsageWarningVisibility), nameof(IsRefreshing), nameof(RefreshVisibility), nameof(LoadingVisibility),
        nameof(EmptyVisibility));

    private void NotifyDashboard(params string[] names)
    {
        foreach (var name in names) PropertyChanged?.Invoke(this, new(name));
    }
}
