namespace BeepBar.App;

/// <summary>A click on a file of a course: what may be opened, and where it is.</summary>
/// <summary>The files that a preview goes through, and what it can do with them.</summary>
internal interface IFilePreviews
{
    /// <summary>Whether a file can be changed now; null on a page that changes none.</summary>
    bool? CanEdit { get; }
    IReadOnlyList<CourseFileRow> Previews();
    /// <summary>The full path of a file, null for one that is not in the folder of the course.</summary>
    string? Find(CourseFileRow file);
    void OpenFile(CourseFileRow file);
    void Reveal(CourseFileRow file);
    void Trash(CourseFileRow file) { }
    void StartRename(CourseFileRow file) { }
}

internal static class CourseFiles
{
    /// <summary>
    /// What a teacher can upload and a double click can only read. Anything else could run with the user's rights.
    /// Never more than the Mac opens (ActivityFilePolicy.swift): an extension added here goes in its test
    /// documentsOpenDirectly too, which BeepBar.Tests reads (#823). TeX is out, as it can run commands.
    /// </summary>
    private static readonly HashSet<string> Documents = new(StringComparer.OrdinalIgnoreCase)
    {
        ".pdf", ".txt", ".md", ".csv", ".tsv", ".rtf", ".epub", ".doc", ".docx", ".odt", ".xls", ".xlsx", ".ods", ".ppt", ".pptx", ".pps", ".ppsx", ".odp",
        ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".mp3", ".m4a", ".wav", ".mp4", ".m4v", ".mov", ".webm", ".avi", ".zip",
    };

    internal static IEnumerable<string> Opened => Documents;

    public static bool Opens(string path) => Documents.Contains(Path.GetExtension(path));

    private static readonly HashSet<string> Clutter = new(StringComparer.OrdinalIgnoreCase)
    {
        ".DS_Store", ".localized", "Icon\r", "Thumbs.db", "ehthumbs.db", "ehthumbs_vista.db", "desktop.ini", ".directory",
    };
    private static readonly HashSet<string> ClutterFolders = new(StringComparer.OrdinalIgnoreCase)
    {
        ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", "$RECYCLE.BIN", "__MACOSX",
    };

    /// <summary>What Windows or a Mac leaves in a folder by itself, which no list or count shows (CourseMaterialsFile.isSystemClutter).</summary>
    /// <param name="path">As the engine writes it, with '/'.</param>
    public static bool IsClutter(string path)
    {
        string[] parts = path.Split('/');
        return Clutter.Contains(parts[^1]) || parts[^1].StartsWith("._", StringComparison.Ordinal) || parts.SkipLast(1).Any(ClutterFolders.Contains);
    }

    /// <summary>The folder a file is in, "" for the course's own.</summary>
    /// <param name="path">As the engine writes it, with '/'.</param>
    public static string Folder(string path) => path.LastIndexOf('/') is > 0 and var at ? path[..at] : "";

    /// <summary>Whether <paramref name="path"/> is inside <paramref name="ancestor"/>, "" being the course's own folder.</summary>
    public static bool IsInside(string path, string ancestor) => ancestor.Length == 0 ? path.Length > 0 : path.StartsWith(ancestor + "/", StringComparison.Ordinal);

    /// <summary>The folder directly inside <paramref name="ancestor"/> on the way to <paramref name="path"/>.</summary>
    public static string Child(string path, string ancestor) => path.IndexOf('/', ancestor.Length == 0 ? 0 : ancestor.Length + 1) is > 0 and var at ? path[..at] : path;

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
