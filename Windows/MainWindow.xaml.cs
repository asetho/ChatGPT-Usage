using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace ChatGPTUsage.Windows;

public partial class MainWindow : Window
{
    private const double ScreenMargin = 10;
    private readonly double popupWidth;
    private Forms.Screen? anchorScreen;
    private readonly DispatcherTimer notificationActivationTimer = new(DispatcherPriority.Background)
    {
        Interval = TimeSpan.FromSeconds(1)
    };
    private uint? notificationInputTime;
    private bool canClose;
    private bool popupFitQueued;
    private bool isFittingPopup;
    private SettingsWindow? settingsWindow;

    public MainWindow(UsageViewModel usage)
    {
        InitializeComponent();
        popupWidth = Width;
        notificationActivationTimer.Tick += FinishNotificationActivation;
        Closed += (_, _) => ClearNotificationActivation();
        DataContext = usage;
        DpiChanged += (_, _) => QueuePopupFit();
    }

    public void ShowNearBottomRight()
    {
        ClearNotificationActivation();
        ShowUsage();
    }

    internal void ShowFromNotificationArea(bool showCliUpdate = false)
    {
        ClearNotificationActivation();
        notificationInputTime = ReadLastInputTime();
        ShowUsage();
        if (showCliUpdate) CodexPanel.BringIntoView();
        if (notificationInputTime.HasValue)
            notificationActivationTimer.Start();
    }

    private void ShowUsage()
    {
        var usage = (UsageViewModel)DataContext;
        anchorScreen = Forms.Screen.FromPoint(Forms.Cursor.Position);
        PopupPlacement.AlignBottomRight(this, anchorScreen, ScreenMargin);
        usage.UpdateFreshnessStatus();
        _ = usage.RefreshAsync();
        Show();
        ContentScrollViewer.ScrollToTop();
        UpdateLayout();
        FitPopupToContent();
        PositionNearBottomRight();
        Activate();
    }

    public void AllowClose() => canClose = true;

    private void Window_Deactivated(object sender, EventArgs e)
    {
        // The notification area can briefly take focus back after opening the popup.
        if (IsNotificationInputUnchanged()) return;
        ClearNotificationActivation();
        Hide();
    }

    private void FinishNotificationActivation(object? sender, EventArgs e)
    {
        var shouldReactivate = IsVisible && !IsActive && IsNotificationInputUnchanged();
        ClearNotificationActivation();
        if (shouldReactivate) Activate();
    }

    private bool IsNotificationInputUnchanged() =>
        notificationInputTime is { } inputTime && ReadLastInputTime() == inputTime;

    private void ClearNotificationActivation()
    {
        notificationActivationTimer.Stop();
        notificationInputTime = null;
    }

    private static uint? ReadLastInputTime()
    {
        var input = new LastInputInfo { Size = (uint)Marshal.SizeOf<LastInputInfo>() };
        return GetLastInputInfo(ref input) ? input.Time : null;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LastInputInfo
    {
        internal uint Size;
        internal uint Time;
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetLastInputInfo(ref LastInputInfo input);

    private void Window_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (IsVisible)
        {
            PositionNearBottomRight();
        }
    }

    private void Window_Loaded(object sender, RoutedEventArgs e) => QueuePopupFit();

    private void LayoutPart_SizeChanged(object sender, SizeChangedEventArgs e) => QueuePopupFit();

    private void Disclosure_Changed(object sender, RoutedEventArgs e) => QueuePopupFit();

    private void QueuePopupFit()
    {
        if (!IsLoaded || popupFitQueued || isFittingPopup)
        {
            return;
        }

        popupFitQueued = true;
        _ = Dispatcher.BeginInvoke(new Action(() =>
        {
            popupFitQueued = false;
            FitPopupToContent();
        }));
    }

    private void FitPopupToContent()
    {
        if (!IsLoaded || isFittingPopup)
        {
            return;
        }

        isFittingPopup = true;
        try
        {
            PopupPlacement.LimitSize(this, anchorScreen ?? Forms.Screen.PrimaryScreen!, ScreenMargin);
            // WPF can derive Width from the old pixel bounds when a hidden window changes DPI.
            Width = popupWidth;
            UpdateLayout();

            var borderHeight = RootBorder.Padding.Top + RootBorder.Padding.Bottom
                + RootBorder.BorderThickness.Top + RootBorder.BorderThickness.Bottom;
            var footerHeight = FooterPanel.DesiredSize.Height;
            var headerHeight = HeaderPanel.DesiredSize.Height;
            var contentHeight = ContentStack.DesiredSize.Height;
            var targetHeight = Math.Min(MaxHeight, Math.Ceiling(borderHeight + headerHeight + footerHeight + contentHeight));

            SizeToContent = System.Windows.SizeToContent.Manual;
            Height = Math.Max(1, targetHeight);
            PositionNearBottomRight();
        }
        finally
        {
            isFittingPopup = false;
        }
    }

    private void PositionNearBottomRight()
    {
        PopupPlacement.AlignBottomRight(this, anchorScreen ?? Forms.Screen.PrimaryScreen!, ScreenMargin);
    }

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        base.OnClosing(e);
        if (!canClose)
        {
            e.Cancel = true;
            Hide();
        }
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await ((UsageViewModel)DataContext).RefreshAsync();

    private void OpenUsage_Click(object sender, RoutedEventArgs e) =>
        ExternalLinkLauncher.TryOpen("https://chatgpt.com/settings/usage?tab=overview");

    private void OpenChatGPT_Click(object sender, RoutedEventArgs e) => ChatGPTLauncher.Open();

    private void OpenReserveGuide_Click(object sender, RoutedEventArgs e) =>
        ExternalLinkLauncher.TryOpen("https://help-lb.openai.com/en/articles/20001499-luna-reserve-in-codex-and-chatgpt-work");

    private async void InstallUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (await ((UsageViewModel)DataContext).PrepareAvailableUpdateAsync())
            ((App)System.Windows.Application.Current).ExitApplication();
    }

    private async void InstallCodexUpdate_Click(object sender, RoutedEventArgs e) =>
        await ((UsageViewModel)DataContext).InstallCodexUpdateAsync();

    private void OpenCodexUpdate_Click(object sender, RoutedEventArgs e) =>
        ExternalLinkLauncher.TryOpen(((UsageViewModel)DataContext).CodexUpdateUrl);

    private void OpenUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (((UsageViewModel)DataContext).UpdateUrl is { } url)
        {
            ExternalLinkLauncher.TryOpen(url);
        }
    }

    private void Settings_Click(object sender, RoutedEventArgs e)
    {
        ClearNotificationActivation();
        Hide();

        if (settingsWindow is { } existing)
        {
            if (existing.WindowState == WindowState.Minimized) existing.WindowState = WindowState.Normal;
            existing.Activate();
            return;
        }

        var settings = new SettingsWindow((UsageViewModel)DataContext);
        settings.Closed += (_, _) => settingsWindow = null;
        settingsWindow = settings;
        settings.Show();
    }

    private void Quit_Click(object sender, RoutedEventArgs e) => ((App)System.Windows.Application.Current).ExitApplication();
}
