using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.Web.WebView2.Core;

namespace BeepBar.App;

/// <summary>The browser of the recordings, told what to do as the engine would, with sites that this check answers for: no network, no account.</summary>
internal static partial class RecordingsCheck
{
    private const string Site = "https://archive.polimi.example";

    public static async Task RunAsync()
    {
        string folder = Path.Combine(Path.GetTempPath(), "BeepBar-recordings-check-" + Guid.NewGuid().ToString("N"));
        var log = new List<string>();
        var answers = new Dictionary<ulong, string?>();
        var arrived = new SemaphoreSlim(0);
        var failures = new List<string>();
        ulong number = 0, current = 0;
        bool isPrivate = false;
        CoreWebView2? inside = null;
        Windows.Foundation.Deferral? slow = null;
        FixtureNative native = null!;
        native = new FixtureNative(new Dictionary<(int, long), string>())
        {
            PageReported = (what, command, navigation, url, isLoading) =>
            {
                bool isLoad = what is PageEvent.LoadStarted or PageEvent.LoadRedirected or PageEvent.LoadFinished or PageEvent.LoadFailed;
                if (isLoad && command < current) return; // as the engine
                log.Add($"{what} {url?.Replace(Site, "")} {isLoading}");
                arrived.Release();
            },
            PageAnswered = (request, text) => { answers.Add(request, text); arrived.Release(); },
            PageAsked = (question, url, value) =>
            {
                log.Add($"{question}? {url?.Replace(Site, "")} {value}");
                arrived.Release();
                return question != PageQuestion.ServerError && url?.Contains("refused", StringComparison.Ordinal) != true;
            },
        };
        var clock = Stopwatch.StartNew();
        using var engine = Engine.Create(native, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()), TimeProvider.System, "{}", out _)!;
        var page = new RecordingsPage(engine, folder, () => "BeepBar")
        {
            Prepare = core =>
            {
                inside = core;
                isPrivate = core.Profile.IsInPrivateModeEnabled;
                core.AddWebResourceRequestedFilter(Site + "/*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
                core.WebResourceRequested += (_, e) =>
                {
                    string path = new Uri(e.Request.Uri).AbsolutePath;
                    if (path == "/slow") { slow = e.GetDeferral(); arrived.Release(); return; }
                    (string body, int status) = path switch
                    {
                        "/start" => ("<script>document.cookie='js=1; path=/; secure'; location='/form'</script>", 200),
                        "/form" => ("<title>form</title><iframe src='/refused-frame'></iframe><input id=a>", 200),
                        "/broken" => ("no", 503),
                        "/echo" => ($"<title>{(e.Request.Headers.Contains("Cookie") ? e.Request.Headers.GetHeader("Cookie") : "")}</title>", 200),
                        "/dialog" => ("<script>alert(1); window.onbeforeunload=()=>'stay'; document.title='after'</script>", 200),
                        _ => ("", 200),
                    };
                    e.Response = core.Environment.CreateWebResourceResponse(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(body)).AsRandomAccessStream(), status, "-", "Content-Type: text/html");
                };
            },
        };
        page.Start();

        ulong Send(PageCommand command, string? text = null)
        {
            native.Page(command, ++number, text);
            if (command is PageCommand.Load or PageCommand.Stop or PageCommand.Open) current = number;
            return number;
        }
        async Task<bool> Until(Func<bool> condition)
        {
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            try { while (!condition()) await arrived.WaitAsync(limit.Token); return true; }
            catch (OperationCanceledException) { return false; }
        }
        async Task Expect(Func<bool> condition, string what)
        {
            if (!await Until(condition)) throw new InvalidOperationException($"Recordings: {string.Join("; ", [.. failures, what])}; seen: {string.Join(", ", log)}"); // the rest would only wait
            log.Clear();
        }
        async Task<string?> Ask(PageCommand command, string? text = null)
        {
            ulong request = Send(command, text);
            if (!await Until(() => answers.ContainsKey(request))) throw new InvalidOperationException($"Recordings: {string.Join("; ", failures)}; {command} {text} is not answered");
            return answers.GetValueOrDefault(request);
        }

        // All of it sent before there is a browser.
        Send(PageCommand.Open);
        long expires = DateTimeOffset.UtcNow.AddDays(100).ToUnixTimeSeconds(); // Chromium keeps none for more than 400 days
        string saved = $$"""[{"name":"SSO","value":"a=b","domain":"archive.polimi.example","path":"/","secure":true,"httpOnly":true},{"name":"WBX","value":"x","domain":".webex.example","path":"/","expires":{{expires}},"secure":true,"httpOnly":false}]""";
        ulong set = Send(PageCommand.SetCookies, saved);
        Send(PageCommand.Load, Site + "/start");
        await Expect(() => log.Contains("LoadFinished /form False"), "a page goes on by itself to the next, in a window nobody sees");
        long took = clock.ElapsedMilliseconds;
        if (!answers.ContainsKey(set) || !isPrivate) failures.Add("the saved session is in place before the first load, in a private browser");

        if (await Ask(PageCommand.Run, "document.title") != "form") failures.Add("a script gives its text");
        if (await Ask(PageCommand.Run, "1 + 1") is not null || await Ask(PageCommand.Run, "nothing.here") is not null) failures.Add("a script that gives no text, or fails, gives nothing");
        if (await Ask(PageCommand.Run, "document.visibilityState") != "visible") failures.Add("the hidden page is not slowed down as one in the background");
        var cookies = JsonDocument.Parse(await Ask(PageCommand.Cookies) ?? "[]").RootElement.EnumerateArray().ToDictionary(cookie => cookie.GetProperty("name").GetString()!);
        if (cookies.Count != 3 || !cookies["SSO"].GetProperty("httpOnly").GetBoolean() || cookies["SSO"].TryGetProperty("expires", out _) || cookies["WBX"].GetProperty("expires").GetDouble() != expires
            || cookies["WBX"].GetProperty("domain").GetString() != ".webex.example" || cookies["js"].GetProperty("value").GetString() != "1")
            failures.Add("the cookies come back as they were given, with those of the page: " + string.Join(" ", cookies.Values));
        await Ask(PageCommand.DeleteCookie, """{"name":"js","value":"1","domain":"archive.polimi.example","path":"/","secure":true,"httpOnly":false}""");
        Send(PageCommand.Load, Site + "/echo");
        await Expect(() => log.Contains("LoadFinished /echo False"), "the next page loads");
        if (await Ask(PageCommand.Run, "document.title") != "SSO=a=b") failures.Add("a deleted cookie is gone and the others are sent");

        Send(PageCommand.Load, Site + "/form");
        await Expect(() => log.Contains("Navigation? /refused-frame 0") && log.Contains("LoadFinished /form False"), "a frame is asked about, as a frame");
        await Ask(PageCommand.Run, "void window.open('/popup')");
        await Expect(() => log.Contains("NewWindow? /popup 0") && log.Contains("LoadFinished /popup False"), "a new window opens in this one");
        await Ask(PageCommand.Run, "void (location='/refused')");
        await Expect(() => log.Contains("Navigation? /refused 1"), "a page of the site is asked about");
        if (await Ask(PageCommand.Run, "location.pathname") != "/popup") failures.Add("a refused page does not load");
        if (log.Any(line => line.StartsWith("Load", StringComparison.Ordinal))) failures.Add("a refused page is not a load: " + string.Join(", ", log));
        log.Clear();
        Send(PageCommand.Load, Site + "/broken");
        await Expect(() => log.Contains("ServerError?  503"), "an error of the server is asked about");
        if (log.Any(line => line.StartsWith("LoadFinished", StringComparison.Ordinal))) failures.Add("and is not a page that has loaded");
        Send(PageCommand.Load, "https://nobody.invalid/");
        await Expect(() => log.Any(line => line.StartsWith("LoadFailed", StringComparison.Ordinal)), "a site that is not there is a failure");
        Send(PageCommand.Load, Site + "/dialog");
        await Expect(() => log.Contains("LoadFinished /dialog False"), "a question of the page holds nothing up");
        Send(PageCommand.Load, Site + "/form");
        await Expect(() => log.Contains("LoadFinished /form False"), "nor does leaving it");

        if (page.Window is not { IsVisible: false }) failures.Add("until now nobody has seen a window");
        Send(PageCommand.Show);
        string? size = await Ask(PageCommand.Run, "document.hasFocus() + ' ' + (innerWidth > 600)");
        if (page.Window is not { IsVisible: true } || size?.EndsWith("true", StringComparison.Ordinal) != true) failures.Add($"the user sees the page, as large as the window: {size}");
        PostMessage(Microsoft.UI.Win32Interop.GetWindowFromWindowId(page.Window!.Id), 0x0010, 0, 0); // WM_CLOSE
        await Expect(() => log.Any(line => line.StartsWith("WindowClosed", StringComparison.Ordinal)), "the engine hears that the user closed it");
        if (page.Window is not { IsVisible: false } || await Ask(PageCommand.Run, "document.title") != "form") failures.Add("a closed window is only hidden: the page is the engine's");

        Send(PageCommand.Show);
        Send(PageCommand.Load, Site + "/slow");
        await Expect(() => slow is not null && log.Contains("LoadStarted /slow True"), "a page that is slow to come has started");
        PostMessage(Microsoft.UI.Win32Interop.GetWindowFromWindowId(page.Window!.Id), 0x0010, 0, 0);
        await Expect(() => log.Contains("WindowClosed /slow True"), "until it comes the address is already its own, not that of the page before");
        slow!.Complete();
        Send(PageCommand.Load, Site + "/form");
        await Expect(() => log.Contains("LoadFinished /form False"), "and another load takes its place");
        Send(PageCommand.Show);

        _ = inside!.CallDevToolsProtocolMethodAsync("Page.crash", "{}");
        await Expect(() => log.Any(line => line.StartsWith("ProcessEnded", StringComparison.Ordinal)), "a page whose process ends says so");
        Send(PageCommand.Load, Site + "/form");
        await Expect(() => log.Contains("LoadFinished /form False"), "and can load again");
        Process.GetProcessById((int)inside!.BrowserProcessId).Kill();
        await Expect(() => log.Any(line => line.StartsWith("ProcessEnded", StringComparison.Ordinal)), "so does a browser that ends");
        Send(PageCommand.Load, Site + "/form");
        await Expect(() => log.Contains("LoadFinished /form False"), "and another one takes its place");
        if (page.Window is not { IsVisible: true }) failures.Add("a user who was signing in sees the new one");
        Send(PageCommand.Hide);

        ulong last = Send(PageCommand.Cookies);
        Send(PageCommand.Close);
        Send(PageCommand.Open);
        if (await Ask(PageCommand.Cookies) != "[]") failures.Add("another browser knows nothing of the one before");
        page.Leave();
        Send(PageCommand.Show);
        if (await Ask(PageCommand.Cookies) is null || page.Window is not { IsVisible: false }) failures.Add("while BeepBar quits the window does not come back");
        Send(PageCommand.Close);
        if (await Ask(PageCommand.Cookies) is not null) failures.Add("without a browser the answer is nothing");

        // A runtime that is not there: the browser cannot start. With a folder it cannot write to, Edge would open a dialog of its own and wait for a click.
        const string runtime = "WEBVIEW2_BROWSER_EXECUTABLE_FOLDER";
        string? before = Environment.GetEnvironmentVariable(runtime);
        try
        {
            Environment.SetEnvironmentVariable(runtime, Path.Combine(folder, "nothing"));
            new RecordingsPage(engine, folder + "-2", () => "BeepBar").Start();
            log.Clear();
            Send(PageCommand.Open);
            Send(PageCommand.Load, Site + "/form");
            await Expect(() => log.Any(line => line.StartsWith("ProcessEnded", StringComparison.Ordinal)), "a browser that does not start says so at the load");
            Send(PageCommand.Show);
            await Expect(() => log.Any(line => line.StartsWith("WindowClosed", StringComparison.Ordinal)), "and gives the sign-in up when the user should see it, instead of waiting for ever");
            Send(PageCommand.Close);
        }
        finally { Environment.SetEnvironmentVariable(runtime, before); }
        clock.Restart();
        for (int i = 0; Directory.Exists(folder) && Directory.EnumerateDirectories(folder).Any() && i < 150; i++) await Task.Delay(100);
        if (Directory.Exists(folder) && Directory.EnumerateDirectories(folder).Any()) failures.Add("the browser's files are gone 15 s after it");
        PrivateBrowser.Forget(folder);
        if (failures.Count > 0) throw new InvalidOperationException("Recordings: " + string.Join("; ", failures));
        Console.WriteLine($"Recordings: first page after {took} ms, files gone {clock.ElapsedMilliseconds} ms after the browser; focus and size: {size}");
    }

    [System.Runtime.InteropServices.LibraryImport("user32.dll", EntryPoint = "PostMessageW")]
    private static partial int PostMessage(nint window, uint message, nuint wParam, nint lParam);
}
