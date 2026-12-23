namespace BeepBar.App;

/// <summary>A click on a file of a course: what may be opened, and where it is.</summary>
internal static class CourseFiles
{
    /// <summary>What a teacher can upload and a double click can only read. Anything else could run with the user's rights.</summary>
    private static readonly HashSet<string> Documents = new(StringComparer.OrdinalIgnoreCase)
    {
        ".pdf", ".txt", ".md", ".csv", ".tsv", ".rtf", ".tex", ".bib", ".epub", ".ipynb", ".doc", ".docx", ".odt", ".xls", ".xlsx", ".ods", ".ppt", ".pptx", ".pps", ".ppsx", ".odp",
        ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".mp3", ".m4a", ".wav", ".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi", ".zip", ".7z", ".rar", ".gz", ".tar",
    };

    public static bool Opens(string path) => Documents.Contains(Path.GetExtension(path));

    /// <summary>The full path, null when it is outside the folder of the course or there is no folder.</summary>
    /// <param name="root">The courses folder.</param>
    /// <param name="course">The folder of the course in it.</param>
    public static string? Find(string? root, string? course, string path)
    {
        if (root is not { Length: > 0 } || course is not { Length: > 0 }) return null;
        string folder = Path.GetFullPath(Path.Combine(root, course));
        if (!Path.EndsInDirectorySeparator(folder)) folder += Path.DirectorySeparatorChar;
        string full = Path.GetFullPath(Path.Combine(folder, path));
        return full.StartsWith(folder, StringComparison.OrdinalIgnoreCase) ? full : null;
    }
}
