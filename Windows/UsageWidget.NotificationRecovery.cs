using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;
using Point = System.Windows.Point;
using Rectangle = System.Drawing.Rectangle;

namespace ChatGPTUsage.Windows;

public partial class UsageWidget
{
    private DispatcherTimer? notificationRecoveryTimer;
    private Point? notificationRecoveryPosition;

    internal void PauseNotificationRecovery() => notificationRecoveryTimer?.Stop();

    internal void RecoverAfterNotification()
    {
        if (!IsVisible || isDragging) return;

        if (notificationRecoveryTimer is null)
        {
            notificationRecoveryTimer = new DispatcherTimer(DispatcherPriority.Background);
            notificationRecoveryTimer.Tick += (_, _) => CheckNotificationOverlap();
        }

        // Let the banner's exit animation finish before checking for a leftover hit area.
        notificationRecoveryTimer.Stop();
        notificationRecoveryTimer.Interval = TimeSpan.FromMilliseconds(750);
        notificationRecoveryTimer.Start();
    }

    private void CheckNotificationOverlap()
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero || !GetWindowRect(handle, out var widgetRect))
        {
            FinishNotificationRecovery(restorePosition: false);
            return;
        }

        var widget = widgetRect.Bounds;
        var original = notificationRecoveryPosition ?? new Point(widget.Left, widget.Top);
        var workArea = Forms.Screen.FromHandle(handle).WorkingArea;
        var center = new NativePoint((int)original.X + widget.Width / 2, (int)original.Y + widget.Height / 2);
        var margin = (int)Math.Round(ScreenMargin * VisualTreeHelper.GetDpi(this).DpiScaleY);

        if (!TryGetNotificationBounds(center, workArea, margin, out var notification))
        {
            FinishNotificationRecovery(restorePosition: true);
            return;
        }

        if (notificationRecoveryPosition is not null) return;

        var top = notification.Top - widget.Height - margin;
        if (top < workArea.Top || !RestorePosition(new Point(original.X, top)))
        {
            FinishNotificationRecovery(restorePosition: false);
            return;
        }

        // Keep the user's saved position while the widget is temporarily above the shell surface.
        notificationRecoveryPosition = original;
        notificationRecoveryTimer!.Interval = TimeSpan.FromSeconds(1);
    }

    private void FinishNotificationRecovery(bool restorePosition)
    {
        notificationRecoveryTimer?.Stop();
        var original = notificationRecoveryPosition;
        notificationRecoveryPosition = null;
        if (restorePosition && original is { } position)
        {
            RestorePosition(position);
            QueuePositionUpdate();
        }
    }

    private static bool TryGetNotificationBounds(NativePoint center, Rectangle workArea, int margin, out Rectangle bounds)
    {
        bounds = default;
        var window = GetAncestor(WindowFromPoint(center), 2); // GA_ROOT
        if (window == IntPtr.Zero || !GetWindowRect(window, out var nativeBounds)) return false;

        bounds = nativeBounds.Bounds;
        if (bounds.Height > workArea.Height / 3 || bounds.Width > workArea.Width / 2 ||
            Math.Abs(bounds.Bottom - workArea.Bottom) > margin || !bounds.Contains(center.X, center.Y))
        {
            return false;
        }

        var className = new StringBuilder(64);
        GetClassName(window, className, className.Capacity);
        if (className.ToString() != "Windows.UI.Core.CoreWindow") return false;

        GetWindowThreadProcessId(window, out var processId);
        try
        {
            using var process = Process.GetProcessById((int)processId);
            return process.ProcessName.Equals("ShellExperienceHost", StringComparison.OrdinalIgnoreCase);
        }
        catch (ArgumentException)
        {
            return false; // The shell window disappeared while it was being inspected.
        }
        catch (InvalidOperationException)
        {
            return false; // The shell process exited before its name could be read.
        }
        catch (Win32Exception)
        {
            return false; // The shell process name could not be read.
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct NativePoint(int x, int y)
    {
        public readonly int X = x;
        public readonly int Y = y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect
    {
        public int Left, Top, Right, Bottom;
        public readonly Rectangle Bounds => Rectangle.FromLTRB(Left, Top, Right, Bottom);
    }

    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(NativePoint point);

    [DllImport("user32.dll")]
    private static extern IntPtr GetAncestor(IntPtr window, uint flags);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowRect(IntPtr window, out NativeRect rect);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr window, StringBuilder name, int count);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
}
