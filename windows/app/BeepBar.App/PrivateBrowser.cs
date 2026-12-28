using System.Diagnostics;
using Microsoft.Web.WebView2.Core;

namespace BeepBar.App;

/// <summary>What every WebView2 of BeepBar has in common: private mode, working files of its own that go with it, and nothing of the page outside the page.</summary>
internal static class PrivateBrowser
{
    /// <summary>The event that deletes the files comes from here after the browser has gone: until then someone must hold it.</summary>
    private static readonly HashSet<CoreWebView2Environment> s_ending = [];

    /// <param name="folder">Where the browser may keep its working files. It is deleted when the last browser process ends.</param>
    public static async Task<(CoreWebView2Environment Environment, CoreWebView2ControllerOptions Options)> CreateAsync(string folder)
    {
        // A crash report could carry a password: none goes to Microsoft.
        var environment = await CoreWebView2Environment.CreateWithOptionsAsync("", folder, new CoreWebView2EnvironmentOptions { IsCustomCrashReportingEnabled = true });
        environment.BrowserProcessExited += (sender, _) => { s_ending.Remove(sender); Task.Run(() => Forget(folder)); };
        var options = environment.CreateCoreWebView2ControllerOptions();
        options.IsInPrivateModeEnabled = true;
        return (environment, options);
    }

    /// <summary>Just before a browser of this environment starts.</summary>
    public static void Hold(CoreWebView2Environment environment) => s_ending.Add(environment);

    public static void Restrict(CoreWebView2 core)
    {
        (core.Settings.AreDevToolsEnabled, core.Settings.IsPasswordAutosaveEnabled, core.Settings.IsGeneralAutofillEnabled, core.Settings.AreHostObjectsAllowed, core.Settings.IsWebMessageEnabled) = (false, false, false, false, false);
        // An address for another program, from a frame too.
        core.LaunchingExternalUriScheme += (_, e) => e.Cancel = true;
        core.ServerCertificateErrorDetected += (_, e) => e.Action = CoreWebView2ServerCertificateErrorAction.Cancel;
        core.PermissionRequested += (_, e) => (e.State, e.Handled) = (CoreWebView2PermissionState.Deny, true);
        core.DownloadStarting += (_, e) => (e.Cancel, e.Handled) = (true, true);
    }

    /// <summary>Every cookie the browser holds.</summary>
    public static async Task<IEnumerable<PageCookie>> CookiesAsync(CoreWebView2 core) => (await core.CookieManager.GetCookiesAsync("")).Select(cookie =>
        new PageCookie(cookie.Name, cookie.Value, cookie.Domain, cookie.Path, cookie.IsSecure, cookie.IsHttpOnly, cookie.IsSession ? null : cookie.Expires));

    /// <summary>Private mode writes no cookie or password; this takes the empty profile away too. Not on the UI thread.</summary>
    public static void Forget(string folder)
    {
        try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Debug.WriteLine(error); } // the next launch tries again
    }
}
