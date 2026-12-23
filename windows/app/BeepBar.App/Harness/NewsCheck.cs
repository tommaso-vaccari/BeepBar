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
/// Clicks a choice on the real page «Novità» and plays the engine that carries it out. Runs before the capture of the
/// WinNews board with --check-preview and leaves the page as it was.
/// </summary>
internal sealed class NewsCheck(FrameworkElement view, ShellSession shell, NewsSession session, ParityContext context)
{
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        string before = context.Documents[(Model.PendingChoices, 0)];
        var resolved = new List<(string Id, int Option)>();
        context.Resolve = (id, option) => { resolved.Add((id, option)); return Status.Ok; };

        var tabs = (SelectorBar)Find("news.filter")!;
        tabs.SelectedItem = tabs.Items[(int)NewsTab.Files];
        Expect(Find("news.card[0]") is null && Find("news.list.row[0]") is not null, "the tab of the files has the files and no choice");
        tabs.SelectedItem = tabs.Items[(int)NewsTab.Resolve];
        Expect(Find("news.card[2]") is not null && Find("news.list.row[0]") is null, "the tab of the choices has only them");
        Expect(resolved.Count == 0, "opening a tab chooses nothing");

        var second = Find("news.card[1]")!;
        var trash = Below(second).OfType<Button>().ElementAt(1);
        trash.Focus(FocusState.Keyboard);
        var clicked = new TaskCompletionSource();
        trash.Click += (_, _) => clicked.TrySetResult();
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(trash).GetPattern(PatternInterface.Invoke)).Invoke();
        await clicked.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var choices = JsonNode.Parse(before)!;
        string wanted = (string)choices["items"]![1]!["id"]!;
        Expect(resolved.SequenceEqual([(wanted, 1)]), "the clicked option, and no other, reaches the engine");
        Expect(ReferenceEquals(Find("news.card[1]"), second), "the card waits for the engine");

        choices["items"]!.AsArray().RemoveAt(1);
        context.Documents[(Model.PendingChoices, 0)] = choices.ToJsonString();
        var first = Find("news.card[0]");
        session.Published(EngineEventKind.PendingChoices);
        Expect(Find("news.card[2]") is null && ReferenceEquals(Find("news.card[0]"), first), "only the settled card goes");
        var focus = FocusManager.GetFocusedElement(view.XamlRoot) as DependencyObject;
        Expect(focus is Button && Below(Find("news.card[1]")!).Contains(focus), "the next card has the keyboard");

        context.Resolve = (_, _) => Status.Busy;
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement((Button)focus!).GetPattern(PatternInterface.Invoke)).Invoke();
        var refused = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, refused.SetResult);
        await refused.Task;
        view.UpdateLayout();
        Expect(Below(view).OfType<InfoBar>().Any(bar => bar.IsOpen && bar.Message.Length > 0), "a refusal is said");

        context.Resolve = null;
        context.Documents[(Model.PendingChoices, 0)] = before;
        shell.Back(); // away and here again, as the user would
        shell.Go(new(ShellPageKind.News));
        Expect(((SelectorBar)Find("news.filter")!).SelectedItem is SelectorBarItem { Tag: NewsTab.All } && Find("news.card[2]") is not null, "the page opens again on everything");
        if (_failures.Count > 0) throw new InvalidOperationException("The page «Novità» does not do this:\n" + string.Join('\n', _failures));
    }

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }

    private DependencyObject? Find(string id)
    {
        view.UpdateLayout();
        return Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id && element is FrameworkElement { ActualHeight: > 0 });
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
