namespace BeepBar.App;

/// <summary>Physical pixels in virtual screen coordinates.</summary>
internal readonly record struct PixelRect(int X, int Y, int Width, int Height)
{
    public int Right => X + Width;
    public int Bottom => Y + Height;
    public int CenterX => X + Width / 2;
    public int CenterY => Y + Height / 2;
}

internal enum TaskbarEdge { Bottom, Top, Left, Right }

/// <summary>Where the tray panel opens: next to the taskbar, centred on the icon, always inside the work area.</summary>
internal static class FlyoutPlacement
{
    private const int Gap = 8;

    /// <param name="width">DIPs, like <paramref name="height"/>.</param>
    /// <param name="scale">Scale of the monitor that shows the icon.</param>
    /// <param name="hidden">Where the taskbar is when it hides itself: it then takes no space from the work area.</param>
    public static (PixelRect Bounds, TaskbarEdge Edge) Place(PixelRect icon, PixelRect work, PixelRect monitor, double width, double height, double scale,
        TaskbarEdge hidden = TaskbarEdge.Bottom)
    {
        int gap = (int)Math.Round(Gap * scale);
        int w = Math.Min((int)Math.Round(width * scale), work.Width - 2 * gap);
        int h = Math.Min((int)Math.Ceiling(height * scale), work.Height - 2 * gap);
        var visible = Edge(work, monitor);
        var edge = visible ?? hidden;
        int x = edge switch { TaskbarEdge.Left => work.X, TaskbarEdge.Right => work.Right, _ => icon.CenterX - w / 2 };
        int y = edge switch
        {
            // Not next to the icon: one in the overflow area goes when the panel takes the focus, and would leave it in mid-air.
            TaskbarEdge.Bottom when visible is not null => work.Bottom,
            TaskbarEdge.Top when visible is not null => work.Y,
            // A taskbar that hides itself is over the work area: keep off the icon.
            TaskbarEdge.Bottom => icon.Y - gap - h,
            TaskbarEdge.Top => icon.Bottom + gap,
            _ => icon.CenterY - h / 2,
        };
        return (new PixelRect(Math.Clamp(x, work.X + gap, work.Right - gap - w), Math.Clamp(y, work.Y + gap, work.Bottom - gap - h), w, h), edge);
    }

    private static TaskbarEdge? Edge(PixelRect work, PixelRect monitor)
    {
        if (work.Bottom < monitor.Bottom) return TaskbarEdge.Bottom;
        if (work.Y > monitor.Y) return TaskbarEdge.Top;
        if (work.X > monitor.X) return TaskbarEdge.Left;
        if (work.Right < monitor.Right) return TaskbarEdge.Right;
        return null;
    }
}
