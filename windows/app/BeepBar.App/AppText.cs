using System.Collections.Concurrent;
using System.Globalization;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

/// <summary>The texts of the app, in the language of the engine's setting: it changes while the app runs, which a ResourceLoader cannot follow. From any thread.</summary>
internal sealed class AppText
{
    /// <summary>One language: its context never changes, and a text is looked up once.</summary>
    private sealed record Spoken(string Language, ResourceContext Context)
    {
        public ConcurrentDictionary<string, string> Texts { get; } = [];
    }

    private readonly ResourceManager _manager = new();
    private readonly ResourceMap _texts;
    private volatile Spoken _now;

    public AppText(string language)
    {
        _texts = _manager.MainResourceMap.GetSubtree("Resources");
        _now = Speak(language);
        // The words inside the controls of Windows («Back», «Copy»). They are read once: another language comes with the next start.
        if (language != OfWindows) Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride = _now.Context.QualifierValues["Language"];
    }

    /// <summary>What BeepBar speaks until the user chooses.</summary>
    public static string OfWindows => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en";

    /// <summary>«it» or «en», as in the engine.</summary>
    public string Language => _now.Language;

    public void Use(string language) => _now = Speak(language);

    private Spoken Speak(string language)
    {
        var context = _manager.CreateResourceContext();
        context.QualifierValues["Language"] = language == "it" ? "it-IT" : "en-US";
        return new(language, context);
    }

    public string GetString(string key)
    {
        var now = _now;
        return now.Texts.GetOrAdd(key, static (key, from) => from._texts.TryGetValue(key, from.Context)?.ValueAsString ?? "", (_texts, now.Context));
    }
}
