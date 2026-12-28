using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>One picture of the notification area icon.</summary>
/// <param name="Fill">0 to 1, how much of the cap is full. Only for a sync.</param>
/// <param name="Scale">Of the cap around its centre: 1 except at the end of a sync.</param>
internal readonly record struct TrayIconFrame(TrayIcon Icon, double Fill = 0, double Scale = 1)
{
    /// <summary>To half a pixel: the frames of an animation that would look the same are one.</summary>
    public TrayIconFrame At(int size) => new(Icon, Math.Round(Fill * size * 2) / (size * 2), Math.Round(Scale * size * 2) / (size * 2));
}

/// <summary>
/// Draws the cap of the Mac's menu bar (MenuPanelIcon.swift, the same numbers) at any size: one colour, no ground. The
/// cap is as wide as the image, as the cloud of OneDrive is. What is left above and below it is the place of the badge.
/// </summary>
internal static class TrayIconDrawing
{
    // The design's 24 x 18 canvas, y down. The image shows the square around the ink of the cap.
    private const double Side = 15.6, Left = 4.2, HalfStroke = 0.675, FillTop = 3.475, FillBottom = 14.575, CentreX = 12, CentreY = (FillTop + FillBottom) / 2;
    private const double Top = CentreY - Side / 2;
    /// <summary>With a badge the cap goes to the bottom of the image, or there would be no gap between the two.</summary>
    private const double BadgeShift = Top + Side - FillBottom;
    private const double BadgeRadius = 2.2, BadgeX = Left + Side - BadgeRadius, BadgeY = Top + BadgeRadius;
    private static readonly (double X, double Y)[][] Cap = MakeCap();

    private static (double, double)[][] MakeCap()
    {
        var skull = new List<(double, double)> { (6.5, 11.6) };
        void Curve(double x0, double y0, double x1, double y1, double x2, double y2, double x3, double y3)
        {
            const int Steps = 8;
            for (int i = 0; i <= Steps; i++)
            {
                double t = (double)i / Steps, u = 1 - t;
                double Mix(double a, double b, double c, double d) => u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
                skull.Add((Mix(x0, x1, x2, x3), Mix(y0, y1, y2, y3)));
            }
        }
        Curve(6.5, 15.8, 8, 17.3, 9.9, 18, 12, 18);
        Curve(12, 18, 14.1, 18, 16, 17.3, 17.5, 15.8);
        skull.Add((17.5, 11.6));
        (double, double)[][] lines = [[(12, 5), (21.5, 9.5), (12, 14), (2.5, 9.5), (12, 5)], [.. skull], [(21.5, 9.5), (21.5, 14.5)]];
        return [.. lines.Select(line => line.Select(p => (0.75 * p.Item1 + 3, 0.75 * p.Item2 + 0.4)).ToArray())];
    }

    /// <summary>How opaque each pixel is, top row first.</summary>
    public static byte[] Draw(TrayIconFrame frame, int size)
    {
        var pixels = new byte[size * size];
        double pixel = Side / size;
        bool badge = frame.Icon is TrayIcon.NeedsYou or TrayIcon.Retrying, fills = frame.Icon is TrayIcon.Syncing or TrayIcon.Cancelling;
        double strength = frame.Icon == TrayIcon.Dimmed ? 0.4 : 1, full = FillBottom - (FillBottom - FillTop + pixel) * Math.Clamp(frame.Fill, 0, 1); // past the top, or the last row stays pale
        for (int row = 0; row < size; row++)
        {
            double y = Top + (row + 0.5) * pixel;
            // The part of this row that is below the edge of the fill.
            double alpha = fills ? 0.3 + 0.7 * Math.Clamp((y - full) / pixel + 0.5, 0, 1) : strength;
            double capY = CentreY + (y - (badge ? BadgeShift : 0) - CentreY) / frame.Scale;
            for (int column = 0; column < size; column++)
            {
                double x = Left + (column + 0.5) * pixel;
                double value = alpha * Covered((Distance(CentreX + (x - CentreX) / frame.Scale, capY) - HalfStroke) * frame.Scale, pixel);
                if (badge)
                {
                    double centre = Math.Sqrt((x - BadgeX) * (x - BadgeX) + (y - BadgeY) * (y - BadgeY));
                    value = Math.Max(value, Covered(frame.Icon == TrayIcon.NeedsYou ? centre - BadgeRadius : Math.Abs(centre - (BadgeRadius - 0.5)) - 0.5, pixel));
                }
                pixels[row * size + column] = (byte)Math.Round(value * 255);
            }
        }
        return pixels;
    }

    private static double Covered(double outside, double pixel) => Math.Clamp(0.5 - outside / pixel, 0, 1);

    /// <summary>From the middle of the nearest line of the cap. Lines with round ends and joins are all the points near enough.</summary>
    private static double Distance(double x, double y)
    {
        double nearest = double.MaxValue;
        foreach (var line in Cap)
        {
            for (int i = 1; i < line.Length; i++)
            {
                var (ax, ay) = line[i - 1];
                double dx = line[i].X - ax, dy = line[i].Y - ay, length = dx * dx + dy * dy;
                double t = length == 0 ? 0 : Math.Clamp(((x - ax) * dx + (y - ay) * dy) / length, 0, 1);
                double px = x - ax - t * dx, py = y - ay - t * dy;
                nearest = Math.Min(nearest, px * px + py * py);
            }
        }
        return Math.Sqrt(nearest);
    }

    /// <summary>The image as an icon resource: a 32-bit bitmap, bottom row first, and an empty mask.</summary>
    public static byte[] Resource(TrayIconFrame frame, int size, bool lightTaskbar)
    {
        const int Header = 40;
        byte ink = lightTaskbar ? (byte)0x1a : (byte)0xff;
        byte[] pixels = Draw(frame, size), resource = new byte[Header + size * size * 4 + (size + 31) / 32 * 4 * size];
        foreach (var (at, value) in new[] { (0, Header), (4, size), (8, size * 2), (12, 1 | 32 << 16), (20, resource.Length - Header) })
            BitConverter.TryWriteBytes(resource.AsSpan(at), value);
        for (int i = 0; i < pixels.Length; i++)
        {
            int to = Header + ((size - 1 - i / size) * size + i % size) * 4;
            resource[to] = resource[to + 1] = resource[to + 2] = ink;
            resource[to + 3] = pixels[i];
        }
        return resource;
    }
}

/// <summary>
/// The movements of the Mac's menu bar icon (MenuBarIconAnimator): the cap fills with the sync, empties when it is
/// stopped, and jumps when it succeeds. It has no clock: the caller calls <see cref="Step"/> while <see cref="IsMoving"/>.
/// </summary>
internal sealed class TrayIconMotion(TimeProvider time)
{
    private static readonly TimeSpan FillTime = TimeSpan.FromSeconds(0.32), JumpTime = TimeSpan.FromSeconds(0.5);
    private enum Move { None, Fill, Finish, Drain, Jump }

    private (TrayIcon Icon, double? Progress) _shown = (TrayIcon.Idle, null);
    private DateTimeOffset? _lastSync;
    private Move _move;
    private long _started;
    private double _from, _to;

    public TrayIconFrame Frame { get; private set; } = new(TrayIcon.Idle);
    public bool IsMoving => _move != Move.None;

    /// <param name="lastSync">When a sync last succeeded. Only a new one makes the cap jump: a stopped or postponed run does not.</param>
    /// <param name="animated">False when Windows shows no animations, or the icon is not there.</param>
    public void Show(TrayIcon icon, double? progress, DateTimeOffset? lastSync, bool animated)
    {
        bool succeeded = lastSync is not null && lastSync != _lastSync;
        _lastSync = lastSync ?? _lastSync;
        var before = _shown.Icon;
        if (_shown == (icon, progress) && (animated || !IsMoving)) return;
        _shown = (icon, progress);
        // Before the total is known a sliver shows that something started.
        double fill = icon == TrayIcon.Syncing ? Math.Clamp(progress ?? 0.04, 0, 1) : 0;
        if (!animated) { Rest(new(icon, fill)); return; }
        // The engine can be ready before the cap is empty.
        if (before == TrayIcon.Cancelling && icon == TrayIcon.Idle && IsMoving) return;
        if (icon == TrayIcon.Syncing) Start(Move.Fill, before == TrayIcon.Syncing ? Frame.Fill : 0, fill);
        else if (icon == TrayIcon.Cancelling) Start(Move.Drain, Frame.Fill, 0);
        else if (icon == TrayIcon.Idle && before == TrayIcon.Syncing && succeeded) Start(Move.Finish, Frame.Fill, 1);
        else Rest(new(icon));
    }

    public void Step()
    {
        if (!IsMoving) return;
        double part = Math.Min(1, time.GetElapsedTime(_started) / (_move == Move.Jump ? JumpTime : FillTime));
        if (_move == Move.Jump)
        {
            // The cap is as wide as the image, so where the Mac's grows by 18% this one shrinks by as much.
            const double Peak = 0.4;
            double jump = part < Peak ? Curve(part / Peak, 0.34, 1.56, 0.64, 1) : 1 - Curve((part - Peak) / (1 - Peak), 0.34, 1.56, 0.64, 1);
            Frame = new(TrayIcon.Idle, 0, 1 - 0.18 * jump);
            if (part >= 1) Rest(new(TrayIcon.Idle));
            return;
        }
        Frame = Frame with { Fill = _from + (_to - _from) * Curve(part, 0.2, 0.8, 0.2, 1) };
        if (part < 1) return;
        if (_move == Move.Finish) (_move, _started, Frame) = (Move.Jump, time.GetTimestamp(), new(TrayIcon.Idle));
        else Rest(_move == Move.Drain ? new(TrayIcon.Idle) : Frame);
    }

    private void Start(Move move, double from, double to)
    {
        (_move, _started, _from, _to) = (move, time.GetTimestamp(), from, to);
        Frame = new(move == Move.Drain ? TrayIcon.Cancelling : TrayIcon.Syncing, from);
        if (from == to && move != Move.Finish) Rest(move == Move.Drain ? new(TrayIcon.Idle) : Frame);
    }

    private void Rest(TrayIconFrame frame) => (_move, Frame) = (Move.None, frame);

    /// <summary>A CSS cubic-bezier at <paramref name="x"/>.</summary>
    private static double Curve(double x, double x1, double y1, double x2, double y2)
    {
        if (x is <= 0 or >= 1) return Math.Clamp(x, 0, 1);
        static double At(double t, double a, double b) => 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t;
        double low = 0, high = 1;
        for (int i = 0; i < 32; i++)
        {
            double t = (low + high) / 2;
            if (At(t, x1, x2) < x) low = t; else high = t;
        }
        return At((low + high) / 2, y1, y2);
    }
}
