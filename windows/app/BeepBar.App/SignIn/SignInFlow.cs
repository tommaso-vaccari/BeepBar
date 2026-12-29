using System.Diagnostics;

namespace BeepBar.App;

/// <summary>What the window does with an address: follow it, refuse it, ask Moodle for the token instead, or hand the token over.</summary>
internal enum SignInStep { Allow, Cancel, Launch, Done }

/// <summary>The sign-in without its window. An address can carry the token: nothing here keeps or logs one.</summary>
internal sealed class SignInFlow(MoodleSite site, TimeProvider? time = null)
{
    private const int Retries = 2;
    /// <summary>How long the browser has to hand its cookies over, which takes it a moment, before the sign-in goes on without.</summary>
    internal static readonly TimeSpan CookieLimit = TimeSpan.FromSeconds(5);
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

    /// <summary>The token is here: whatever happens to the browser now, the sign-in did not fail.</summary>
    public bool IsFinished => _phase == Phase.Finished;

    /// <summary>
    /// The Polimi cookies of the browser as the engine reads them, which spare the user a second sign-in for the recordings (#849). Null with another
    /// university, and whenever they cannot be had: they never cost the sign-in.
    /// </summary>
    /// <param name="closed">The window went first, and a browser that is gone may never answer.</param>
    public async Task<string?> CookiesAsync(Func<Task<IEnumerable<PageCookie>>> read, Task closed)
    {
        if (!site.IsPolimi) return null;
        try
        {
            var reading = read();
            if (await Task.WhenAny(reading, closed).WaitAsync(CookieLimit, time ?? TimeProvider.System) != reading) return null;
            // Which of them count is the engine's to say; those of other sites do not even leave the browser.
            return PageCookie.Write((await reading).Where(cookie => ("." + cookie.Domain.TrimStart('.')).EndsWith(".polimi.it", StringComparison.OrdinalIgnoreCase)));
        }
        catch (Exception error) // whatever it is
        {
            Debug.WriteLine(error.GetType()); // its text could hold an address
            return null;
        }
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
