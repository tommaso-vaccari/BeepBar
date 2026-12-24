using System.Text;
using System.Text.Json;

namespace BeepBar.App;

internal enum PreviewKind { Pdf, Image, Text, Other }

/// <summary>What can be shown of a file without another app. Nothing of it is ever run.</summary>
internal static class FilePreview
{
    /// <summary>Of a longer text only the start is read: nobody reads more in a preview.</summary>
    public const int MostText = 128 * 1024;
    /// <summary>A notebook has its pictures inside: it is read whole, up to here.</summary>
    private const int MostNotebook = 16 * 1024 * 1024;

    /// <summary>A PDF is read page by page. Up to here it is in memory: Windows does not rename a folder with an open file in it, and a sync may have to.</summary>
    private const int MostHeld = 32 * 1024 * 1024;
    /// <summary>The longest side that every graphics card draws.</summary>
    private const double MostPixels = 16384;

    private static readonly HashSet<string> Images = new(StringComparer.OrdinalIgnoreCase) { ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic" };
    private static readonly HashSet<string> Texts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".md", ".csv", ".tsv", ".tex", ".bib", ".log", ".ini", ".json", ".xml", ".yml", ".yaml", ".html", ".htm", ".css", ".sql", ".sh", ".ipynb",
        ".py", ".m", ".r", ".jl", ".c", ".h", ".cc", ".cpp", ".hpp", ".cs", ".java", ".js", ".ts", ".f90", ".vhd", ".v",
    };

    public static PreviewKind KindOf(string name)
    {
        string extension = Path.GetExtension(name);
        return extension.Equals(".pdf", StringComparison.OrdinalIgnoreCase) ? PreviewKind.Pdf : Images.Contains(extension) ? PreviewKind.Image : Texts.Contains(extension) ? PreviewKind.Text : PreviewKind.Other;
    }

    /// <summary>A sync, a rename or the Recycle Bin can take the file while it is shown.</summary>
    public static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 16 * 1024, FileOptions.Asynchronous);

    /// <summary>A file to read here and there. Not for the UI thread: a drive that is away takes seconds to answer.</summary>
    public static Stream Hold(string path)
    {
        var file = Open(path);
        if (file.Length > MostHeld) return file;
        using (file)
        {
            var held = new MemoryStream((int)file.Length);
            file.CopyTo(held);
            held.Position = 0;
            return held;
        }
    }

    /// <summary>How big a page or a picture is drawn, in pixels: as wide as asked, unless it is so tall that nothing could show it.</summary>
    public static (uint Width, uint Height) Fit(double width, double height, double wide)
    {
        double scale = Math.Min(wide / width, MostPixels / height);
        return ((uint)Math.Max(1, Math.Round(width * scale)), (uint)Math.Max(1, Math.Round(height * scale)));
    }

    /// <summary>The text of a file, null when it is something else under the name of one.</summary>
    public static async Task<string?> TextAsync(string path, CancellationToken cancel)
    {
        bool isNotebook = Path.GetExtension(path).Equals(".ipynb", StringComparison.OrdinalIgnoreCase);
        await using var file = Open(path);
        byte[] bytes = new byte[Math.Min(file.Length, isNotebook ? MostNotebook : MostText)];
        int read = await file.ReadAtLeastAsync(bytes, bytes.Length, throwOnEndOfStream: false, cancel);
        bool isAll = read == file.Length;
        if (isNotebook && isAll && Cells(bytes.AsMemory(0, read)) is { } cells) return cells.Length > MostText ? cells[..MostText] + "…" : cells;
        return Decode(bytes.AsSpan(0, Math.Min(read, MostText)), isCut: !isAll || read > MostText);
    }

    private static string? Decode(ReadOnlySpan<byte> bytes, bool isCut)
    {
        string end = isCut ? "…" : "";
        if (bytes.StartsWith(Encoding.UTF8.Preamble)) bytes = bytes[3..];
        else if (bytes.StartsWith(Encoding.Unicode.Preamble)) return Encoding.Unicode.GetString(bytes[2..]) + end;
        else if (bytes.StartsWith(Encoding.BigEndianUnicode.Preamble)) return Encoding.BigEndianUnicode.GetString(bytes[2..]) + end;
        if (bytes.Contains((byte)0)) return null;
        try
        {
            // A character that the limit has cut is left out: only at the real end it is an error.
            char[] text = new char[bytes.Length];
            return new string(text, 0, new UTF8Encoding(false, throwOnInvalidBytes: true).GetDecoder().GetChars(bytes, text, flush: !isCut)) + end;
        }
        catch (DecoderFallbackException) { return CodePagesEncodingProvider.Instance.GetEncoding(1252)!.GetString(bytes) + end; }
    }

    /// <summary>What was written in a notebook, without its results. Null when it is not one.</summary>
    private static string? Cells(ReadOnlyMemory<byte> json)
    {
        try
        {
            using var notebook = JsonDocument.Parse(json);
            var text = new StringBuilder();
            foreach (var cell in notebook.RootElement.GetProperty("cells").EnumerateArray())
            {
                var source = cell.GetProperty("source");
                string written = source.ValueKind == JsonValueKind.Array ? string.Concat(source.EnumerateArray().Select(line => line.GetString())) : source.GetString() ?? "";
                if (written.Length == 0) continue;
                if (text.Length > 0) text.Append("\n\n");
                if (cell.GetProperty("cell_type").GetString() == "code")
                    text.Append("In [").Append(cell.TryGetProperty("execution_count", out var count) && count.ValueKind == JsonValueKind.Number ? count.GetRawText() : " ").Append("]:\n");
                text.Append(written);
            }
            return text.ToString();
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException or KeyNotFoundException) { return null; }
    }
}
