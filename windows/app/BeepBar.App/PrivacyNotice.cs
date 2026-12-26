namespace BeepBar.App;

/// <summary>The privacy notice (#480, #486): the document of the Mac app, offline, read only when it is opened.</summary>
internal static class PrivacyNotice
{
    private const string References = "Provider documentation / documentazione del fornitore:";

    /// <summary>Null when the document is missing or malformed.</summary>
    /// <param name="language">«it» or «en», or a tag that starts with it.</param>
    public static string? Read(string language)
    {
        using var stream = typeof(PrivacyNotice).Assembly.GetManifestResourceStream("BeepBar.PrivacyNotice.md");
        if (stream is null) return null;
        using var reader = new StreamReader(stream);
        return Localized(reader.ReadToEnd(), language);
    }

    /// <summary>The section of one language and the references both share, split as on the Mac (PrivacyNotice.text).</summary>
    public static string? Localized(string document, string language)
    {
        var italian = document.ReplaceLineEndings("\n").Split("## Italiano\n"); // a checkout on Windows may have CRLF
        if (italian.Length < 2) return null;
        var sections = italian[1].Split("## English\n");
        if (sections.Length != 2) return null;
        var english = sections[1].Split(References);
        if (english.Length != 2) return null;
        return (language.StartsWith("it", StringComparison.Ordinal) ? sections[0] : english[0]) + "\n" + References + english[1];
    }
}
