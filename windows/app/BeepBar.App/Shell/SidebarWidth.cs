namespace BeepBar.App;

/// <summary>How wide the open sidebar is, in DIPs. The user drags its edge; the page beside it always keeps the least it needs.</summary>
internal static class SidebarWidth
{
    public const double Least = 272, Most = 480, Page = 560;

    /// <summary>The width for a window of <paramref name="window"/>: what the user wanted, as far as there is room.</summary>
    public static double Fit(double wanted, double window) => Math.Max(Least, Math.Min(Math.Min(wanted, Most), window - Page));

    /// <summary>A saved width that makes no sense is the usual one.</summary>
    public static double Known(double saved) => saved is >= Least and <= Most ? saved : Least;
}
