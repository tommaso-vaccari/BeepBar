namespace BeepBar.App;

/// <summary>
/// Whether a Windows contrast theme is on (#850), as <see cref="ContrastWatch"/> last read it: drawing costs a boolean, not a
/// question to Windows. Screens follow it with <see cref="Look.Follow"/>. UI thread only.
/// </summary>
internal static class Contrast
{
    public static bool IsOn { get; private set; }

    /// <summary>Grows with every change. A screen that was out of the window meanwhile sees that its colours are old.</summary>
    public static int Version { get; private set; }

    /// <summary>The screens on display draw again.</summary>
    public static event Action? Changed;

    /// <summary>Windows says that colours changed. From one contrast theme to another they are others too; without one they are the palette's, as before.</summary>
    /// <param name="again">Draws also without a contrast theme.</param>
    public static void Read(bool isOn, bool again = false)
    {
        if (!isOn && !IsOn && !again) return;
        IsOn = isOn;
        Version++;
        Changed?.Invoke();
    }

    /// <summary>The theme dictionary to draw with. A contrast theme goes before light and dark.</summary>
    public static string Dictionary(bool isContrast, bool isDark) => isContrast ? "HighContrast" : isDark ? "Dark" : "Light";
}
