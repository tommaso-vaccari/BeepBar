namespace BeepBar.App;

internal enum PanelProgress { Histogram, Pie, Hidden }

/// <summary>How the panel draws the courses.</summary>
internal sealed record PanelPreferences(bool Grid = false, PanelProgress Progress = PanelProgress.Histogram)
{
    public static PanelPreferences Load(string path) => PreferenceFile.Load<PanelPreferences>(path) is { } saved && Enum.IsDefined(saved.Progress) ? saved : new();
    public void Save(string path) => PreferenceFile.Save(path, this);
}
