using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>
/// Clicks through the real tray panel and changes the engine under it: what the tests of the model and the session
/// cannot see. Runs before the capture of the WinTray board with --check-preview, one app at a time, and leaves the
/// panel as it was.
/// </summary>
internal sealed class PanelCheck(TrayPanel panel, PanelSession session, Dictionary<(int Model, long Argument), string> documents)
{
    private readonly FrameworkElement _root = panel.Root;
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        var before = new Dictionary<(int Model, long Argument), string>(documents);

        await Click("tray.course[1]");
        Expect(Find("tray.course.open[1]") is not null, "a click on a course opens it");
        Expect(Focused() == "tray.course[1].heading", $"the open course keeps the focus, not {Focused()}");
        await Click("tray.course[1].heading");
        Expect(Find("tray.course.open[1]") is null, "a second click closes it");
        Expect(Focused() == "tray.course[1]", $"the closed course keeps the focus, not {Focused()}");

        Load("WinTraySyncing");
        session.Published(EngineEventKind.SyncStatus);
        var stop = Find("tray.stop");
        string text = Text("tray.header");
        Change(Model.SyncStatus, status => status["progress"]!["done"] = status["progress"]!["done"]!.GetValue<int>() + 1);
        session.Published(EngineEventKind.SyncStatus);
        Expect(Text("tray.header") != text, "the progress moves on");
        Expect(stop is not null && ReferenceEquals(stop, Find("tray.stop")), "Stop stays the same button while the progress moves, or a click on it is lost");

        documents.Remove((Model.Tray, 0));
        documents.Remove((Model.Home, 0));
        session.Published(EngineEventKind.SyncStatus);
        Expect(!IsShown("tray.coursesHeader"), "without an engine there is no course list");
        documents[(Model.Tray, 0)] = before[(Model.Tray, 0)];
        session.Published(EngineEventKind.SyncStatus);
        Expect(IsShown("tray.coursesHeader") && IsShown("tray.courses"), "an engine without courses says so");

        Change(Model.Settings, settings => settings["rootPath"] = null);
        session.Published(EngineEventKind.Settings);
        Expect(Find("tray.tile[0]") is Control { IsEnabled: false, Opacity: < 1 }, "a button that does nothing looks like it");

        documents.Clear();
        foreach (var (key, json) in before) documents.Add(key, json);
        session.Published(EngineEventKind.Settings);
        panel.Opening();
        _root.UpdateLayout();
        Expect(Focused() == "tray.sync", $"opened again, the panel starts at the top, not at {Focused()}");
        (Find("tray.sync") as Control)?.Focus(FocusState.Pointer); // without the focus frame, for the capture
        if (_failures.Count > 0) throw new InvalidOperationException("The tray panel does not do this:\n" + string.Join('\n', _failures));
    }

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }

    private void Load(string board)
    {
        foreach (var (key, json) in FixtureNative.Documents(board)) documents[key] = json;
    }

    private void Change(int model, Action<JsonNode> change)
    {
        var document = JsonNode.Parse(documents[(model, 0)])!;
        change(document);
        documents[(model, 0)] = document.ToJsonString();
    }

    /// <summary>As Narrator does it. XAML delivers the click later, so this waits for the drawing that follows.</summary>
    private async Task Click(string id)
    {
        if (Find(id) is not Control control) { _failures.Add($"there is no {id}"); return; }
        control.Focus(FocusState.Keyboard);
        var drawn = new TaskCompletionSource();
        void Drawn(PanelContent content) => drawn.TrySetResult();
        session.Changed += Drawn;
        try
        {
            ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(control).GetPattern(PatternInterface.Invoke)).Invoke();
            await drawn.Task.WaitAsync(TimeSpan.FromSeconds(5));
        }
        finally { session.Changed -= Drawn; }
        _root.UpdateLayout();
    }

    private string? Focused() => FocusManager.GetFocusedElement(_root.XamlRoot) is DependencyObject element ? AutomationProperties.GetAutomationId(element) : null;
    private bool IsShown(string id) => Find(id) is FrameworkElement { Visibility: Visibility.Visible };
    private string Text(string id) => string.Join(' ', Below(Find(id)!).OfType<TextBlock>().Select(block => block.Text));
    private DependencyObject? Find(string id)
    {
        _root.UpdateLayout();
        return Below(_root).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);
    }

    private static IEnumerable<DependencyObject> Below(DependencyObject parent)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            yield return child;
            foreach (var inside in Below(child)) yield return inside;
        }
    }
}
