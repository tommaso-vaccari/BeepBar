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
        new ShellPreferences(ShellTheme.Light, HomeLayout.Mosaic, Palette.Carta, IsSetUp: true, ChecksForUpdates: false, Language: "en", InstallsUpdates: true, TriedUpdate: "4.1.1", Sidebar: 400, UpdateWaitingSince: DateTimeOffset.UnixEpoch).Save(File);
        Assert.Equal(new ShellPreferences(ShellTheme.Light, HomeLayout.Mosaic, Palette.Carta, IsSetUp: true, ChecksForUpdates: false, Language: "en", InstallsUpdates: true, TriedUpdate: "4.1.1", Sidebar: 400, UpdateWaitingSince: DateTimeOffset.UnixEpoch), ShellPreferences.Load(File));
    }

    [Theory]
    [InlineData("""{"Theme":2}""", ShellTheme.Dark, HomeLayout.Column)] // written before the layouts
    [InlineData("""{"Theme":2,"Language":"de"}""", ShellTheme.Dark, HomeLayout.Column)]
    [InlineData("""{"Theme":2,"Home":9}""", ShellTheme.Dark, HomeLayout.Column)]
    [InlineData("""{"Theme":9,"Home":3}""", ShellTheme.System, HomeLayout.Column)] // the grid of before
    [InlineData("""{"Theme":2,"Home":1}""", ShellTheme.Dark, HomeLayout.Column)]
    [InlineData("""{"Theme":2,"Home":6,"Palette":6}""", ShellTheme.Dark, HomeLayout.Semester)]
    public void AnUnknownChoiceFallsBackAlone(string text, object theme, object home)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(File)!);
        System.IO.File.WriteAllText(File, text);
        Assert.Equal(new ShellPreferences((ShellTheme)theme, (HomeLayout)home), ShellPreferences.Load(File));
    }

    [Theory]
    [InlineData("\"abc\"")]
    [InlineData("{\"Tone\":\"x\"}")]
    [InlineData("{\"Name\":\"Mia\",\"From\":\"Nebbia\",\"Accent\":\"#0B6B63\"}")]
    [InlineData("[1]")]
    public void ADamagedPaletteIsLostAlone(string custom)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(File)!);
        System.IO.File.WriteAllText(File, $"{{\"Theme\":2,\"Palette\":6,\"Custom\":{custom},\"IsSetUp\":true,\"Language\":\"en\"}}");
        Assert.Equal(new ShellPreferences(ShellTheme.Dark, IsSetUp: true, Language: "en"), ShellPreferences.Load(File));
    }

    [Fact]
    public void ThePaletteOfTheUserIsThereAtTheNextStart()
    {
        var saved = new ShellPreferences(Palette: Palette.Custom, Custom: new("Mia", Palette.Nebbia, "#0B6B63", -.25, Palette.Aurora, .55, .65, .6));
        saved.Save(File);
        Assert.Equal(saved, ShellPreferences.Load(File));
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

    [Fact]
    public void TheTourIsRememberedOnceItWasSeen()
    {
        new ShellPreferences(ShellTheme.Dark, IsSetUp: true).Save(File);
        Assert.False(ShellPreferences.Load(File).TourSeen);
        new ShellPreferences(TourSeen: true).Save(File);
        Assert.True(ShellPreferences.Load(File).TourSeen);
        Assert.False(ShellPreferences.Load(File).AgentsNoticeSeen);
        new ShellPreferences(TourSeen: true, AgentsNoticeSeen: true).Save(File);
        Assert.True(ShellPreferences.Load(File).AgentsNoticeSeen);
    }

    [Fact]
    public void The_material_layout_roundtrips_and_an_unknown_value_only_resets_that_choice()
    {
        new ShellPreferences(ShellTheme.Dark, Materials: CourseFileLayout.Icons).Save(File);
        Assert.Equal(CourseFileLayout.Icons, ShellPreferences.Load(File).Materials);

        new ShellPreferences(ShellTheme.Dark, Materials: (CourseFileLayout)99).Save(File);
        var saved = ShellPreferences.Load(File);
        Assert.Equal((ShellTheme.Dark, CourseFileLayout.List), (saved.Theme, saved.Materials));
    }

    [Theory]
    [InlineData(400, 400)]
    [InlineData(20, 272)]
    [InlineData(5000, 272)]
    public void The_width_of_the_sidebar_roundtrips_and_a_wrong_one_is_the_usual(double saved, double expected)
    {
        Assert.Equal(272, new ShellPreferences().Sidebar);
        new ShellPreferences(ShellTheme.Dark, Sidebar: saved).Save(File);
        Assert.Equal((ShellTheme.Dark, expected), (ShellPreferences.Load(File).Theme, ShellPreferences.Load(File).Sidebar));
    }

    [Theory]
    [InlineData(400, 1300, 400)]
    [InlineData(100, 1300, 272)]
    [InlineData(900, 1300, 480)]
    [InlineData(480, 900, 340)] // the page keeps 560
    [InlineData(480, 700, 272)] // where the sidebar is over the page
    public void The_sidebar_leaves_the_page_its_room(double wanted, double window, double expected) =>
        Assert.Equal(expected, SidebarWidth.Fit(wanted, window));
}
