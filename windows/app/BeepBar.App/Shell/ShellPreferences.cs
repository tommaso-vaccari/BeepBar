namespace BeepBar.App;

internal enum ShellTheme { System, Light, Dark }

/// <summary>How the app looks on this computer.</summary>
internal sealed record ShellPreferences(ShellTheme Theme = ShellTheme.System)
{
    public static ShellPreferences Load(string path) => PreferenceFile.Load<ShellPreferences>(path) is { } saved && Enum.IsDefined(saved.Theme) ? saved : new();
    public void Save(string path) => PreferenceFile.Save(path, this);
}
