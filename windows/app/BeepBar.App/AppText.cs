using System.Collections.Concurrent;
using System.Globalization;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

/// <summary>The texts of the app, in the language of the engine's setting: it changes while the app runs, which a ResourceLoader cannot follow. From any thread.</summary>
internal sealed class AppText
{
    /// <summary>One language: its context never changes, and a text is looked up once.</summary>
    private sealed record Spoken(string Language, string Platform, ResourceContext Context)
    {
        public ConcurrentDictionary<string, string> Texts { get; } = [];
    }

    private readonly ResourceManager _manager = new();
    private readonly ResourceMap _texts;
    private volatile Spoken _now;

    public AppText(string language)
    {
        _texts = _manager.MainResourceMap.GetSubtree("Resources");
        _now = Speak(language, EngineText.WeBeep);
        // The words inside the controls of Windows («Back», «Copy»). They are read once: another language comes with the next start.
        if (language != OfWindows) Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride = _now.Context.QualifierValues["Language"];
    }

    /// <summary>What BeepBar speaks until the user chooses.</summary>
    public static string OfWindows => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en";

    /// <summary>«it» or «en», as in the engine.</summary>
    public string Language => _now.Language;

    /// <summary>What the student's Moodle is called in the texts.</summary>
    public string Platform => _now.Platform;

    public void Use(string language, string platform = EngineText.WeBeep) => _now = Speak(language, platform);

    private Spoken Speak(string language, string platform)
    {
        var context = _manager.CreateResourceContext();
        context.QualifierValues["Language"] = language == "it" ? "it-IT" : "en-US";
        return new(language, platform, context);
    }

    public string GetString(string key)
    {
        var now = _now;
        return now.Texts.GetOrAdd(key, static (key, from) =>
        {
            // A lookup writes the language into its context first, so two at once must not share it.
            lock (from.now) return EngineText.Named(key, from._texts.TryGetValue(key, from.now.Context)?.ValueAsString ?? "", from.now.Platform);
        }, (_texts, now));
    }
}
