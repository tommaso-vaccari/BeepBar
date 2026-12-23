using System.Globalization;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

/// <summary>The texts of the app, in the language of the engine's setting: it changes while the app runs, which a ResourceLoader cannot follow.</summary>
internal sealed class AppText
{
    private readonly ResourceMap _texts;
    private readonly ResourceContext _context;

    public AppText(string language)
    {
        var manager = new ResourceManager();
        (_texts, _context) = (manager.MainResourceMap.GetSubtree("Resources"), manager.CreateResourceContext());
        Use(Language = language);
        // The words inside the controls of Windows («Back», «Copy»). They are read once: another language comes with the next start.
        if (language != OfWindows) Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride = _context.QualifierValues["Language"];
    }

    /// <summary>What BeepBar speaks until the user chooses.</summary>
    public static string OfWindows => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en";

    /// <summary>«it» or «en», as in the engine.</summary>
    public string Language { get; private set; }

    public void Use(string language)
    {
        Language = language;
        _context.QualifierValues["Language"] = language == "it" ? "it-IT" : "en-US";
    }

    public string GetString(string key) => _texts.TryGetValue(key, _context)?.ValueAsString ?? "";
}
