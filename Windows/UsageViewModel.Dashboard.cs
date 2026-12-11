using System.Globalization;
using System.Windows;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;

namespace ChatGPTUsage.Windows;

public sealed partial class UsageViewModel
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;
    private LocalCodexHistory? localHistory;
    private bool isReadingLocalHistory;
    private bool hasLoadedLocalHistory;
    private DateTimeOffset? lastHistoryRefresh;
    private DateTimeOffset? savedHistoryAt;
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
    public Visibility ActivityVisibility => VisibleWhen(lastSnapshot is not null || localHistory is not null);
    private DateOnly ActivityDate => localHistory?.Days.LastOrDefault()?.Date ?? DateOnly.FromDateTime(DateTime.Now);
    private bool IsActivityToday => ActivityDate == DateOnly.FromDateTime(DateTime.Now);
    public string ActivityHeading => IsActivityToday ? "today" : "activity";
    public string TodayDate => $"{DashboardUsage.DayLabel(ActivityDate.ToDateTime(TimeOnly.MinValue))}, {ActivityDate.ToString("MMM d", Invariant).ToLowerInvariant()}";

    public string LocalHistorySource => savedHistoryAt is { } saved ? $"Saved · updated {AgeText(saved)}"
        : !hasLoadedLocalHistory ? "Reading local Codex logs…"
        : localHistory is null ? "No local Codex activity"
        : localHistory.IsPartial ? "Partial local activity" : "";
    public Visibility LocalHistorySourceVisibility => VisibleWhen(LocalHistorySource.Length != 0);
    public string TodayTokens => DashboardUsage.TokenCount(localHistory?.Today?.Tokens);
    public string RequestLabel => localHistory?.IsPartial == true ? "recent requests" : "requests";
    public string TodayRequests => localHistory?.Today?.Requests.ToString("N0") ?? "—";
    public string TodayCost => localHistory is { IsPartial: false, Today.EstimatedCost: { } estimate }
        ? estimate.ToString("C2", CultureInfo.GetCultureInfo("en-US")) : "—";
    public string TodayModel => localHistory?.Today?.NewestModel ?? "—";
    public string ActivityPeriod => localHistory?.IsPartial == true ? "Recent activity"
        : IsActivityToday ? "today" : ActivityDate.ToString("MMM d", Invariant).ToLowerInvariant();
    public IReadOnlyList<DashboardModel> Models { get; private set; } = [];
    public IReadOnlyList<DashboardSlice> ModelSlices { get; private set; } = [];
    public Visibility ModelVisibility => VisibleWhen(Models.Count > 0);
    public IReadOnlyList<DashboardDay> Days { get; private set; } = [];
    public string SevenDayTotal { get; private set; } = "—";
    public Visibility DaysVisibility => VisibleWhen(Days.Count > 0);
    public Visibility LifetimeVisibility => VisibleWhen(lastSnapshot?.AccountUsage is not null);
    public string LifetimeTokens => DashboardUsage.TokenCount(lastSnapshot?.AccountUsage?.Summary?.LifetimeTokens);
    public string Streak => lastSnapshot?.AccountUsage?.Summary?.CurrentStreakDays is long days ? $"{days} days" : "";
    public Visibility StreakVisibility => VisibleWhen(Streak.Length > 0);
    public string InstalledCodexVersion => installedCodexVersion ?? "—";
    public string LatestCodexVersion => latestCodexRelease?.Version.ToString() ?? (isCheckingCodexUpdate ? "Checking…" : "—");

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

    private DateTimeOffset? WeeklyDate => DashboardUsage.LocalResetTime(WeeklyWindow?.ResetsAt);
    private static string ShortTime(DateTimeOffset date) =>
        $"{DashboardUsage.DayLabel(date)} {DashboardUsage.Clock(date, AppSettings.Uses24HourTime)}";
    private static Visibility VisibleWhen(bool value) => value ? Visibility.Visible : Visibility.Collapsed;

    private static string HistoryCacheSource => LocalCodexHistory.Home + "\n" + TimeZoneInfo.Local.Id;
    private static string? QuotaCacheSource() => CodexExecutable() is { } path ? LocalCodexHistory.Home + "\n" + path : null;

    private void RestoreDashboard(UsageCache storage)
    {
        if (storage.Read<string>("cli-release", "openai/codex") is { } release &&
            Version.TryParse(release.Value, out var version) && version.Build >= 0 && version.Revision < 0)
            latestCodexRelease = new CodexCliRelease(version);
        if (QuotaCacheSource() is { } source && storage.Read<UsageSnapshot>("quota", source) is { } quota &&
            quota.Value.DefaultRateLimits is not null && quota.Value.RateLimitsById is { } limits &&
            limits.Values.All(limit => limit is not null))
        {
            lastSnapshot = quota.Value.RestoreLimitIds();
            lastSuccessfulRefresh = quota.SavedAt;
            showingSavedQuota = true;
        }
        if (storage.Read<LocalCodexHistory>("activity", HistoryCacheSource) is { } activity &&
            activity.Value.CanRestore())
        {
            localHistory = activity.Value;
            savedHistoryAt = lastHistoryRefresh = activity.SavedAt;
        }
        ApplySnapshot(lastSnapshot);
        UpdateFreshnessStatus();
    }

    private async Task RefreshLocalHistoryAsync()
    {
        if (isReadingLocalHistory) return;
        isReadingLocalHistory = true;
        try
        {
            var source = HistoryCacheSource;
            var history = await Task.Run(LocalCodexHistory.ReadRecent);
            if (history?.IsPartial == true && localHistory?.IsPartial == false)
            {
                savedHistoryAt = lastHistoryRefresh;
                return;
            }
            localHistory = history;
            savedHistoryAt = null;
            if (history is { IsPartial: false })
            {
                lastHistoryRefresh = DateTimeOffset.Now;
                cache?.Write(history, "activity", source, lastHistoryRefresh.Value);
            }
            else if (history is null) cache?.Clear("activity");
        }
        finally
        {
            isReadingLocalHistory = false;
            hasLoadedLocalHistory = true;
            ApplyDashboardSnapshot();
        }
    }

    private void ApplyDashboardSnapshot()
    {
        var models = localHistory?.Today?.Models ?? [];
        var total = models.Sum(model => (double)model.Tokens);
        Models = models.Select((model, index) =>
        {
            var share = total > 0 ? model.Tokens / total : 0;
            return new DashboardModel(model.Name, DashboardUsage.TokenCount(model.Tokens),
                $"{Math.Round(share * 100, MidpointRounding.AwayFromZero):0}%", share, 0.30 + 0.70 * Math.Pow(0.5, index));
        }).ToArray();
        ModelSlices = Models.Select(model => new DashboardSlice(model.Share, model.Opacity)).ToArray();

        if (localHistory is { Days: { Count: > 0 } week })
        {
            var today = DateOnly.FromDateTime(DateTime.Today);
            var peak = Math.Max(1, week.Max(day => day.Tokens.GetValueOrDefault()));
            Days = week.Select(day => new DashboardDay(
                DashboardUsage.DayLabel(day.Date.ToDateTime(TimeOnly.MinValue))[..1],
                DashboardUsage.TokenCount(day.Tokens),
                $"{day.Date:MMM d}: {(day.Tokens is null ? "Unavailable" : $"{DashboardUsage.TokenCount(day.Tokens)} tokens")}",
                day.Tokens is > 0 ? Math.Max(1, (int)Math.Round(32d * day.Tokens.Value / peak, MidpointRounding.AwayFromZero)) : 0,
                day.Date == today)).ToArray();
            var sevenDayTokens = week.Aggregate(0L, (sum, day) => sum + Math.Min(day.Tokens.GetValueOrDefault(), long.MaxValue - sum));
            SevenDayTotal = DashboardUsage.TokenCount(week.Any(day => day.Tokens.HasValue) ? sevenDayTokens : null);
        }
        else
        {
            Days = [];
            SevenDayTotal = "—";
        }

        NotifyDashboard(nameof(Plan), nameof(DisplayPercentage), nameof(PercentSuffix), nameof(WeeklyVisibility),
            nameof(WeeklySlices), nameof(ResetSummaryVisibility), nameof(ActivityVisibility), nameof(ActivityHeading), nameof(TodayDate),
            nameof(LocalHistorySource), nameof(LocalHistorySourceVisibility), nameof(TodayTokens), nameof(RequestLabel), nameof(TodayRequests), nameof(TodayCost), nameof(TodayModel),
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
