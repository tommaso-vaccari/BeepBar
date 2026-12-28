using System.Diagnostics;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.Storage.Streams;

namespace BeepBar.App;

/// <summary>The whole sign-in in the real browser, with a site that this check answers for: no network, no account.</summary>
internal static class SignInCheck
{
    private const string Token = "moodlemobile://token=c2lnbmF0dXJlOjo6VG9rZW4rLw==";

    public static async Task RunAsync(MoodleSite site, Func<string, string> text)
    {
        string folder = Path.Combine(Path.GetTempPath(), "BeepBar-sign-in-check-" + Guid.NewGuid().ToString("N"));
        var asked = new List<string>();
        var done = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var clock = Stopwatch.StartNew();
        int answers = 0, starts = 0, cookies = -1;
        // A site that gives the token only right after a sign-in: here the first one is missed, and Reload has to begin a new session.
        bool misses = site.NeedsNewSession;
        SignInWindow? opened = null;
        string? handed = null;
        bool isPrivate = false;
        var window = new SignInWindow(site, folder, text, Microsoft.UI.Xaml.ElementTheme.Default, (address, json) => { answers++; handed = json; done.TrySetResult(address); }, () => done.TrySetException(new InvalidOperationException("Sign-in: the browser does not start")))
        {
            Prepare = core =>
            {
                isPrivate = core.Profile.IsInPrivateModeEnabled && Directory.Exists(folder);
                core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
                var session = core.CookieManager.CreateCookie("MoodleSession", "a", new Uri(site.Home).Host, "/");
                session.IsSecure = true;
                core.CookieManager.AddOrUpdateCookie(session);
                core.NavigationCompleted += (_, _) =>
                {
                    if (misses && starts == 1) ((IInvokeProvider)new ButtonAutomationPeer(Look.Below(opened!.Content).OfType<Button>().Single())).Invoke();
                };
                core.WebResourceRequested += async (_, e) =>
                {
                    asked.Add(e.Request.Uri);
                    if (e.Request.Uri == site.LoginUri)
                    {
                        starts++;
                        using var wait = e.GetDeferral();
                        cookies = (await core.CookieManager.GetCookiesAsync(site.Home)).Count;
                        e.Response = core.Environment.CreateWebResourceResponse(Stream(misses && starts == 1 ? "" : $"<script>location='moodlemobile://token=bm9ib2R5'; setTimeout(()=>{{location='{site.Home}/my/'}},200)</script>"), 200, "OK", "Content-Type: text/html");
                        wait.Complete();
                        return;
                    }
                    string path = new Uri(e.Request.Uri).AbsolutePath;
                    // A token nobody asked for, a page of another program and the landing page; then the token that was asked for.
                    string body = path.EndsWith("/launch.php", StringComparison.Ordinal) ? $"<script>location='{Token}'</script>" : "";
                    e.Response = core.Environment.CreateWebResourceResponse(Stream(body), 200, "OK", "Content-Type: text/html");
                };
            },
        };
        window.Closed += (_, _) => closed.TrySetResult();
        opened = window;
        window.Activate();
        if (await Task.WhenAny(done.Task, Task.Delay(TimeSpan.FromSeconds(20))) != done.Task)
        {
            window.Close();
            throw new InvalidOperationException("Sign-in: no token after 20 s. Asked for: " + string.Join(", ", asked));
        }
        long took = clock.ElapsedMilliseconds;
        await closed.Task;
        var failures = new List<string>();
        if (await done.Task != Token || answers != 1) failures.Add("the engine gets the address as the site wrote it, once");
        if (!asked.Any(address => address.StartsWith(site.LoginUri, StringComparison.Ordinal))) failures.Add("it starts at the sign-in page");
        if ((starts, cookies) != (misses ? (2, 0) : (1, 1))) failures.Add($"Reload forgets the session where the site needs a new one ({starts} starts, {cookies} cookies at the last)");
        if ((handed?.Contains("\"MoodleSession\"", StringComparison.Ordinal) ?? false) != site.IsPolimi) failures.Add("the cookies come with the token from Polimi, and from nobody else");
        if (!isPrivate) failures.Add("the browser is private, and works in the folder it was given");
        for (int i = 0; Directory.Exists(folder) && i < 100; i++) await Task.Delay(100);
        if (Directory.Exists(folder)) failures.Add("the browser's files are gone 10 s after the window");
        if (failures.Count > 0) throw new InvalidOperationException("Sign-in: " + string.Join("; ", failures));
        Console.WriteLine($"Sign-in: token after {took} ms, files gone after {clock.ElapsedMilliseconds} ms");
    }

    private static IRandomAccessStream Stream(string body) => new MemoryStream(System.Text.Encoding.UTF8.GetBytes(body)).AsRandomAccessStream();
}
