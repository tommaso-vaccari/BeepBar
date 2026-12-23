using BeepBar.App;
using Xunit;

namespace BeepBar.Tests;

public sealed class PreferenceTests : IDisposable
{
    private readonly string _folder = Path.Combine(Path.GetTempPath(), "beepbar-" + Guid.NewGuid().ToString("N"));
    private string File => Path.Combine(_folder, "new", "look.json");

    public void Dispose()
    {
        if (Directory.Exists(_folder)) Directory.Delete(_folder, true);
    }

    [Fact]
    public void ChoiceIsThereAtTheNextStart()
    {
        new ShellPreferences(ShellTheme.Dark).Save(File);
        Assert.Equal(ShellTheme.Dark, ShellPreferences.Load(File).Theme);
        new ShellPreferences(ShellTheme.Light, HomeLayout.Rows, Palette.Carta, IsSetUp: true, ChecksForUpdates: false, Language: "en").Save(File);
        Assert.Equal(new ShellPreferences(ShellTheme.Light, HomeLayout.Rows, Palette.Carta, IsSetUp: true, ChecksForUpdates: false, Language: "en"), ShellPreferences.Load(File));
    }

    [Theory]
    [InlineData("""{"Theme":2}""", ShellTheme.Dark, HomeLayout.Column)] // written before the layouts
    [InlineData("""{"Theme":2,"Language":"de"}""", ShellTheme.Dark, HomeLayout.Column)]
    [InlineData("""{"Theme":2,"Home":9}""", ShellTheme.Dark, HomeLayout.Column)]
    [InlineData("""{"Theme":9,"Home":3}""", ShellTheme.System, HomeLayout.Grid)]
    [InlineData("""{"Theme":2,"Home":3,"Palette":6}""", ShellTheme.Dark, HomeLayout.Grid)]
    public void AnUnknownChoiceFallsBackAlone(string text, object theme, object home)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(File)!);
        System.IO.File.WriteAllText(File, text);
        Assert.Equal(new ShellPreferences((ShellTheme)theme, (HomeLayout)home), ShellPreferences.Load(File));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("null")]
    [InlineData("{ broken")]
    [InlineData("""{"Theme":9}""")]
    [InlineData("""{"Theme":"Dark"}""")]
    public void AnUnreadableFileMeansTheDefault(string? text)
    {
        if (text is not null)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(File)!);
            System.IO.File.WriteAllText(File, text);
        }
        Assert.Equal(ShellTheme.System, ShellPreferences.Load(File).Theme);
        Assert.Equal(new PanelPreferences(), PanelPreferences.Load(File));
    }
}
