using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>Ticks, takes back, removes and adds a lesson on the real page «Watchlist» and plays the engine. Runs with --check-preview and leaves the page as it was.</summary>
internal sealed class WatchlistCheck(ShellView view, WatchlistSession session, ParityContext context)
{
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        string before = context.Documents[(Model.Watchlist, 0)];
        var asked = new List<string>();
        int answer = Status.Ok;
        context.Folders = (name, arguments) => { asked.Add($"{name} {string.Join(' ', arguments)}"); return answer; };
        var list = Look.Below(view).OfType<CourseList>().Single();

        var row = (ListViewItem)Find("watchlist.row[1]")!;
        Expect(AutomationProperties.GetName(row) == "Lezione 17 · MPI collective operations, AMSC, mer 18 nov, 1 h 08 rimasti", $"a row says all it shows: {AutomationProperties.GetName(row)}");
        row.Focus(FocusState.Keyboard);
        var check = Look.Below(row).OfType<CheckBox>().Single();
        ((IToggleProvider)FrameworkElementAutomationPeer.CreatePeerForElement(check).GetPattern(PatternInterface.Toggle)).Toggle();
        await QueueAsync();
        Expect(asked.SequenceEqual(["RecordingsSetDone l102-17 True True"]), $"a tick asks the engine: {string.Join(", ", asked)}");
        Expect(check.IsChecked == false && Find("watchlist.toast") is FrameworkElement { Visibility: Visibility.Collapsed }, "nothing changes before the engine has saved it");
        HomeFixtures.Ticked(context.Documents, "l102-17");
        Publish(model => model["lessons"]!.AsArray().RemoveAt(1));
        Expect(Find("watchlist.toast.button") is Button, "a lesson that is done can be taken back");
        Expect(FocusManager.GetFocusedElement(view.XamlRoot) is ListViewItem next && AutomationProperties.GetAutomationId(next).StartsWith("watchlist.", StringComparison.Ordinal), "the keyboard stays in the list");
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement((Button)Find("watchlist.toast.button")!).GetPattern(PatternInterface.Invoke)).Invoke();
        await QueueAsync();
        Expect(asked[^1] == "RecordingsUndoDone l102-17", $"the engine takes it back, onto the list too (#933): {asked[^1]}");
        Restore();

        list.Enter(session.Shown!.Rows[0]);
        view.UpdateLayout();
        Expect(list.Items.Count == 6, "Enter closes a group");
        list.Enter(session.Shown!.Rows[0]);
        view.UpdateLayout();

        var shown = new TaskCompletionSource();
        view.SheetOpened = () => shown.TrySetResult();
        view.AddLesson("", 102);
        await shown.Task;
        var dialog = Look.Below(view).OfType<ContentDialog>().Single();
        Expect(!dialog.IsPrimaryButtonEnabled, "a lesson needs a link");
        ((TextBox)Find("dialog.addLesson.link")!).Text = "https://example.org";
        await QueueAsync();
        Expect(dialog.IsPrimaryButtonEnabled && ((ComboBox)Find("dialog.addLesson.course")!).SelectedItem is ComboBoxItem { Content: "AMSC" }, "the course of the page is chosen already");
        answer = Status.InvalidArgument;
        Primary(dialog);
        await QueueAsync();
        Expect(asked[^1] == "RecordingsAddLesson https://example.org  102" && Find("dialog.addLesson.problem") is InfoBar { IsOpen: true } && view.IsDialogOpen, "a wrong link is said and stays in its field");
        var closed = new TaskCompletionSource();
        view.SheetClosed = closed.SetResult;
        answer = Status.Ok;
        Primary(dialog);
        await closed.Task;
        view.SheetOpened = view.SheetClosed = null;

        Publish(model => (model["access"], model["signInProblem"]) = ("needsSignIn", "Il Politecnico non risponde."));
        Expect(Find("watchlist.signIn") is Button && Find("watchlist.problem") is InfoBar { IsOpen: true }, "without the session the page offers the sign-in and says what went wrong");
        Publish(model => model["lessons"] = new JsonArray());
        Expect(list.Items.Count == 0, "an empty list has no rows");
        Restore();
        if (_failures.Count > 0) throw new InvalidOperationException(string.Join(Environment.NewLine, _failures));

        void Publish(Action<JsonNode> change)
        {
            var model = JsonNode.Parse(context.Documents[(Model.Watchlist, 0)])!;
            change(model);
            context.Documents[(Model.Watchlist, 0)] = model.ToJsonString();
            session.Published(EngineEventKind.Recordings);
            view.UpdateLayout();
        }

        void Restore()
        {
            context.Documents[(Model.Watchlist, 0)] = before;
            session.Published(EngineEventKind.Recordings);
            view.UpdateLayout();
        }
    }

    private static void Primary(ContentDialog dialog) =>
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(Look.Below(dialog).OfType<Button>().Single(button => button.Name == "PrimaryButton")).GetPattern(PatternInterface.Invoke)).Invoke();

    private async Task QueueAsync()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        await done.Task;
        view.UpdateLayout();
    }

    private DependencyObject? Find(string id) => Look.Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);

    private void Expect(bool condition, string what)
    {
        if (!condition) _failures.Add($"FAILED: {what}");
    }
}
