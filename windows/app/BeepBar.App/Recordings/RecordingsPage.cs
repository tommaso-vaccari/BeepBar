using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>
/// The hidden browser that the engine drives to reach the lecture recordings (#489). This only carries out its commands, in
/// order, and says what happened: which page to load and what an answer means are the engine's. There is a browser only
/// between «open» and «close». UI thread only.
/// </summary>
/// <param name="folder">Where the browsers may keep their working files, each in a folder of its own.</param>
internal sealed class RecordingsPage(Engine engine, string folder, Func<string> title)
{
    private RecordingsBrowser? _browser;
    /// <summary>The engine asked for the user: a browser that takes the place of a lost one must be seen too.</summary>
    private bool _isShown;
    private bool _isLeaving;

    /// <summary>For the check, which answers for the site.</summary>
    public Action<Microsoft.Web.WebView2.Core.CoreWebView2>? Prepare { get; init; }

    public Microsoft.UI.Windowing.AppWindow? Window => _browser?.Window;

    /// <summary>From here on the engine has a browser. With a Core that knows no recordings nothing ever comes.</summary>
    public int Start() => engine.HostPage(CarryOut);

    /// <summary>BeepBar is quitting: the engine no longer needs an answer.</summary>
    public void Stop()
    {
        _browser?.End();
        _browser = null;
    }

    /// <summary>BeepBar is about to quit: from here on the user sees no window, also if the engine still asks for one.</summary>
    public void Leave()
    {
        _isLeaving = true;
        _browser?.Hide();
    }

    private void CarryOut(PageCommand command, ulong number, string? text)
    {
        if (_isLeaving && command == PageCommand.Show) return;
        switch (command)
        {
            case PageCommand.Open:
                Stop();
                (_browser, _isShown) = (Open(), false);
                break;
            case PageCommand.Close:
                Stop();
                return;
            // While the user signs in the engine loads again for as long as the browser is lost. One that never got to a
            // page would be lost for ever.
            case PageCommand.Load when _isShown && _browser is { IsGone: true, HasLoaded: false }:
                _browser.GiveUp(number);
                return;
            // The browser's processes are gone: the engine starts over with a load.
            case PageCommand.Load when _browser is { IsGone: true }:
                Stop();
                _browser = Open();
                _browser.CarryOut(command, number, text);
                if (_isShown) _browser.CarryOut(PageCommand.Show, number, null);
                return;
            case PageCommand.Show or PageCommand.Hide:
                _isShown = command == PageCommand.Show;
                break;
        }
        if (_browser is null) engine.AnswerPage(number, null, null, false);
        else _browser.CarryOut(command, number, text);
    }

    private RecordingsBrowser Open()
    {
        var browser = new RecordingsBrowser(engine, Path.Combine(folder, Guid.NewGuid().ToString("N")), title()) { Prepare = Prepare };
        _ = browser.StartAsync();
        return browser;
    }
}
