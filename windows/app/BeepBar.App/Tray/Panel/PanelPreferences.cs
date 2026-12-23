using System.Text.Json;

namespace BeepBar.App;

internal enum PanelProgress { Histogram, Pie, Hidden }

/// <summary>How the panel draws the courses. The engine has no such settings: on the Mac too they belong to the app, not to its data.</summary>
internal sealed record PanelPreferences(bool Grid = false, PanelProgress Progress = PanelProgress.Histogram)
{
    /// <summary>The defaults when nothing was saved, or when it cannot be read: a look is not worth an error.</summary>
    public static PanelPreferences Load(string path)
    {
        try { return JsonSerializer.Deserialize<PanelPreferences>(File.ReadAllBytes(path)) is { } saved && Enum.IsDefined(saved.Progress) ? saved : new(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { return new(); }
    }

    public void Save(string path)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path, JsonSerializer.SerializeToUtf8Bytes(this));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // the choice then lasts until BeepBar quits
    }
}
