using System.Text.RegularExpressions;
using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>Course files come from the network: Windows opens nothing that the Mac only shows (#823).</summary>
public class FileTypeTests
{
    [Fact]
    public void Every_type_that_opens_is_one_the_Mac_opens()
    {
        // The arguments of the Mac's own test, which runs them through its policy.
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "MacPolicy", "ActivityFilePolicyTests.swift"));
        var arguments = Regex.Match(source, @"@Test\(arguments: \[([^\]]*)\]\)\s*func documentsOpenDirectly");
        Assert.True(arguments.Success, "documentsOpenDirectly is not where it was");
        var mac = Regex.Matches(arguments.Groups[1].Value, "\"([^\"]+)\"").Select(match => Path.GetExtension(match.Groups[1].Value)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        Assert.Equal([], CourseFiles.Opened.Where(extension => !mac.Contains(extension)));
    }

    [Theory]
    [InlineData("tesi.tex")]
    [InlineData("fonti.BIB")]
    [InlineData("lab.ipynb")]
    [InlineData("dati.7z")]
    [InlineData("dati.rar")]
    [InlineData("dati.tar.gz")]
    [InlineData("lezione.mkv")]
    public void What_the_Mac_only_shows_is_only_shown(string name) => Assert.False(CourseFiles.Opens(name));
}
