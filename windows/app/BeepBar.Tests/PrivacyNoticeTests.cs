using BeepBar.App;

namespace BeepBar.Tests;

public class PrivacyNoticeTests
{
    private const string References = "Provider documentation / documentazione del fornitore:";

    [Theory]
    [InlineData("it-IT", "**Publisher e contatto:**", "**Publisher and contact:**")]
    [InlineData("en-US", "**Publisher and contact:**", "**Publisher e contatto:**")]
    public void TheBundledNoticeIsInOneLanguageWithTheReferences(string language, string own, string other)
    {
        string? notice = PrivacyNotice.Read(language);
        Assert.NotNull(notice);
        Assert.Contains(own, notice);
        Assert.DoesNotContain(other, notice);
        Assert.Contains(References, notice);
        Assert.Contains("https://docs.github.com/", notice);
        Assert.DoesNotContain("## ", notice);
        Assert.DoesNotContain("\r", notice, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("it", "\nUno\n\n\nProvider documentation / documentazione del fornitore: link\n")]
    [InlineData("en", "\nOne\n\n\nProvider documentation / documentazione del fornitore: link\n")]
    public void LineEndingsMakeNoDifference(string language, string expected)
    {
        const string document = "# Title\n\n## Italiano\n\nUno\n\n## English\n\nOne\n\n" + References + " link\n";
        Assert.Equal(expected, PrivacyNotice.Localized(document, language));
        Assert.Equal(expected, PrivacyNotice.Localized(document.Replace("\n", "\r\n"), language));
    }

    [Theory]
    [InlineData("")]
    [InlineData("## English\nOne\n" + References)]
    [InlineData("## Italiano\nUno\n" + References)]
    [InlineData("## Italiano\nUno\n## English\nOne\n")]
    public void AMalformedDocumentIsNoNotice(string document)
    {
        Assert.Null(PrivacyNotice.Localized(document, "it"));
        Assert.Null(PrivacyNotice.Localized(document, "en"));
    }
}
