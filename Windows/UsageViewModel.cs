using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows;

namespace ChatGPTUsage.Windows;

public sealed partial class UsageViewModel : INotifyPropertyChanged
{
    private bool isRefreshing;
    private bool lastRefreshFailed;
    private DateTimeOffset? lastSuccessfulRefresh;
    private UsageSnapshot? lastSnapshot;
    private readonly Func<Task<UsageSnapshot>> fetchSnapshot;
    private readonly Func<Task<AvailableUpdateInfo?>> fetchUpdate;
    private string weeklyRemaining = "—";
    private string resetTitle = "";
    private string resetExpiration = "";
    private string creditBalance = "";
    private string errorMessage = "";
    private string refreshStatus = "";
    private string updateDescription = "";
    private string updateCheckStatus = "";
    private string? updateUrl;
    private Visibility additionalLimitsVisibility = Visibility.Collapsed;
    private Visibility updateAvailableVisibility = Visibility.Collapsed;
    private Visibility resetVisibility = Visibility.Collapsed;
    private Visibility creditVisibility = Visibility.Collapsed;
    private bool creditsMayBeUsed;
    private bool isCheckingForUpdates;
    private bool isUpToDate;
    private AvailableUpdateInfo? availableUpdate;
    private bool isInstallingUpdate;
    private string updateInstallStatus = "";
    private string updateInstallError = UpdateInstaller.TakePreviousError() ?? "";
    private CodexCliRelease? latestCodexRelease;
    private CodexCliRelease? availableCodexUpdate;
    private CodexCliRelease? attemptedCodexUpdate;
    private string? installedCodexVersion;
    private string? codexUpdatePath;
    private string codexUpdateStatus = "";
    private bool isCheckingCodexUpdate;
    private bool isInstallingCodexUpdate;
    private bool codexSupportsUpdate;
    private bool isCodexBundled;

    public event PropertyChangedEventHandler? PropertyChanged;
    internal event Action<string>? CodexUpdateAvailable;

    public UsageViewModel() : this(() => CodexUsageService.FetchAsync()) { }

    internal UsageViewModel(Func<Task<UsageSnapshot>> fetchSnapshot, Func<Task<AvailableUpdateInfo?>>? fetchUpdate = null)
    {
        this.fetchSnapshot = fetchSnapshot;
        this.fetchUpdate = fetchUpdate ?? (() => UpdateCheckService.FetchAvailableUpdateAsync(UpdateCheckService.CurrentVersion));
    }

    public ObservableCollection<LimitDisplay> AdditionalLimits { get; } = [];

    public string WeeklyRemaining { get => weeklyRemaining; private set => Set(ref weeklyRemaining, value); }
    public string ResetTitle { get => resetTitle; private set => Set(ref resetTitle, value); }
    public string ResetExpiration { get => resetExpiration; private set => Set(ref resetExpiration, value); }
    public string CreditBalance { get => creditBalance; private set => Set(ref creditBalance, value); }
    public string ErrorMessage
    {
        get => errorMessage;
        private set
        {
            Set(ref errorMessage, value);
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ErrorBannerMessage)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ErrorBannerVisibility)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderFreshnessVisibility)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderStaleVisibility)));
        }
    }
    public string RefreshStatus
    {
        get => refreshStatus;
        private set
        {
            Set(ref refreshStatus, value);
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ErrorBannerMessage)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderFreshnessVisibility)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderStaleVisibility)));
        }
    }
    public string ErrorBannerMessage => string.IsNullOrEmpty(ErrorMessage) ? ""
        : lastSuccessfulRefresh is null ? ErrorMessage : $"{RefreshStatus}. {ErrorMessage}";
    public Visibility ErrorBannerVisibility => string.IsNullOrEmpty(ErrorMessage) ? Visibility.Collapsed : Visibility.Visible;
    public Visibility HeaderFreshnessVisibility => string.IsNullOrEmpty(ErrorMessage) && !string.IsNullOrEmpty(RefreshStatus)
        ? Visibility.Visible : Visibility.Collapsed;
    public Visibility HeaderStaleVisibility => HeaderFreshnessVisibility == Visibility.Visible && IsStale
        ? Visibility.Visible : Visibility.Collapsed;
    public string UpdateDescription { get => updateDescription; private set => Set(ref updateDescription, value); }
    public string UpdateCheckStatus
    {
        get => updateCheckStatus;
        private set
        {
            Set(ref updateCheckStatus, value);
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(UpdateCheckStatusVisibility)));
        }
    }
    public Visibility UpdateCheckStatusVisibility => string.IsNullOrEmpty(UpdateCheckStatus) ? Visibility.Collapsed : Visibility.Visible;
    public bool IsCheckingForUpdates => isCheckingForUpdates;
    public bool IsUpToDate { get => isUpToDate; private set => Set(ref isUpToDate, value); }
    public bool CanCheckForUpdates => !isCheckingForUpdates && !isInstallingUpdate;
    public string UpdateCheckAccessibilityStatus => isCheckingForUpdates ? "Checking" : IsUpToDate ? "Up to date" : UpdateCheckStatus;
    public string UpdateReleaseTitle => string.IsNullOrEmpty(UpdateDescription) ? "View release" : $"View {UpdateDescription.ToLowerInvariant()}";
    public string? UpdateUrl { get => updateUrl; private set => Set(ref updateUrl, value); }
    public string UpdateInstallStatus { get => updateInstallStatus; private set => Set(ref updateInstallStatus, value); }
    public string UpdateInstallError => updateInstallError;
    public bool CanInstallUpdate => availableUpdate?.Package is not null && !isInstallingUpdate && !isInstallingCodexUpdate;
    public Visibility InstallUpdateVisibility => availableUpdate?.Package is not null ? Visibility.Visible : Visibility.Collapsed;
    public Visibility UpdateProgressVisibility => isInstallingUpdate ? Visibility.Visible : Visibility.Collapsed;
    public Visibility UpdateInstallErrorVisibility => string.IsNullOrEmpty(updateInstallError) ? Visibility.Collapsed : Visibility.Visible;
    public Visibility AdditionalLimitsVisibility { get => additionalLimitsVisibility; private set => Set(ref additionalLimitsVisibility, value); }
    public Visibility UpdateAvailableVisibility { get => updateAvailableVisibility; private set => Set(ref updateAvailableVisibility, value); }
    public Visibility ResetVisibility { get => resetVisibility; private set => Set(ref resetVisibility, value); }
    public Visibility CreditVisibility { get => creditVisibility; private set => Set(ref creditVisibility, value); }
    public Visibility CreditWarningVisibility => creditsMayBeUsed && !IsStale ? Visibility.Visible : Visibility.Collapsed;
    public Visibility WidgetRemainingVisibility => CreditWarningVisibility == Visibility.Visible
        ? Visibility.Collapsed : Visibility.Visible;
    public bool IsStale => lastSuccessfulRefresh is not null &&
        (lastRefreshFailed || DateTimeOffset.Now - lastSuccessfulRefresh >= TimeSpan.FromMinutes(2));
    public string WidgetRemaining => $"{WeeklyRemaining}{(IsStale ? " !" : "")}";
    public string TrayText => $"ChatGPT weekly usage: {WeeklyRemaining} remaining{(IsStale ? " (stale)" : "")}";
    public string WidgetToolTip => $"{TrayText}." +
        (CreditWarningVisibility == Visibility.Visible ? " Included usage unavailable; eligible requests may use credits." : "") +
        $" {RefreshStatus}. Click to open usage. Drag to move.";
    public string CodexVersions => isCodexBundled
        ? $"Installed: {InstalledCodexVersion}"
        : $"Installed: {InstalledCodexVersion}   Latest: {LatestCodexVersion}";
    public Visibility StandaloneCodexOptionsVisibility => isCodexBundled ? Visibility.Collapsed : Visibility.Visible;
    public string CodexUpdateStatus => codexUpdateStatus;
    public Visibility CodexUpdateStatusVisibility => string.IsNullOrEmpty(CodexUpdateStatus) ? Visibility.Collapsed : Visibility.Visible;
    public string CodexUpdateTitle => availableCodexUpdate is { } update ? $"Codex CLI {update.Version} is available" : "";
    public string CodexUpdateUrl => availableCodexUpdate?.Url ?? CodexCliUpdateService.Instructions;
    public Visibility CodexUpdateVisibility => availableCodexUpdate is null ? Visibility.Collapsed : Visibility.Visible;
    public Visibility InstallCodexVisibility => codexSupportsUpdate && availableCodexUpdate is not null ? Visibility.Visible : Visibility.Collapsed;
    public bool CanCheckCodexUpdate => !isCheckingCodexUpdate && !isInstallingCodexUpdate && !isInstallingUpdate;
    public bool CanInstallCodexUpdate => CanCheckCodexUpdate && availableCodexUpdate is not null && codexSupportsUpdate;
    public string CodexUpdateLinkLabel => codexSupportsUpdate ? "View release" : "Update instructions";

    public void UpdateFreshnessStatus()
    {
        if (lastSuccessfulRefresh is { } updated)
        {
            var age = DateTimeOffset.Now - updated;
            var ageText = age.TotalMinutes < 1 ? "just now"
                : age.TotalHours < 1 ? $"{(int)age.TotalMinutes}m ago"
                : age.TotalDays < 1 ? $"{(int)age.TotalHours}h ago"
                : $"{(int)age.TotalDays}d ago";
            RefreshStatus = $"{(IsStale ? "Stale · updated" : "Updated")} {ageText}";
        }
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsStale)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(WidgetRemaining)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(TrayText)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(WidgetToolTip)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(CreditWarningVisibility)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(WidgetRemainingVisibility)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderStaleVisibility)));
        NotifyDashboardFreshness();
    }

    public Task RefreshAsync() => RefreshAsync(showErrors: true);

    public Task RefreshInBackgroundAsync() => RefreshAsync(showErrors: false);

    public Task CheckForUpdatesAsync() => CheckForUpdatesAsync(isManual: false);

    internal async Task<bool> TryAutoUpdateAppAsync()
    {
        if (!AppSettings.AutoUpdateApp || !CanInstallUpdate || availableUpdate is not { } update ||
            AppSettings.LastAutomaticAppUpdateVersion == update.Version) return false;
        try
        {
            // The existing updater can reopen the old version on failure. Avoid a restart loop.
            AppSettings.LastAutomaticAppUpdateVersion = update.Version;
        }
        catch { return false; }
        return await PrepareAvailableUpdateAsync();
    }

    public async Task<bool> PrepareAvailableUpdateAsync()
    {
        if (!CanInstallUpdate || availableUpdate is not { } update) return false;
        isInstallingUpdate = true;
        updateInstallError = "";
        NotifyUpdateState();
        var prepared = false;
        try
        {
            await UpdateInstaller.PrepareAndLaunchAsync(update, value => UpdateInstallStatus = value);
            prepared = true;
            return true;
        }
        catch (Exception error)
        {
            updateInstallError = error.Message;
            UpdateInstallStatus = "";
            return false;
        }
        finally
        {
            if (!prepared) isInstallingUpdate = false;
            NotifyUpdateState();
        }
    }

    private static string? CodexExecutable() => CodexCliUpdateService.ResolveExecutable(CodexUsageService.FindExecutable());

    private void NotifyCodexUpdateState()
    {
        foreach (var name in new[] { nameof(CodexVersions), nameof(InstalledCodexVersion), nameof(LatestCodexVersion), nameof(CodexUpdateStatus), nameof(CodexUpdateStatusVisibility), nameof(CodexUpdateTitle),
            nameof(CodexUpdateUrl), nameof(CodexUpdateVisibility), nameof(InstallCodexVisibility), nameof(CanCheckCodexUpdate),
            nameof(CanInstallCodexUpdate), nameof(CodexUpdateLinkLabel), nameof(CanInstallUpdate), nameof(StandaloneCodexOptionsVisibility) })
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    public async Task CheckCodexUpdatesAsync(bool isManual = false)
    {
        if (!CanCheckCodexUpdate) return;
        isCheckingCodexUpdate = true;
        if (isManual) codexUpdateStatus = "Checking Codex CLI…";
        NotifyCodexUpdateState();
        try
        {
            var path = CodexExecutable();
            if (!string.Equals(path, codexUpdatePath, StringComparison.OrdinalIgnoreCase))
            {
                availableCodexUpdate = null;
                attemptedCodexUpdate = null;
                installedCodexVersion = null;
                latestCodexRelease = null;
                codexSupportsUpdate = false;
                codexUpdatePath = path;
                if (!isManual) codexUpdateStatus = "";
            }
            isCodexBundled = path is not null && CodexCliUpdateService.IsBundled(path);
            if (path is null)
            {
                if (isManual) codexUpdateStatus = "Codex CLI was not found.";
                return;
            }
            if (isCodexBundled)
            {
                availableCodexUpdate = null;
                latestCodexRelease = null;
                codexSupportsUpdate = false;
                codexUpdateStatus = "The desktop app manages this copy of Codex.";
                NotifyCodexUpdateState();
            }
            var versionText = await CodexCliUpdateService.InstalledVersionTextAsync(path);
            if (!string.Equals(path, CodexExecutable(), StringComparison.OrdinalIgnoreCase)) return;
            installedCodexVersion = versionText;
            if (isCodexBundled) return;
            if (!Version.TryParse(versionText, out var version))
            {
                availableCodexUpdate = null;
                codexSupportsUpdate = false;
                if (isManual) codexUpdateStatus = "Update checks require a stable Codex CLI version.";
                return;
            }
            var latest = await CodexCliUpdateService.LatestReleaseAsync();
            if (!string.Equals(path, CodexExecutable(), StringComparison.OrdinalIgnoreCase)) return;
            latestCodexRelease = latest;
            if (latest is null || latest.Version <= version)
            {
                availableCodexUpdate = null;
                codexSupportsUpdate = false;
                if (isManual) codexUpdateStatus = "Codex CLI is up to date.";
                return;
            }
            var supported = await CodexCliUpdateService.SupportsUpdateAsync(path);
            if (!string.Equals(path, CodexExecutable(), StringComparison.OrdinalIgnoreCase)) return;
            codexSupportsUpdate = supported;
            availableCodexUpdate = latest;
            if (isManual) codexUpdateStatus = "";
            if (supported && AppSettings.AutoUpdateCodex && attemptedCodexUpdate != latest)
                await InstallCodexUpdateAsync(automatically: true);
            if (availableCodexUpdate == latest) CodexUpdateAvailable?.Invoke(latest.Version.ToString());
        }
        catch
        {
            if (isManual && !isCodexBundled) codexUpdateStatus = "Unable to check for Codex CLI updates right now.";
        }
        finally
        {
            isCheckingCodexUpdate = false;
            NotifyCodexUpdateState();
        }
    }

    public async Task InstallCodexUpdateAsync(bool automatically = false)
    {
        if (isInstallingCodexUpdate || isInstallingUpdate || !codexSupportsUpdate ||
            availableCodexUpdate is not { } update || codexUpdatePath is not { } path) return;
        isInstallingCodexUpdate = true;
        codexUpdateStatus = "Updating Codex CLI…";
        NotifyCodexUpdateState();
        try
        {
            while (isRefreshing) await Task.Delay(100);
            if (!string.Equals(path, CodexExecutable(), StringComparison.OrdinalIgnoreCase) ||
                (automatically && !AppSettings.AutoUpdateCodex)) { codexUpdateStatus = ""; return; }
            if (automatically) attemptedCodexUpdate = update;
            if (await CodexCliUpdateService.InstalledVersionAsync(path) is { } current && current < update.Version)
            {
                if (!string.Equals(path, CodexExecutable(), StringComparison.OrdinalIgnoreCase) ||
                    (automatically && !AppSettings.AutoUpdateCodex)) { codexUpdateStatus = ""; return; }
                await CodexCliUpdateService.InstallAsync(path);
            }
            if (await CodexCliUpdateService.InstalledVersionAsync(path) is not { } installed || installed < update.Version)
                throw new InvalidOperationException("The installation did not report the new version.");
            installedCodexVersion = installed.ToString();
            availableCodexUpdate = null;
            codexUpdateStatus = $"Codex CLI {installed} is installed.";
        }
        catch
        {
            codexUpdateStatus = "Couldn’t update Codex CLI. Try again or use the update instructions.";
        }
        finally
        {
            isInstallingCodexUpdate = false;
            NotifyCodexUpdateState();
            _ = RefreshInBackgroundAsync();
        }
    }

    private void NotifyUpdateState()
    {
        foreach (var name in new[] { nameof(CanInstallUpdate), nameof(InstallUpdateVisibility), nameof(UpdateProgressVisibility), nameof(UpdateInstallError), nameof(UpdateInstallErrorVisibility), nameof(CanCheckForUpdates), nameof(UpdateReleaseTitle), nameof(IsCheckingForUpdates), nameof(UpdateCheckAccessibilityStatus), nameof(CanCheckCodexUpdate), nameof(CanInstallCodexUpdate) })
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    public Task CheckForUpdatesManuallyAsync()
    {
        if (!CanCheckForUpdates) return Task.CompletedTask;
        UpdateCheckStatus = "";
        return CheckForUpdatesAsync(isManual: true);
    }

    public void ClearUpdateCheckConfirmation()
    {
        IsUpToDate = false;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(UpdateCheckAccessibilityStatus)));
    }

    private async Task CheckForUpdatesAsync(bool isManual)
    {
        if (isCheckingForUpdates || isInstallingUpdate) return;

        isCheckingForUpdates = true;
        IsUpToDate = false;
        NotifyUpdateState();
        try
        {
            var update = await fetchUpdate();
            availableUpdate = update;
            NotifyUpdateState();
            if (update is null)
            {
                updateInstallError = "";
                UpdateAvailableVisibility = Visibility.Collapsed;
                UpdateDescription = "";
                UpdateUrl = null;
                if (isManual) IsUpToDate = true;
                return;
            }

            UpdateDescription = $"Version {update.Version}";
            UpdateUrl = update.ReleaseUrl;
            UpdateAvailableVisibility = Visibility.Visible;
            if (isManual) UpdateCheckStatus = $"Version {update.Version} is available.";
        }
        catch
        {
            if (isManual) UpdateCheckStatus = "Unable to check for updates right now.";
            // Update checks never interfere with usage refreshes.
        }
        finally
        {
            isCheckingForUpdates = false;
            NotifyUpdateState();
        }
    }

    private async Task RefreshAsync(bool showErrors)
    {
        if (isRefreshing || isInstallingCodexUpdate) return;

        isRefreshing = true;
        NotifyDashboardFreshness();
        if (showErrors)
        {
            RefreshStatus = "Refreshing…";
        }
        try
        {
            var snapshot = await fetchSnapshot();
            var refreshedAt = DateTimeOffset.Now;
            localActivity = await Task.Run(LocalCodexActivity.ReadToday);
            lastSnapshot = snapshot;
            ApplySnapshot(snapshot);
            lastSuccessfulRefresh = refreshedAt;
            lastRefreshFailed = false;
            ErrorMessage = "";
        }
        catch (Exception error)
        {
            lastRefreshFailed = true;
            var detail = error is TimeoutException
                ? "Refresh timed out. It will retry automatically."
                : error.Message;
            ErrorMessage = lastSuccessfulRefresh is not null
                ? showErrors ? detail : "Retrying automatically."
                : detail;
            if (lastSuccessfulRefresh is null) RefreshStatus = "Unavailable";
        }
        finally
        {
            isRefreshing = false;
            UpdateFreshnessStatus();
        }
    }

    internal void ApplyTimeFormat()
    {
        if (lastSnapshot is { } snapshot) ApplySnapshot(snapshot);
    }

    private void ApplySnapshot(UsageSnapshot snapshot)
    {
        var limits = snapshot.CodexRateLimits;
        creditsMayBeUsed = CreditUseIndicator.MayUseCredits(snapshot.OrdinaryUsageAllowed,
            limits.Credits?.HasCredits == true, limits.Credits?.Unlimited == true, limits.Credits?.Balance);
        WeeklyRemaining = Remaining(limits.WeeklyWindow);
        var count = snapshot.RateLimitResetCredits?.AvailableCount ?? 0;
        var hasResets = count > 0;
        ResetVisibility = hasResets ? Visibility.Visible : Visibility.Collapsed;
        ResetTitle = hasResets ? (count == 1 ? "1 reset available" : $"{count} resets available") : "";
        ResetExpiration = hasResets && snapshot.RateLimitResetCredits?.NextExpiration is long expiration
            ? $"Expires {FullDateTime(expiration)}"
            : "";

        CreditBalance = limits.Credits is { Unlimited: true } ? "Unlimited"
            : limits.Credits is { HasCredits: true, Balance: { } balance }
                ? CreditBalanceFormatter.Format(balance) ?? ""
                : "";
        CreditVisibility = string.IsNullOrEmpty(CreditBalance) ? Visibility.Collapsed : Visibility.Visible;

        AdditionalLimits.Clear();
        foreach (var limit in snapshot.AdditionalRateLimits)
        {
            var fiveHour = limit.FiveHourWindow;
            var weekly = limit.WeeklyWindow;
            AdditionalLimits.Add(new LimitDisplay(
                limit.DisplayName,
                limit.IsLunaReserve ? Visibility.Visible : Visibility.Collapsed,
                fiveHour is null ? "" : ResetValue(fiveHour.ResetsAt, fullDate: false),
                fiveHour is null ? "" : Remaining(fiveHour),
                fiveHour is null ? Visibility.Collapsed : Visibility.Visible,
                weekly is null ? "" : ResetDetail(weekly.ResetsAt, fullDate: true),
                weekly is null ? "" : Remaining(weekly),
                weekly is null ? Visibility.Collapsed : Visibility.Visible));
        }
        AdditionalLimitsVisibility = AdditionalLimits.Count == 0 ? Visibility.Collapsed : Visibility.Visible;

        ApplyDashboardSnapshot();
    }

    private static string Remaining(RateLimitWindow? window) => window is null ? "—" : $"{DashboardUsage.Remaining(window.UsedPercent)}%";

    private static string ResetDetail(long? timestamp, bool fullDate)
    {
        if (timestamp is null) return "Reset date unavailable";
        return $"Resets {ResetValue(timestamp, fullDate)}";
    }

    private static string ResetValue(long? timestamp, bool fullDate)
    {
        if (timestamp is null) return "—";
        var reset = DateTimeOffset.FromUnixTimeSeconds(timestamp.Value).ToLocalTime();
        var interval = reset - DateTimeOffset.Now;
        return !fullDate && (reset.Date == DateTimeOffset.Now.Date || (interval >= TimeSpan.Zero && interval < TimeSpan.FromDays(1)))
            ? reset.ToString(TimePattern)
            : FullDateTime(timestamp.Value);
    }

    private static string TimePattern => AppSettings.Uses24HourTime ? "HH:mm" : "h:mm tt";

    private static string FullDateTime(long timestamp) =>
        DateTimeOffset.FromUnixTimeSeconds(timestamp).ToLocalTime().ToString($"MMM d, yyyy, {TimePattern}");

    private void Set<T>(ref T field, T value, [CallerMemberName] string? propertyName = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
        if (propertyName is nameof(WeeklyRemaining))
        {
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(TrayText)));
        }
    }
}

public sealed record LimitDisplay(
    string Name,
    Visibility GuideVisibility,
    string FiveHourReset,
    string FiveHourRemaining,
    Visibility FiveHourVisibility,
    string WeeklyReset,
    string WeeklyRemaining,
    Visibility WeeklyVisibility);
