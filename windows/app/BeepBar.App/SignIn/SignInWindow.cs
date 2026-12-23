using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.Graphics;

namespace BeepBar.App;

/// <summary>
/// The university's own sign-in page in a window of its own (#471). The browser lives as long as the window, in private
/// mode: what the user types stays between them and the page, and nothing of it is on disk afterwards.
/// </summary>
internal sealed partial class SignInWindow : Window
{
    public const string RuntimeDownload = "https://developer.microsoft.com/microsoft-edge/webview2/consumer/";

    private readonly SignInFlow _flow;
    private readonly MoodleSite _site;
    private readonly string _folder;
    private readonly Action<string> _done;
    private readonly WebView2 _web = new();
    private readonly Grid _waiting;
    private readonly DispatcherQueueTimer _retry;
    private bool _closed;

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

    /// <param name="folder">Where the browser may keep its working files. It is deleted when the browser ends.</param>
    /// <param name="done">Takes the address with the token, at most once.</param>
    public SignInWindow(MoodleSite site, string folder, Func<string, string> text, ElementTheme theme, Action<string> done)
    {
        (_site, _flow, _folder, _done) = (site, new(site), folder, done);
        Title = string.Format(text("sign_in_to_08856b"), site.Name);
        AppWindow.SetIcon("Assets/AppIcon/BeepBar.ico");

        var reload = new Button { Content = text("reload_69954b"), HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(12, 8, 12, 8) };
        AutomationProperties.SetAutomationId(reload, "signin.reload");
        reload.Click += (_, _) => { _flow.Restart(); Load(); };
        AutomationProperties.SetAutomationId(_web, "signin.page");

        var words = new TextBlock { Text = string.Format(text("waiting_for_to_respond_this_can_take_a_few_secon_bda217"), site.Name), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 340 };
        AutomationProperties.SetLiveSetting(words, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        _waiting = new Grid
        {
            Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"],
            Children = { new StackPanel { Spacing = 12, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Children = { new ProgressRing { IsActive = true }, words } } },
        };
        Grid.SetRow(_web, 1);
        Grid.SetRow(_waiting, 1);
        var root = new Grid { RequestedTheme = theme, RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { reload, _web, _waiting } };
        Content = root;

        _retry = DispatcherQueue.CreateTimer();
        (_retry.Interval, _retry.IsRepeating) = (TimeSpan.FromSeconds(1), false);
        _retry.Tick += (_, _) => Load();
        root.Loaded += (_, _) =>
        {
            double scale = root.XamlRoot.RasterizationScale;
            AppWindow.Resize(new SizeInt32((int)(920 * scale), (int)(720 * scale)));
            Start();
        };
        Closed += (_, _) => { _closed = true; _retry.Stop(); _web.Close(); };
    }

    private async void Start()
    {
        try
        {
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync("", _folder, new CoreWebView2EnvironmentOptions());
            // The files are in use until the last browser process is gone, a moment after the window.
            string folder = _folder;
            environment.BrowserProcessExited += (_, _) => Forget(folder);
            var options = environment.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            if (_closed) return;
            await _web.EnsureCoreWebView2Async(environment, options);
        }
        catch (Exception error) when (error is System.Runtime.InteropServices.COMException or FileNotFoundException or ObjectDisposedException or InvalidOperationException)
        {
            Debug.WriteLine(error);
            if (!_closed) Close();
            return;
        }
        if (_closed || _web.CoreWebView2 is not { } core) return;
        (core.Settings.AreDevToolsEnabled, core.Settings.IsPasswordAutosaveEnabled, core.Settings.IsGeneralAutofillEnabled, core.Settings.AreHostObjectsAllowed, core.Settings.IsWebMessageEnabled) = (false, false, false, false, false);
        core.NavigationStarting += (_, e) =>
        {
            e.Cancel = !Follow(e.Uri);
            if (!e.Cancel) _waiting.Visibility = Visibility.Visible;
        };
        // An address for another program, such as the one with the token: Windows must not look for that program.
        core.LaunchingExternalUriScheme += (_, e) => { e.Cancel = true; Follow(e.Uri); };
        core.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (Uri.TryCreate(e.Uri, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps) core.Navigate(e.Uri);
        };
        core.PermissionRequested += (_, e) => (e.State, e.Handled) = (CoreWebView2PermissionState.Deny, true);
        core.DownloadStarting += (_, e) => (e.Cancel, e.Handled) = (true, true);
        core.NavigationCompleted += (_, e) =>
        {
            if (e.IsSuccess || e.HttpStatusCode != 0) { _flow.Loaded(); _waiting.Visibility = Visibility.Collapsed; }
            // A cancelled navigation is one of the steps above, not a failure: starting over would never end.
            else if (e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled && _flow.Retry()) _retry.Start();
        };
        Prepare?.Invoke(core);
        Load();
    }

    private void Load()
    {
        if (_closed || _web.CoreWebView2 is not { } core) return;
        _retry.Stop();
        _waiting.Visibility = Visibility.Visible;
        core.Navigate(_site.LoginUri);
    }

    /// <summary>True when the browser may go there.</summary>
    private bool Follow(string address)
    {
        switch (_flow.Next(address))
        {
            case SignInStep.Allow: return true;
            // Not inside the event that refuses the old address.
            case SignInStep.Launch: DispatcherQueue.TryEnqueue(() => { if (!_closed) _web.CoreWebView2?.Navigate(_site.LaunchUri(Guid.NewGuid().ToString())); }); return false;
            case SignInStep.Done: DispatcherQueue.TryEnqueue(() => { _done(address); if (!_closed) Close(); }); return false;
            default: return false;
        }
    }

    /// <summary>Private mode writes no cookie or password; this takes the empty profile away too.</summary>
    public static void Forget(string folder)
    {
        try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Debug.WriteLine(error); } // the next sign-in tries again
    }
}
