using System.Text;
using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>What the preview of a file shows, and that it never stands in the way of a sync (#482).</summary>
public sealed class FilePreviewTests : IDisposable
{
    private readonly string _folder = Directory.CreateTempSubdirectory("beepbar-preview").FullName;
    public void Dispose() => Directory.Delete(_folder, recursive: true);

    private string Write(string name, byte[] bytes)
    {
        string path = Path.Combine(_folder, name);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    private async Task<string?> Text(string name, byte[] bytes) => await FilePreview.TextAsync(Write(name, bytes), CancellationToken.None);
    private Task<string?> Text(string name, string text) => Text(name, Encoding.UTF8.GetBytes(text));

    [Theory]
    [InlineData("Slide.PDF", PreviewKind.Pdf)]
    [InlineData("foto.jpeg", PreviewKind.Image)]
    [InlineData("Lab 06.ipynb", PreviewKind.Text)]
    [InlineData("main.m", PreviewKind.Text)]
    [InlineData("pagina.html", PreviewKind.Text)]
    [InlineData("relazione.docx", PreviewKind.Other)]
    [InlineData("setup.exe", PreviewKind.Other)]
    [InlineData("senza estensione", PreviewKind.Other)]
    public void The_kind_is_in_the_name(string name, object kind) => Assert.Equal((PreviewKind)kind, FilePreview.KindOf(name));

    [Fact]
    public async Task Text_is_read_in_its_encoding()
    {
        Assert.Equal("perché", await Text("a.txt", "perché"));
        Assert.Equal("perché", await Text("b.txt", [.. Encoding.UTF8.Preamble, .. Encoding.UTF8.GetBytes("perché")]));
        Assert.Equal("perché", await Text("c.txt", [.. Encoding.Unicode.Preamble, .. Encoding.Unicode.GetBytes("perché")]));
        Assert.Equal("perché", await Text("d.txt", Encoding.Latin1.GetBytes("perché")));
        Assert.Equal("€ “ok”", await Text("w.txt", [0x80, 0x20, 0x93, 0x6F, 0x6B, 0x94])); // as Windows wrote it before UTF-8
        Assert.Equal("", await Text("e.txt", []));
    }

    [Fact]
    public async Task Data_with_the_name_of_a_text_is_not_shown() => Assert.Null(await Text("a.dat.txt", [1, 0, 2, 0, 0, 0]));

    [Fact]
    public async Task Of_a_long_text_only_the_start_is_read()
    {
        // The limit falls in the middle of an «è».
        string text = (await Text("long.csv", "x" + new string('è', FilePreview.MostText)))!;
        Assert.Equal("x" + new string('è', (FilePreview.MostText - 1) / 2) + "…", text);
    }

    [Theory]
    [InlineData(595, 842, 990, 990, 1401)]
    [InlineData(1000, 30000, 990, 546, 16384)] // a notebook printed on one page
    [InlineData(40000, 1, 990, 990, 1)]
    public void A_page_is_never_drawn_bigger_than_a_graphics_card_can_show(double width, double height, double wide, int w, int h) =>
        Assert.Equal(((uint)w, (uint)h), FilePreview.Fit(width, height, wide));

    [Fact]
    public void The_folder_of_a_file_that_is_held_can_be_renamed()
    {
        string folder = Directory.CreateDirectory(Path.Combine(_folder, "Corso")).FullName;
        File.WriteAllText(Path.Combine(folder, "a.pdf"), "%PDF");
        using var held = FilePreview.Hold(Path.Combine(folder, "a.pdf"));
        Directory.Move(folder, folder + " 2");
        Assert.Equal((4, 0), (held.Length, held.Position));
    }

    [Fact]
    public async Task A_notebook_is_its_cells()
    {
        Assert.Equal("# Lab 6\nDiscesa\n\nIn [1]:\nimport numpy as np\n\nIn [ ]:\nx = 1", await Text("a.ipynb", """
            {"cells": [
              {"cell_type": "markdown", "source": ["# Lab 6\n", "Discesa"]},
              {"cell_type": "code", "execution_count": 1, "source": "import numpy as np", "outputs": [{"text": "no"}]},
              {"cell_type": "code", "execution_count": null, "source": ["x = 1"]},
              {"cell_type": "code", "execution_count": 3, "source": []}
            ], "nbformat": 4}
            """));
        Assert.Equal("{\"cells\": 3}", await Text("b.ipynb", "{\"cells\": 3}"));
        Assert.Equal("{\"cells\": [", await Text("c.ipynb", "{\"cells\": ["));
    }

    [Fact]
    public void A_file_that_is_shown_can_be_replaced_renamed_and_deleted()
    {
        string path = Write("a.pdf", [1]), other = Path.Combine(_folder, "b.pdf");
        using var shown = FilePreview.Open(path);
        File.WriteAllBytes(path, [2]);
        File.Move(path, other);
        File.Delete(other);
        Assert.False(File.Exists(other));
    }
}
