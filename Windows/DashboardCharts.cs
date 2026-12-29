using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Media;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;
using Control = System.Windows.Controls.Control;

namespace ChatGPTUsage.Windows;

public sealed class DashboardMetric : Control
{
    public static readonly DependencyProperty CaptionProperty = DependencyProperty.Register(
        nameof(Caption), typeof(string), typeof(DashboardMetric), new PropertyMetadata(""));
    public static readonly DependencyProperty ValueProperty = DependencyProperty.Register(
        nameof(Value), typeof(string), typeof(DashboardMetric), new PropertyMetadata(""));
    public static readonly DependencyProperty ShowsInfoProperty = DependencyProperty.Register(
        nameof(ShowsInfo), typeof(bool), typeof(DashboardMetric), new PropertyMetadata(false));

    public string Caption { get => (string)GetValue(CaptionProperty); set => SetValue(CaptionProperty, value); }
    public string Value { get => (string)GetValue(ValueProperty); set => SetValue(ValueProperty, value); }
    public bool ShowsInfo { get => (bool)GetValue(ShowsInfoProperty); set => SetValue(ShowsInfoProperty, value); }

    protected override AutomationPeer OnCreateAutomationPeer() => new MetricAutomationPeer(this);

    private sealed class MetricAutomationPeer(DashboardMetric metric) : FrameworkElementAutomationPeer(metric)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Text;
        protected override string GetNameCore() => $"{metric.Caption}: {metric.Value}";
        protected override string GetHelpTextCore() => metric.ToolTip as string ?? base.GetHelpTextCore();
    }
}

public sealed class DashboardBar : FrameworkElement
{
    public static readonly DependencyProperty SlicesProperty = DependencyProperty.Register(
        nameof(Slices), typeof(IReadOnlyList<DashboardSlice>), typeof(DashboardBar),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty AccentProperty = DependencyProperty.Register(
        nameof(Accent), typeof(Brush), typeof(DashboardBar),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty SegmentWidthProperty = DependencyProperty.Register(
        nameof(SegmentWidth), typeof(double), typeof(DashboardBar),
        new FrameworkPropertyMetadata(7d, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty IsDistributionProperty = DependencyProperty.Register(
        nameof(IsDistribution), typeof(bool), typeof(DashboardBar),
        new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<DashboardSlice>? Slices
    {
        get => (IReadOnlyList<DashboardSlice>?)GetValue(SlicesProperty);
        set => SetValue(SlicesProperty, value);
    }

    public Brush? Accent { get => (Brush?)GetValue(AccentProperty); set => SetValue(AccentProperty, value); }
    public double SegmentWidth { get => (double)GetValue(SegmentWidthProperty); set => SetValue(SegmentWidthProperty, value); }
    public bool IsDistribution { get => (bool)GetValue(IsDistributionProperty); set => SetValue(IsDistributionProperty, value); }

    protected override void OnRender(DrawingContext drawing)
    {
        if (ActualWidth <= 0 || ActualHeight <= 0) return;
        var slices = Slices ?? [];
        const double gap = 2;
        int count = Math.Max(1, (int)Math.Round((ActualWidth + gap) / (Math.Max(SegmentWidth, 1) + gap)));
        double width = (ActualWidth - (count - 1) * gap) / count;
        var slots = DashboardUsage.SegmentCounts(slices, count, IsDistribution);

        int start = 0;
        if (Accent is { } accent)
        {
            for (int slice = 0; slice < slots.Count; slice++)
            {
                drawing.PushOpacity(slices[slice].Opacity);
                for (int index = start; index < start + slots[slice]; index++)
                {
                    var bounds = new Rect(index * (width + gap), 0, width, ActualHeight);
                    drawing.DrawRoundedRectangle(accent, null, bounds, 1.5, 1.5);
                }
                drawing.Pop();
                start += slots[slice];
            }
        }
        for (int index = start; index < count; index++)
        {
            var bounds = new Rect(index * (width + gap), 0, width, ActualHeight);
            drawing.DrawRoundedRectangle(DashboardPalette.Empty, null, bounds, 1.5, 1.5);
        }
    }
}

public sealed class DashboardDayGrid : FrameworkElement
{
    public static readonly DependencyProperty DayProperty = DependencyProperty.Register(
        nameof(Day), typeof(DashboardDay), typeof(DashboardDayGrid),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty AccentProperty = DependencyProperty.Register(
        nameof(Accent), typeof(Brush), typeof(DashboardDayGrid),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public DashboardDay? Day { get => (DashboardDay?)GetValue(DayProperty); set => SetValue(DayProperty, value); }
    public Brush? Accent { get => (Brush?)GetValue(AccentProperty); set => SetValue(AccentProperty, value); }

    protected override void OnRender(DrawingContext drawing)
    {
        if (Day is not { } day) return;
        var fill = day.IsToday ? Accent ?? DashboardPalette.PreviousDay : DashboardPalette.PreviousDay;
        for (int row = 0; row < 8; row++)
        {
            for (int column = 0; column < 4; column++)
            {
                var bounds = new Rect(column * 8, (7 - row) * 8, 6, 6);
                drawing.DrawRoundedRectangle(row * 4 + column < day.Filled ? fill : DashboardPalette.Empty,
                    null, bounds, 1, 1);
            }
        }
    }
}

internal static class DashboardPalette
{
    internal static Brush Empty { get; } = MakeBrush(28, 255, 255, 255);
    internal static Brush PreviousDay { get; } = MakeBrush(87, 255, 255, 255);

    private static Brush MakeBrush(byte opacity, byte red, byte green, byte blue)
    {
        var brush = new SolidColorBrush(Color.FromArgb(opacity, red, green, blue));
        brush.Freeze();
        return brush;
    }
}
