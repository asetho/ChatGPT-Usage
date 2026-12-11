using System.Windows;
using System.Windows.Interop;
using Forms = System.Windows.Forms;

namespace ChatGPTUsage.Windows;

public partial class SettingsWindow : Window
{
    private const double ScreenMargin = 8;
    private bool isLoadingSettings;

    public SettingsWindow(UsageViewModel usage)
    {
        InitializeComponent();
        DataContext = usage;
        VersionText.Text = $"Version {UpdateCheckService.CurrentVersionText}";
    }

    private void Window_Loaded(object sender, RoutedEventArgs e)
    {
        ((UsageViewModel)DataContext).ClearUpdateCheckConfirmation();
        ReloadSettings();
        KeepWithinWorkArea();
    }

    private void Window_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (IsLoaded) KeepWithinWorkArea();
    }

    private void KeepWithinWorkArea()
    {
        var handle = new WindowInteropHelper(this).Handle;
        var screen = Forms.Screen.FromHandle(handle);
        PopupPlacement.LimitSize(this, screen, ScreenMargin);
        PopupPlacement.Clamp(this, screen, ScreenMargin);
    }

    private void ReloadSettings()
    {
        isLoadingSettings = true;
        AutoUpdateAppCheckBox.IsChecked = AppSettings.AutoUpdateApp;
        AutoUpdateCodexCheckBox.IsChecked = AppSettings.AutoUpdateCodex;
        TimeFormatChooser.SelectedIndex = AppSettings.Uses24HourTime ? 1 : 0;
        WeeklyPercentageChooser.SelectedIndex = AppSettings.ShowsWeeklyUsageUsed ? 1 : 0;
        isLoadingSettings = false;
        LoginError.Visibility = StartupSettingsButton.Visibility = Visibility.Collapsed;
        try
        {
            LaunchAtLoginCheckBox.IsChecked = AppSettings.LaunchAtLogin;
            if (AppSettings.LaunchAtLogin && AppSettings.StartupDisabledByWindows)
            {
                LoginError.Text = "Allow ChatGPT Usage in Windows Startup Settings to finish enabling launch at login.";
                LoginError.Visibility = StartupSettingsButton.Visibility = Visibility.Visible;
            }
        }
        catch { LoginError.Text = "Couldn’t read launch at login settings."; LoginError.Visibility = Visibility.Visible; }
        var selected = AppSettings.CodexExecutablePath;
        CodexDetectionText.Text = selected is null ? "Detected automatically" : "Selected manually";
        try { CodexPathText.Text = CodexCliUpdateService.ResolveExecutable(CodexUsageService.FindExecutable()) ?? ""; }
        catch { CodexPathText.Text = string.Empty; }
        var hasExecutable = !string.IsNullOrEmpty(CodexPathText.Text);
        CodexMissingText.Visibility = hasExecutable ? Visibility.Collapsed : Visibility.Visible;
        CodexPathText.Visibility = CodexDetectionText.Visibility = hasExecutable ? Visibility.Visible : Visibility.Collapsed;
        CodexPathText.ToolTip = CodexPathText.Text;
        AutomaticCodexButton.Visibility = selected is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void LaunchAtLogin_Click(object sender, RoutedEventArgs e)
    {
        try { AppSettings.LaunchAtLogin = LaunchAtLoginCheckBox.IsChecked == true; ReloadSettings(); }
        catch { ReloadSettings(); LoginError.Text = "Couldn’t change launch at login."; LoginError.Visibility = Visibility.Visible; }
    }

    private void StartupSettings_Click(object sender, RoutedEventArgs e) =>
        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:startupapps") { UseShellExecute = true });

    private async void ChooseCodex_Click(object sender, RoutedEventArgs e)
    {
        var picker = new Microsoft.Win32.OpenFileDialog { Title = "Choose Codex", Filter = "Codex executable (*.exe;*.cmd)|*.exe;*.cmd", CheckFileExists = true };
        if (picker.ShowDialog(this) != true) return;
        if (SelectExecutable(picker.FileName)) await RefreshCodexSelectionAsync();
    }

    private async void AutomaticCodex_Click(object sender, RoutedEventArgs e)
    {
        if (SelectExecutable(null)) await RefreshCodexSelectionAsync();
    }

    private async Task RefreshCodexSelectionAsync()
    {
        var usage = (UsageViewModel)DataContext;
        await usage.CodexExecutableDidChangeAsync();
    }

    private async void SignInToCodex_Click(object sender, RoutedEventArgs e) =>
        await ((UsageViewModel)DataContext).SignInToCodexAsync();

    private void SavePreference(Action save)
    {
        PreferenceError.Visibility = Visibility.Collapsed;
        try { save(); }
        catch
        {
            ReloadSettings();
            PreferenceError.Text = "Couldn’t save the setting.";
            PreferenceError.Visibility = Visibility.Visible;
        }
    }

    private void AutoUpdateApp_Click(object sender, RoutedEventArgs e) =>
        SavePreference(() => AppSettings.AutoUpdateApp = AutoUpdateAppCheckBox.IsChecked == true);

    private void AutoUpdateCodex_Click(object sender, RoutedEventArgs e) =>
        SavePreference(() => AppSettings.AutoUpdateCodex = AutoUpdateCodexCheckBox.IsChecked == true);

    private void TimeFormat_Changed(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        if (isLoadingSettings || DataContext is not UsageViewModel usage) return;
        SavePreference(() => AppSettings.Uses24HourTime = TimeFormatChooser.SelectedIndex == 1);
        usage.ApplyTimeFormat();
    }

    private void WeeklyPercentage_Changed(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        if (isLoadingSettings || DataContext is not UsageViewModel usage) return;
        SavePreference(() => AppSettings.ShowsWeeklyUsageUsed = WeeklyPercentageChooser.SelectedIndex == 1);
        usage.ApplyDashboardPreferences();
    }

    private void ChooseAccent_Click(object sender, RoutedEventArgs e)
    {
        using var picker = new Forms.ColorDialog
        {
            FullOpen = true,
            Color = System.Drawing.Color.FromArgb(unchecked((int)0xFF000000) | AppSettings.AccentRgb),
        };
        if (picker.ShowDialog(new DialogOwner(new WindowInteropHelper(this).Handle)) != Forms.DialogResult.OK) return;
        SetAccent(picker.Color.ToArgb());
    }

    private void ResetAccent_Click(object sender, RoutedEventArgs e) => SetAccent(AppSettings.DefaultAccentRgb);

    private void SetAccent(int rgb)
    {
        SavePreference(() => AppSettings.AccentRgb = rgb);
        ((UsageViewModel)DataContext).ApplyDashboardPreferences();
    }

    private sealed record DialogOwner(IntPtr Handle) : Forms.IWin32Window;

    private async void CheckCodexUpdate_Click(object sender, RoutedEventArgs e) =>
        await ((UsageViewModel)DataContext).CheckCodexUpdatesAsync(isManual: true);

    private async void InstallCodexUpdate_Click(object sender, RoutedEventArgs e) =>
        await ((UsageViewModel)DataContext).InstallCodexUpdateAsync();

    private void OpenCodexUpdate_Click(object sender, RoutedEventArgs e) =>
        ExternalLinkLauncher.TryOpen(((UsageViewModel)DataContext).CodexUpdateUrl);

    private bool SelectExecutable(string? path)
    {
        try { AppSettings.SelectExecutable(path); CodexError.Visibility = Visibility.Collapsed; ReloadSettings(); return true; }
        catch { CodexError.Text = "Couldn’t save the Codex selection. Choose an existing .exe or .cmd file."; CodexError.Visibility = Visibility.Visible; return false; }
    }

    private void OpenGitHub_Click(object sender, RoutedEventArgs e) =>
        ExternalLinkLauncher.TryOpen("https://github.com/asetho/ChatGPT-Usage");

    private async void CheckForUpdates_Click(object sender, RoutedEventArgs e) =>
        await ((UsageViewModel)DataContext).CheckForUpdatesManuallyAsync();

    private async void InstallUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (await ((UsageViewModel)DataContext).PrepareAvailableUpdateAsync())
            ((App)System.Windows.Application.Current).ExitApplication();
    }

    private void OpenUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (((UsageViewModel)DataContext).UpdateUrl is { } url) ExternalLinkLauncher.TryOpen(url);
    }

    private void Done_Click(object sender, RoutedEventArgs e) => Close();
}
