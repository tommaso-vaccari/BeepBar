using System.Text.Json.Serialization;

namespace BeepBar.App;

internal enum ShellTheme { System, Light, Dark }

/// <summary>The course pane of Home. The file keeps the number: 1 to 3 were layouts that are gone, and read as the column.</summary>
internal enum HomeLayout { Column = 0, Week = 4, Mosaic = 5, Semester = 6 }

/// <summary>The colours the app ships, in the Mac's order, and the user's own. The names are those of the Theme/Palette.*.xaml files.</summary>
internal enum Palette { Politecnico, Classica, Carta, Nebbia, Nitido, Aurora, Custom }

/// <summary>What the app itself remembers on this computer: how it looks, and what it does without the engine.</summary>
/// <param name="IsSetUp">The first run is over: a window can open before the engine has said so.</param>
/// <param name="Language">The engine's setting, null until the user has one: the first texts come before the engine.</param>
/// <param name="Custom">The user's own palette, also while another one is used.</param>
/// <param name="TourSeen">The guided tour opened once: from then on only when it is asked for.</param>
/// <param name="AgentsNoticeSeen">The notice about AI agents is handled for good (#985).</param>
/// <param name="Sidebar">How wide the user made it.</param>
/// <param name="ChecksForUpdates">As on the Mac, until the user says otherwise.</param>
/// <param name="InstallsUpdates">Without asking, as on the Mac: only once the user says so.</param>
/// <param name="TriedUpdate">The last version that was installed without asking, or asked about.</param>
/// <param name="UpdateWaitingSince">Since when an update has waited for BeepBar to be free; kept over a restart (#865).</param>
internal sealed record ShellPreferences(ShellTheme Theme = ShellTheme.System, HomeLayout Home = HomeLayout.Column, Palette Palette = Palette.Politecnico, bool IsSetUp = false, bool ChecksForUpdates = true, string? Language = null, [property: JsonConverter(typeof(CustomPalette.Reader))] CustomPalette? Custom = null, PlayerPreferences? Player = null, bool TourSeen = false, CourseFileLayout Materials = CourseFileLayout.List, bool InstallsUpdates = false, string? TriedUpdate = null, double Sidebar = SidebarWidth.Least, DateTimeOffset? UpdateWaitingSince = null, bool AgentsNoticeSeen = false)
{
    /// <summary>A value that this version does not know falls back alone, and the others stay.</summary>
    public static ShellPreferences Load(string path)
    {
        if (PreferenceFile.Load<ShellPreferences>(path) is not { } saved) return new();
        var custom = CustomPalette.Known(saved.Custom);
        var palette = saved.Palette == Palette.Custom && custom is null ? default : Known(saved.Palette);
        return new(Known(saved.Theme), Known(saved.Home), palette, saved.IsSetUp, saved.ChecksForUpdates, saved.Language is "it" or "en" ? saved.Language : null, custom, saved.Player is { } player ? PlayerPreferences.Known(player) : null, saved.TourSeen, Known(saved.Materials), InstallsUpdates: saved.InstallsUpdates, TriedUpdate: saved.TriedUpdate, Sidebar: SidebarWidth.Known(saved.Sidebar), UpdateWaitingSince: saved.UpdateWaitingSince, AgentsNoticeSeen: saved.AgentsNoticeSeen);
    }

    private static T Known<T>(T value) where T : struct, Enum => Enum.IsDefined(value) ? value : default;

    public void Save(string path) => PreferenceFile.Save(path, this);
}
