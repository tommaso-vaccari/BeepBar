using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace BeepBar.App;

/// <summary>
/// The university's own sign-in page in a window of its own (#471). The browser lives as long as the window, in private
/// mode: what the user types stays between them and the page. Its working files hold nothing of it, and are deleted.
/// </summary>
internal sealed partial class SignInWindow : Window
{
    public const string RuntimeDownload = "https://developer.microsoft.com/microsoft-edge/webview2/consumer/";

    private readonly SignInFlow _flow;
    private readonly MoodleSite _site;
    private readonly string _folder;
    private readonly Action<string, string?> _done;
    private readonly Action _failed;
    private readonly WebView2 _web = new();
    private readonly Grid _waiting;
    private readonly TextBlock _words;
    private readonly Button _reload;
    private readonly Func<string, string> _text;
    /// <summary>The last navigation that was allowed: the others end as cancelled, and that says nothing.</summary>
    private ulong _navigation;
    private readonly DispatcherQueueTimer _retry;
    private bool _closed, _focused;
    private readonly TaskCompletionSource _gone = new(TaskCreationOptions.RunContinuationsAsynchronously);
    /// <summary>The last time the sign-in page was asked for.</summary>

    /// <summary>For the check, which answers for the site.</summary>
    public Action<CoreWebView2>? Prepare { get; init; }

    /// <summary>False when Windows has no WebView2: the window would stay empty.</summary>
    public static bool IsRuntimeInstalled
    {
        get
        {
            try { return CoreWebView2Environment.GetAvailableBrowserVersionString() is { Length: > 0 }; }
            catch (Exception error) when (error is FileNotFoundException or System.Runtime.InteropServices.COMException) { return false; }
        }
    }

    /// <summary>The words around the page, again when the language changes.</summary>
    public void Speak()
    {
        Title = string.Format(_text("sign_in_to_08856b"), _site.Name);
        AutomationProperties.SetName(_web, Title);
        _reload.Content = _text("reload_69954b");
        _words.Text = string.Format(_text("waiting_for_to_respond_this_can_take_a_few_secon_bda217"), _site.Name);
    }

    /// <param name="folder">Where the browser may keep its working files. It is deleted when the browser ends.</param>
    /// <param name="done">Takes the address with the token and the cookies for the recordings, if any, at most once.</param>
    /// <param name="failed">The browser cannot run.</param>
    public SignInWindow(MoodleSite site, string folder, Func<string, string> text, ElementTheme theme, Action<string, string?> done, Action failed)
    {
        (_site, _flow, _folder, _text, _done, _failed) = (site, new(site), folder, text, done, failed);
        AppWindow.SetIcon("Assets/AppIcon/BeepBar.ico");

        var reload = _reload = new Button { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(12, 8, 12, 8) };
        AutomationProperties.SetAutomationId(reload, "signin.reload");
        reload.Click += (_, _) => { _flow.Restart(); StartAgain(); };
        AutomationProperties.SetAutomationId(_web, "signin.page");

        _words = new TextBlock { TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 340 };
        AutomationProperties.SetLiveSetting(_words, AutomationLiveSetting.Polite);
        _waiting = new Grid
        {
            Children = { new StackPanel { Spacing = 12, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Children = { new ProgressRing { IsActive = true }, _words } } },
        };
        Speak();
        Grid.SetRow(_web, 1);
        Grid.SetRow(_waiting, 1);
        var root = new Grid { RequestedTheme = theme, RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { reload, _web, _waiting } };
        Content = root;

        _retry = DispatcherQueue.CreateTimer();
        (_retry.Interval, _retry.IsRepeating) = (TimeSpan.FromSeconds(1), false);
        _retry.Tick += (_, _) => StartAgain();
        MainWindow.Place(AppWindow, 920, 720);
        root.Loaded += (_, _) => { Colour(); Start(); };
        root.ActualThemeChanged += (_, _) => Colour();
        Closed += (_, _) => EndBrowser();
    }

    private void Colour()
    {
        var root = (Grid)Content;
        root.Background = _waiting.Background = Look.Of(root).Brush("Mica");
        AppWindow.TitleBar.PreferredTheme = root.ActualTheme == ElementTheme.Dark ? TitleBarTheme.Dark : TitleBarTheme.Light;
    }

    /// <summary>BeepBar is quitting: the window goes at once, and Exit closes it. See <see cref="AppHost.Quit"/>.</summary>
    public void Leave()
    {
        AppWindow.Hide();
        EndBrowser();
    }

    private void EndBrowser()
    {
        if (_closed) return;
        _closed = true;
        _gone.TrySetResult();
        _retry.Stop();
        _web.Close();
    }

    private void Fail()
    {
        if (_closed) return;
        if (!_flow.IsFinished) _failed(); // else Finish goes on without the cookies
        Close();
    }

    private async void Start()
    {
        try
        {
            var (environment, options) = await PrivateBrowser.CreateAsync(_folder);
            if (_closed) return;
            PrivateBrowser.Hold(environment);
            await _web.EnsureCoreWebView2Async(environment, options);
        }
        catch (Exception error) // whatever it is, BeepBar goes on without this window
        {
            Debug.WriteLine(error);
            Fail();
            return;
        }
        if (_closed || _web.CoreWebView2 is not { } core) return;
        // The address with the token is a navigation of the page, not one for another program.
        PrivateBrowser.Restrict(core);
        core.NavigationStarting += (_, e) =>
        {
            e.Cancel = !Follow(e.Uri);
            if (e.Cancel) return;
            _navigation = e.NavigationId;
            Wait();
        };
        core.ProcessFailed += (_, e) => { if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited) DispatcherQueue.TryEnqueue(Fail); };
        core.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (Uri.TryCreate(e.Uri, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps) core.Navigate(e.Uri);
        };
        core.NavigationCompleted += (_, e) =>
        {
            if (e.NavigationId != _navigation) return;
            bool loaded = e.IsSuccess || e.HttpStatusCode != 0;
            if (loaded) _flow.Loaded();
            // The user stopped it, or it was a download: the page before it is still there, and starting over would lose it.
            else if (e.WebErrorStatus is not (CoreWebView2WebErrorStatus.OperationCanceled or CoreWebView2WebErrorStatus.ConnectionAborted) && _flow.Retry()) { _retry.Start(); return; }
            else if (e.WebErrorStatus == CoreWebView2WebErrorStatus.ConnectionAborted && !_focused) return; // nothing to go back to
            _waiting.Visibility = Visibility.Collapsed;
            if (_focused || !loaded) return;
            _focused = true;
            _web.Focus(FocusState.Programmatic);
        };
        Prepare?.Invoke(core);
        Load();
    }

    private void Load()
    {
        if (_closed || _web.CoreWebView2 is not { } core) return;
        _retry.Stop();
        Wait();
        core.Navigate(_site.LoginUri);
    }

    /// <summary>For Reload and for a network that failed alike.</summary>
    private async void StartAgain()
    {
        if (!_site.NeedsNewSession) { Load(); return; }
        if (_closed || _web.CoreWebView2 is not { } core) return;
        _retry.Stop();
        Wait();
        try { await core.Profile.ClearBrowsingDataAsync(); }
        catch (Exception error) // the browser is going, or the old session is still in it: this site must not start from that
        {
            Debug.WriteLine(error);
            Fail();
            return;
        }
        if (_flow.IsSigningIn) Load();
    }

    private void Wait()
    {
        if (_waiting.Visibility == Visibility.Visible && _navigation != 0) return;
        _waiting.Visibility = Visibility.Visible;
        FrameworkElementAutomationPeer.FromElement(_words)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    /// <summary>The cookies go with the browser: they are read before it does (#849).</summary>
    private async void Finish(string address)
    {
        if (_closed) return;
        string? cookies = await _flow.CookiesAsync(() => PrivateBrowser.CookiesAsync(_web.CoreWebView2), _gone.Task);
        _done(address, cookies);
        if (!_closed) Close(); // closed: by the user, or the university may have changed
    }

    /// <summary>True when the browser may go there.</summary>
    private bool Follow(string address)
    {
        switch (_flow.Next(address))
        {
            case SignInStep.Allow: return true;
            // Not inside the event that refuses the old address.
            case SignInStep.Launch: DispatcherQueue.TryEnqueue(() => { if (!_closed && !_flow.IsSigningIn) _web.CoreWebView2?.Navigate(_site.LaunchUri(Guid.NewGuid().ToString())); }); return false;
            case SignInStep.Done: DispatcherQueue.TryEnqueue(() => Finish(address)); return false;
            default: return false;
        }
    }
}
