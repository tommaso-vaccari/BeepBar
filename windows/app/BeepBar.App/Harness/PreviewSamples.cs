using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>Real files for the preview of a course: the fixtures only have their names.</summary>
internal sealed class PreviewSamples : IDisposable
{
    private readonly string _root = Directory.CreateTempSubdirectory("beepbar-look").FullName;

    public PreviewSamples(ParityContext context)
    {
        var settings = JsonNode.Parse(context.Documents[(Model.Settings, 0)])!;
        settings["rootPath"] = _root;
        context.Documents[(Model.Settings, 0)] = settings.ToJsonString();
        Write("Slide/Lecture 15 - Gradient descent.pdf", Pdf(3, 960, 540));
        Write("Slide/Lecture 16 - Adam.pdf", Pdf(300, 595, 842));
        Write("I tuoi file/Appunti L15.md", Encoding.UTF8.GetBytes("# Appunti L15\n\nIl passo η decide quanto è veloce la discesa.\n"));
    }

    public string Path(string file) => System.IO.Path.Combine(_root, "NAML", file.Replace('/', '\\'));

    public void Dispose() => Directory.Delete(_root, recursive: true);

    private void Write(string file, byte[] bytes)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path(file))!);
        File.WriteAllBytes(Path(file), bytes);
    }

    /// <summary>The smallest PDF with a title and a curve on every page.</summary>
    private static byte[] Pdf(int pages, int width, int height)
    {
        var file = new StringBuilder("%PDF-1.4\n");
        var places = new List<int>();
        Add("<< /Type /Catalog /Pages 2 0 R >>");
        Add($"<< /Type /Pages /Count {pages} /Kids [{string.Join(' ', Enumerable.Range(0, pages).Select(page => $"{4 + 2 * page} 0 R"))}] >>");
        Add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>");
        for (int page = 0; page < pages; page++)
        {
            string content = $"BT /F1 40 Tf 60 {height - 120} Td (Gradient descent {page + 1}) Tj ET 0.48 0.31 0.69 RG 4 w 80 {height / 2} m 140 120 l 300 170 l 440 180 l S";
            Add($"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {width} {height}] /Resources << /Font << /F1 3 0 R >> >> /Contents {5 + 2 * page} 0 R >>");
            Add($"<< /Length {content.Length} >>\nstream\n{content}\nendstream");
        }
        int table = file.Length;
        file.Append(CultureInfo.InvariantCulture, $"xref\n0 {places.Count + 1}\n0000000000 65535 f \n");
        foreach (int place in places) file.Append(CultureInfo.InvariantCulture, $"{place:0000000000} 00000 n \n");
        file.Append(CultureInfo.InvariantCulture, $"trailer\n<< /Size {places.Count + 1} /Root 1 0 R >>\nstartxref\n{table}\n%%EOF");
        return Encoding.ASCII.GetBytes(file.ToString());

        void Add(string body)
        {
            places.Add(file.Length);
            file.Append(CultureInfo.InvariantCulture, $"{places.Count} 0 obj\n{body}\nendobj\n");
        }
    }
}
