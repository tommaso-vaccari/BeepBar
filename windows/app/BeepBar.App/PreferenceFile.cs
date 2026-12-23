using System.Text.Json;

namespace BeepBar.App;

/// <summary>A small file with choices about the look of the app. The engine has no such settings: on the Mac too they belong to the app, not to its data.</summary>
internal static class PreferenceFile
{
    /// <summary>Null when nothing was saved, or when it cannot be read: a look is not worth an error.</summary>
    public static T? Load<T>(string path) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllBytes(path)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    public static void Save<T>(string path, T preferences)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path, JsonSerializer.SerializeToUtf8Bytes(preferences));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // the choice then lasts until BeepBar quits
    }
}
