using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using BeepBar.Core.Interop;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.Web.WebView2.Core;
using Windows.Foundation;

namespace BeepBar.App;

/// <summary>A cookie as the engine reads and writes it. <see cref="Expires"/> is in seconds since 1970, null for a session cookie.</summary>
internal sealed record PageCookie(string Name, string Value, string Domain, string Path, bool Secure, bool HttpOnly,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] double? Expires = null);

/// <summary>One WebView2 in a plain window, which stays hidden until the user has to sign in. UI thread only.</summary>
internal sealed class RecordingsBrowser(Engine engine, string folder, string title)
{
    private static readonly JsonSerializerOptions s_json = new(JsonSerializerDefaults.Web);

    /// <summary>What arrived before the browser was there.</summary>
    private readonly Queue<(PageCommand Command, ulong Number, string? Text)> _waiting = [];
    private readonly DispatcherQueue _queue = DispatcherQueue.GetForCurrentThread();
    private AppWindow? _window;
    private CoreWebView2Controller? _controller;
    /// <summary>The last command carried out.</summary>
    private ulong _done;
    /// <summary>The main-frame load that was last allowed, and the command before it. Any other one is over.</summary>
    private (ulong Id, ulong Command) _navigation;
    private bool _isLoading, _ended;

    public Action<CoreWebView2>? Prepare { get; init; }

    /// <summary>For the check.</summary>
    public AppWindow? Window => _window;

    /// <summary>It never started, or its processes ended.</summary>
    public bool IsGone { get; private set; }

    public async Task StartAsync()
    {
        try
        {
            var (environment, options) = await PrivateBrowser.CreateAsync(folder);
            if (_ended) return;
            _window = AppWindow.Create(OverlappedPresenter.Create(), default, _queue);
            _window.Title = title;
            _window.SetIcon("Assets/AppIcon/BeepBar.ico");
            MainWindow.Place(_window, 920, 680);
            _window.Closing += (_, e) =>
            {
                // The engine closes it: until then the page may still be needed.
                e.Cancel = true;
                _window.Hide();
                Report(PageEvent.WindowClosed);
            };
            _window.Changed += (_, e) => { if (e.DidSizeChange) Fill(); else if (e.DidPositionChange) _controller?.NotifyParentWindowPositionChanged(); };
            nint window = Win32Interop.GetWindowFromWindowId(_window.Id);
            PrivateBrowser.Hold(environment);
            var controller = await environment.CreateCoreWebView2ControllerAsync(CoreWebView2ControllerWindowReference.CreateFromWindowHandle((ulong)window), options);
            if (_ended) { controller.Close(); _window.Destroy(); return; }
            _controller = controller;
            WindowFocus.Attach(window, () => _controller?.MoveFocus(CoreWebView2MoveFocusReason.Programmatic));
            Fill();
            // In a hidden window it is still a page in front for the browser: one in the background has its timers slowed down,
            // and the pages of a sign-in that go on by themselves would crawl.
            controller.IsVisible = true;
            Listen(controller.CoreWebView2);
            Prepare?.Invoke(controller.CoreWebView2);
        }
        catch (Exception error) // no WebView2, or one that does not start: the engine hears it at every load, and BeepBar goes on
        {
            Debug.WriteLine(error);
            Lost();
        }
        while (!_ended && _waiting.TryDequeue(out var next)) CarryOut(next.Command, next.Number, next.Text);
    }

    public void End()
    {
        if (_ended) return;
        _ended = true;
        if (_controller is null) return; // still starting: StartAsync sees it
        Close();
    }

    private void Close()
    {
        try { _controller?.Close(); }
        catch (Exception error) when (error is COMException or InvalidOperationException) { Debug.WriteLine(error); }
        _controller = null;
        _window?.Destroy();
        _window = null;
    }

    public async void CarryOut(PageCommand command, ulong number, string? text)
    {
        if (_ended) return;
        if (_controller is null && !IsGone) { _waiting.Enqueue((command, number, text)); return; }
        _done = number;
        string? answer = null;
        try
        {
            if (_controller?.CoreWebView2 is { } core)
                switch (command)
                {
                    case PageCommand.Load:
                        _isLoading = true;
                        core.Navigate(text!);
                        return;
                    case PageCommand.Stop:
                        _isLoading = false;
                        core.Stop();
                        return;
                    case PageCommand.Show:
                        if (_window!.Presenter is OverlappedPresenter presenter) presenter.Restore();
                        _window.Show();
                        _window.MoveInZOrderAtTop();
                        _controller.MoveFocus(CoreWebView2MoveFocusReason.Programmatic);
                        return;
                    case PageCommand.Hide:
                        _window!.Hide();
                        return;
                    case PageCommand.Run:
                        answer = Text(await core.ExecuteScriptAsync(text!));
                        break;
                    case PageCommand.Cookies:
                        answer = JsonSerializer.Serialize((await core.CookieManager.GetCookiesAsync("")).Select(cookie => new PageCookie(cookie.Name, cookie.Value, cookie.Domain,
                            cookie.Path, cookie.IsSecure, cookie.IsHttpOnly, cookie.IsSession ? null : cookie.Expires)), s_json);
                        break;
                    case PageCommand.SetCookies:
                        foreach (var cookie in JsonSerializer.Deserialize<PageCookie[]>(text!, s_json)!) Set(core.CookieManager, cookie);
                        await core.CookieManager.GetCookiesAsync(""); // answered after them
                        break;
                    case PageCommand.DeleteCookie:
                        var gone = JsonSerializer.Deserialize<PageCookie>(text!, s_json)!;
                        core.CookieManager.DeleteCookiesWithDomainAndPath(gone.Name, gone.Domain, gone.Path);
                        await core.CookieManager.GetCookiesAsync("");
                        break;
                }
            else if (command == PageCommand.Load) Report(PageEvent.ProcessEnded);
        }
        catch (Exception error) // the browser went in the middle, or refused what it was given: no answer is an answer
        {
            Debug.WriteLine(error.GetType()); // its text could hold an address
        }
        if (!_ended && command is PageCommand.Run or PageCommand.Cookies or PageCommand.SetCookies or PageCommand.DeleteCookie)
            engine.AnswerPage(number, answer, Address, _isLoading);
    }

    /// <summary>What a script gives comes as JSON, and only a string counts.</summary>
    private static string? Text(string json)
    {
        using var document = JsonDocument.Parse(json);
        return document.RootElement.ValueKind == JsonValueKind.String ? document.RootElement.GetString() : null;
    }

    private static void Set(CoreWebView2CookieManager manager, PageCookie saved)
    {
        var cookie = manager.CreateCookie(saved.Name, saved.Value, saved.Domain, saved.Path);
        (cookie.IsSecure, cookie.IsHttpOnly) = (saved.Secure, saved.HttpOnly);
        if (saved.Expires is { } expires) cookie.Expires = expires;
        // The saved session does not say which cookies may follow a form from one site to the other, which is how Polimi
        // hands the user to Webex. WebKit then restricts nothing; Chromium would take «Lax», and the hand-over would fail.
        cookie.SameSite = saved.Secure ? CoreWebView2CookieSameSiteKind.None : CoreWebView2CookieSameSiteKind.Lax;
        manager.AddOrUpdateCookie(cookie);
    }

    private void Listen(CoreWebView2 core)
    {
        PrivateBrowser.Restrict(core);
        // Nobody may be there to answer a question of the page, and leaving it must not ask one.
        core.Settings.AreDefaultScriptDialogsEnabled = false;
        core.ScriptDialogOpening += (_, e) => { if (e.Kind == CoreWebView2ScriptDialogKind.Beforeunload) e.Accept(); };
        core.BasicAuthenticationRequested += (_, e) => e.Cancel = _window?.IsVisible != true;
        core.NavigationStarting += (_, e) =>
        {
            if (!Ask(PageQuestion.Navigation, e.Uri, 1)) { (e.Cancel, _isLoading) = (true, false); return; }
            (_navigation, _isLoading) = ((e.NavigationId, _done), true);
            Report(e.IsRedirected ? PageEvent.LoadRedirected : PageEvent.LoadStarted, e.Uri);
        };
        core.FrameNavigationStarting += (_, e) => e.Cancel = !Ask(PageQuestion.Navigation, e.Uri, 0);
        core.NavigationCompleted += (_, e) =>
        {
            if (e.NavigationId != _navigation.Id) return;
            _isLoading = false;
            // The status comes with the page and not before it, as on the Mac: a page in front of nobody.
            if (e.HttpStatusCode >= 500 && !Ask(PageQuestion.ServerError, null, e.HttpStatusCode)) return;
            if (e.IsSuccess || e.HttpStatusCode != 0) Report(PageEvent.LoadFinished);
            // Stopped, replaced or refused: not a failure of the network.
            else if (e.WebErrorStatus is not (CoreWebView2WebErrorStatus.OperationCanceled or CoreWebView2WebErrorStatus.ConnectionAborted)) Report(PageEvent.LoadFailed);
        };
        core.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            // A frame that exists gets the page by itself: here there is never one.
            if (Ask(PageQuestion.NewWindow, e.Uri, 0)) core.Navigate(e.Uri);
        };
        // WebView2 does not say that a cookie changed. The ones that matter come with an answer.
        core.WebResourceResponseReceived += (_, e) => { if (e.Response.Headers.Contains("Set-Cookie")) Report(PageEvent.CookiesChanged); };
        core.ProcessFailed += (_, e) =>
        {
            bool all = e.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited;
            if (!all && e.ProcessFailedKind != CoreWebView2ProcessFailedKind.RenderProcessExited) return;
            // Not inside the event: the browser must not be closed there.
            _queue.TryEnqueue(() =>
            {
                if (_ended) return;
                if (all) Lost();
                Report(PageEvent.ProcessEnded);
            });
        };
    }

    private void Lost()
    {
        (IsGone, _isLoading) = (true, false);
        Close();
    }

    private string? Address
    {
        get
        {
            try { return _controller?.CoreWebView2?.Source; }
            catch (Exception error) when (error is COMException or InvalidOperationException) { return null; }
        }
    }

    /// <summary>What belongs to a load carries the command it started with: a newer one makes it old.</summary>
    private void Report(PageEvent what, string? address = null)
    {
        if (_ended) return;
        bool isLoad = what is PageEvent.LoadStarted or PageEvent.LoadRedirected or PageEvent.LoadFinished or PageEvent.LoadFailed;
        engine.ReportPage(what, isLoad ? _navigation.Command : _done, isLoad ? _navigation.Id : 0, address ?? Address, _isLoading);
    }

    private bool Ask(PageQuestion question, string? address, int value) => !_ended && engine.AskPage(question, _done, address, value);

    private void Fill()
    {
        if (_window is not null && _controller is not null) _controller.Bounds = new Rect(0, 0, _window.ClientSize.Width, _window.ClientSize.Height);
    }
}
