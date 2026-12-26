namespace BeepBar.App;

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

    /// <summary>The user is not in yet, as far as the pages say.</summary>
    public bool IsSigningIn => _phase == Phase.SigningIn;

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
