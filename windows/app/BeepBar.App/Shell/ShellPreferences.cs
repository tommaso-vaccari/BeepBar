namespace BeepBar.App;

internal enum ShellTheme { System, Light, Dark }

/// <summary>The course pane of Home, as the boards of Windows have it. The Mac has three others beside the column.</summary>
internal enum HomeLayout { Column, Strip, Rows, Grid }

/// <summary>How the app looks on this computer.</summary>
internal sealed record ShellPreferences(ShellTheme Theme = ShellTheme.System, HomeLayout Home = HomeLayout.Column)
{
    /// <summary>A value that this version does not know falls back alone, and the others stay.</summary>
    public static ShellPreferences Load(string path) => PreferenceFile.Load<ShellPreferences>(path) is { } saved
        ? new(Enum.IsDefined(saved.Theme) ? saved.Theme : ShellTheme.System, Enum.IsDefined(saved.Home) ? saved.Home : HomeLayout.Column) : new();
    public void Save(string path) => PreferenceFile.Save(path, this);
}
