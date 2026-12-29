using System.Globalization;

namespace BeepBar.App;

/// <summary>How lectures play on this computer. The Mac keeps these in the app too, not in the engine.</summary>
/// <param name="Speed">One of <see cref="Speeds"/>.</param>
/// <param name="MediaControls">The media controls of Windows show the lecture and its keys work.</param>
internal sealed record PlayerPreferences(double Speed = 1, bool MediaControls = true)
{
    public static readonly double[] Speeds = [.5, .75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 3.5, 4];
    public const int SkipSeconds = 10;

    /// <summary>What was saved, with the usual speed for one that is not offered.</summary>
    public static PlayerPreferences Known(PlayerPreferences saved) => Speeds.Contains(saved.Speed) ? saved : saved with { Speed = 1 };

    public static string Label(double speed, CultureInfo culture) => speed.ToString("0.##", culture) + "×";
}
