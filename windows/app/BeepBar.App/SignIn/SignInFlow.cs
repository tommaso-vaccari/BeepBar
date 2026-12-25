namespace BeepBar.App;

/// <summary>A Moodle site as BeepbarCore's MoodleSite has it: the sign-in page is the only part of it that the app opens itself.</summary>
internal sealed record MoodleSite(string Id, string Name, string Home)
{
    public static readonly MoodleSite[] All =
    [
        new("polimi", "Politecnico di Milano", "https://webeep.polimi.it"),
        new("unipd-stem", "Macroarea STEM", "https://stem.elearning.unipd.it"),
        new("unipd-medicine", "Medicina e Chirurgia", "https://medicina.elearning.unipd.it"),
        new("unipd-psychology", "Psicologia", "https://psico.elearning.unipd.it"),
        new("unipd-law", "Giurisprudenza", "https://giuri.elearning.unipd.it"),
        new("unipd-economics", "Economia e Scienze Politiche", "https://sesp.elearning.unipd.it"),
        new("unipd-humanities", "Scienze Umane", "https://ssu.elearning.unipd.it"),
        new("unipd-agriculture", "Agraria e Medicina Veterinaria", "https://samv.elearning.unipd.it"),
    ];

    public static MoodleSite With(string? id) => All.FirstOrDefault(site => site.Id == id) ?? All[0];

    public string Platform => Id == "polimi" ? "WeBeep" : "Moodle";
    public string LoginUri => Home + "/auth/shibboleth/index.php";
    public string LaunchUri(string passport) => $"{Home}/admin/tool/mobile/launch.php?service=moodle_mobile_app&passport={passport}";

    /// <summary>The page that Moodle shows once the user is in.</summary>
    public bool IsLanding(Uri address) => address.Scheme == Uri.UriSchemeHttps && address.Host == new Uri(Home).Host
        && (address.AbsolutePath is "/my" or "/my/" || Id != "polimi" && address.AbsolutePath == "/");
}

/// <summary>What the window does with an address: follow it, refuse it, ask Moodle for the token instead, or hand the token over.</summary>
internal enum SignInStep { Allow, Cancel, Launch, Done }

/// <summary>The sign-in without its window. An address can carry the token: nothing here keeps or logs one.</summary>
internal sealed class SignInFlow(MoodleSite site)
{
    private const int Retries = 2;
    private enum Phase { SigningIn, Launching, Finished }
    private Phase _phase;
    private int _retries = Retries;

    public SignInStep Next(string address)
    {
        if (_phase == Phase.Finished) return SignInStep.Cancel;
        // Before it is parsed: "moodlemobile://token=..." is no address for Uri, which allows no "=" in a host.
        if (address.StartsWith("moodlemobile:", StringComparison.OrdinalIgnoreCase))
        {
            // Only the answer to the request below: a page cannot sign someone else in.
            if (_phase != Phase.Launching) return SignInStep.Cancel;
            _phase = Phase.Finished;
            return SignInStep.Done;
        }
        if (!Uri.TryCreate(address, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps) return SignInStep.Cancel;
        if (_phase != Phase.SigningIn || !site.IsLanding(uri)) return SignInStep.Allow;
        _phase = Phase.Launching;
        return SignInStep.Launch;
    }

    public void Loaded() => _retries = Retries;

    /// <summary>The network failed. True when the sign-in page is worth loading again.</summary>
    public bool Retry()
    {
        if (_phase == Phase.Finished || _retries == 0) return false;
        _retries--;
        _phase = Phase.SigningIn;
        return true;
    }

    /// <summary>The user asked for the first page again.</summary>
    public void Restart()
    {
        if (_phase != Phase.Finished) (_phase, _retries) = (Phase.SigningIn, Retries);
    }
}
