using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A university of the Core's catalogue, with at least one Moodle.</summary>
internal sealed class MoodleUniversity
{
    public MoodleUniversity(SitesUniversity model)
    {
        (Id, Name) = (model.Id, model.Name);
        Sites = Array.ConvertAll(model.Sites, site => new MoodleSite(this, site));
    }

    public string Id { get; }
    public string Name { get; }
    public IReadOnlyList<MoodleSite> Sites { get; }
}

/// <summary>A Moodle as the Core describes it. The sign-in page is the only part of it that the app opens itself.</summary>
internal sealed class MoodleSite(MoodleUniversity university, SitesSite model)
{
    private readonly Uri _base = new(model.BaseUrl);

    public MoodleUniversity University => university;
    public string Id => model.Id;
    /// <summary>The area, where the university has more than one Moodle.</summary>
    public string Name => model.Area ?? university.Name;
    public string Platform => model.Platform;
    public string Home => model.BaseUrl;
    public string LoginUri => model.LoginUrl;
    /// <summary>The only one with recordings, and with a page of its own.</summary>
    public bool IsPolimi => model.Id == "polimi";
    /// <summary>A sign-in that starts again has to forget the web session: the site gives the token only right after one.</summary>
    public bool NeedsNewSession => model.NeedsNewSessionToStartAgain;

    public string LaunchUri(string passport) => $"{Home}/admin/tool/mobile/launch.php?service=moodle_mobile_app&passport={passport}";

    /// <summary>A page that Moodle shows once the user is in. The site may have a folder of its host, beside other Moodles.</summary>
    public bool IsLanding(Uri address)
    {
        if (address.Scheme != Uri.UriSchemeHttps || address.Host != _base.Host) return false;
        string path = address.AbsolutePath;
        return model.LandingPaths.Contains(path.EndsWith('/') ? path[..^1] : path);
    }
}

/// <summary>The universities of the engine, which are the same as long as it runs.</summary>
internal static class MoodleSites
{
    private static readonly ConditionalWeakTable<Engine, IReadOnlyList<MoodleUniversity>> s_known = new();

    /// <summary>In the order to show them, Polimi first. Empty when the engine cannot say.</summary>
    public static IReadOnlyList<MoodleUniversity> Of(Engine? engine)
    {
        if (engine is null) return [];
        if (s_known.TryGetValue(engine, out var known)) return known;
        SitesModel? model = null;
        try { engine.Read(0, out model); }
        catch (JsonException error) { Debug.WriteLine(error); }
        if (model is null) return [];
        s_known.AddOrUpdate(engine, known = From(model));
        return known;
    }

    public static IReadOnlyList<MoodleUniversity> From(SitesModel model) => Array.ConvertAll(model.Universities, university => new MoodleUniversity(university));

    /// <summary>The site of the settings, null when they could not be read: that is no choice of the first one.</summary>
    public static MoodleSite? Chosen(Engine? engine, SettingsModel? settings) => settings is null ? null : Of(engine).With(settings.MoodleSite);

    /// <summary>Whether the engine still has this site. It tells the pages that it changed a moment after it did.</summary>
    public static bool IsChosen(Engine? engine, MoodleSite site)
    {
        SettingsModel? settings = null;
        try { engine?.Read(0, out settings); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return Chosen(engine, settings)?.Id == site.Id;
    }

    /// <param name="id">Null before a choice, which is the first one. Null comes back for a site that this version does not know: the token of a university must never be asked of another.</param>
    public static MoodleSite? With(this IReadOnlyList<MoodleUniversity> universities, string? id)
    {
        var sites = universities.SelectMany(university => university.Sites);
        return id is null ? sites.FirstOrDefault() : sites.FirstOrDefault(site => site.Id == id);
    }
}
