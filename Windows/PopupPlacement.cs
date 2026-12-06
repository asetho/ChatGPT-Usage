using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Forms = System.Windows.Forms;

namespace ChatGPTUsage.Windows;

internal static class PopupPlacement
{
    private const uint MoveOnly = 0x0001 | 0x0004 | 0x0010; // Keep size, z-order, and activation.

    public static void LimitSize(Window window, Forms.Screen screen, double margin)
    {
        var dpi = VisualTreeHelper.GetDpi(window);
        var area = screen.WorkingArea;
        window.MaxHeight = Math.Max(1, area.Height / dpi.DpiScaleY - margin * 2);
        window.MaxWidth = Math.Max(1, area.Width / dpi.DpiScaleX - margin * 2);
    }

    public static void AlignBottomRight(Window window, Forms.Screen screen, double margin)
    {
        var handle = new WindowInteropHelper(window).EnsureHandle();
        var area = screen.WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(window);
        var horizontalMargin = (int)Math.Round(margin * dpi.DpiScaleX);
        var verticalMargin = (int)Math.Round(margin * dpi.DpiScaleY);
        var width = window.ActualWidth > 0 ? window.ActualWidth : window.Width;
        var height = window.ActualHeight > 0 ? window.ActualHeight : Math.Max(1, window.DesiredSize.Height);
        var x = Math.Max(area.Left + horizontalMargin, area.Right - (int)Math.Ceiling(width * dpi.DpiScaleX) - horizontalMargin);
        var y = Math.Max(area.Top + verticalMargin, area.Bottom - (int)Math.Ceiling(height * dpi.DpiScaleY) - verticalMargin);
        _ = SetWindowPos(handle, IntPtr.Zero, x, y, 0, 0, MoveOnly);
    }

    public static void Clamp(Window window, Forms.Screen screen, double margin)
    {
        var handle = new WindowInteropHelper(window).Handle;
        if (!GetWindowRect(handle, out var bounds)) return;
        var area = screen.WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(window);
        var horizontalMargin = (int)Math.Round(margin * dpi.DpiScaleX);
        var verticalMargin = (int)Math.Round(margin * dpi.DpiScaleY);
        var x = Math.Clamp(bounds.Left, area.Left + horizontalMargin,
            Math.Max(area.Left + horizontalMargin, area.Right - (bounds.Right - bounds.Left) - horizontalMargin));
        var y = Math.Clamp(bounds.Top, area.Top + verticalMargin,
            Math.Max(area.Top + verticalMargin, area.Bottom - (bounds.Bottom - bounds.Top) - verticalMargin));
        if (x != bounds.Left || y != bounds.Top) _ = SetWindowPos(handle, IntPtr.Zero, x, y, 0, 0, MoveOnly);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowRect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowRect(IntPtr window, out WindowRect rectangle);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);
}
