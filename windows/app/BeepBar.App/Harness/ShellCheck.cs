using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>
/// Clicks through the real main window and changes the engine under it, like <see cref="PanelCheck"/> does for the
/// panel. Runs before the capture of the WinShortcuts board with --check-preview and leaves the window as it was.
/// </summary>
internal sealed class ShellCheck(ShellView view, ShellSession session, Dictionary<(int Model, long Argument), string> documents)
{
    private readonly List<string> _failures = [];

    private string[] Menu() => Menu(view);

    /// <summary>What the view menu offers now; a star is on what is chosen.</summary>
    internal static string[] Menu(ShellView view)
    {
        view.FillViewMenu();
        return [.. view.VisibleMenu.Items.OfType<MenuFlyoutItem>().Select(item => item.Text + (item is RadioMenuFlyoutItem { IsChecked: true } or ToggleMenuFlyoutItem { IsChecked: true } ? " *" : ""))];
    }

    internal static async Task ChooseAsync(ShellView view, string text)
    {
        view.FillViewMenu();
        var item = view.VisibleMenu.Items.OfType<MenuFlyoutItem>().Single(item => item.Text == text);
        var clicked = new TaskCompletionSource();
        item.Click += (_, _) => clicked.SetResult(); // after what the menu does with it
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(item);
        if (peer.GetPattern(PatternInterface.Toggle) is IToggleProvider toggle) toggle.Toggle();
        else if (peer.GetPattern(PatternInterface.SelectionItem) is ISelectionItemProvider choice) choice.Select();
        else ((IInvokeProvider)peer.GetPattern(PatternInterface.Invoke)).Invoke();
        await clicked.Task.WaitAsync(TimeSpan.FromSeconds(5));
    }

    public async Task RunAsync()
    {
        var before = new Dictionary<(int Model, long Argument), string>(documents);
        string home = Title();

        var course = Find("nav.item[3]");
        await Click("nav.item[3]");
        Expect(Title() != home && course is NavigationViewItem { IsSelected: true }, "a click on a course opens and marks it");
        await Click("nav.account.settings");
        Expect(Navigation().SelectedItem is null, "no row is marked while the settings are open");

        Change(Model.Tray, tray => tray["courses"]![0]!["newCount"] = 42);
        session.Published(EngineEventKind.News);
        Expect(ReferenceEquals(course, Find("nav.item[3]")), "a new count leaves the rows alone, or a click on one is lost");
        Expect(Rows().Any(row => row.InfoBadge is { Value: 42, Visibility: Visibility.Visible }), "the new count is in the row");

        Change(Model.Courses, courses => courses["courses"]!.AsArray().RemoveAt(0));
        int rows = Rows().Count();
        session.Published(EngineEventKind.Courses);
        Expect(Rows().Count() == rows - 1, "a course that is gone has no row");

        documents.Clear();
        foreach (var (key, json) in before) documents.Add(key, json);
        session.Published(EngineEventKind.Courses);
        Expect(Rows().Count() == rows, "a course that is back has its row");
        var dialog = new ContentDialog { XamlRoot = view.XamlRoot };
        var opened = new TaskCompletionSource();
        dialog.Opened += (_, _) => opened.SetResult();
        var closed = dialog.ShowAsync();
        await opened.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Expect(view.IsDialogOpen, "a dialog from elsewhere is seen, or the shortcuts on top of it end the app");
        dialog.Hide();
        await closed;
        Expect(!view.IsDialogOpen, "a closed dialog is not in the way");

        double width = view.Width;
        view.Width = 900;
        view.UpdateLayout();
        await Settled();
        Navigation().IsPaneOpen = true;
        view.UpdateLayout();
        var pane = Below(Navigation()).OfType<SplitView>().First();
        Expect(pane is { DisplayMode: SplitViewDisplayMode.CompactOverlay, IsPaneOpen: true }, "in a narrow window the sidebar opens over the page");
        Expect(pane.PaneBackground is not (null or SolidColorBrush { Color.A: 0 }), "the page is not read through the sidebar that is over it");
        view.Width = width;
        view.UpdateLayout();
        await Settled();

        int Unsynced() => Rows().Count(row => row is { SelectsOnInvoked: false, Tag: ShellPage, ActualHeight: > 0, Visibility: Visibility.Visible });
        int unsynced = Unsynced();
        Expect(unsynced > 0 && Find("nav.section[1]") is NavigationViewItem, "the courses that are not synced are there, under a title that can be clicked");
        await Press("nav.section[1]");
        Expect(Unsynced() == 0, "a click on the title puts them away");
        session.Published(EngineEventKind.Courses);
        Expect(Unsynced() == 0, "and they stay away when the courses are drawn again");
        await Press("nav.section[1]");
        Expect(Unsynced() == unsynced, "another click brings them back");

        var bar = (TitleBar)view.FindName("Bar");
        Expect(bar.IsPaneToggleButtonVisible && Navigation().IsPaneOpen, "a wide window opens with the sidebar, and the button that puts it away");
        var toggle = Below(bar).OfType<Button>().FirstOrDefault(button => button.Name == "PART_PaneToggleButton");
        Expect(toggle is { ActualWidth: > 0 }, "that button is on the title bar");
        foreach (bool open in new[] { false, true })
        {
            if (toggle is not null) ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(toggle).GetPattern(PatternInterface.Invoke)).Invoke();
            await Settled();
            Expect(Navigation().IsPaneOpen == open, open ? "another click opens the sidebar again" : "a click makes the sidebar small");
        }
        Expect(new[] { "titlebar.status", "titlebar.sync", "titlebar.shortcuts", "titlebar.search" }.All(id => Find(id) is FrameworkElement { ActualWidth: > 0 } part && Below(bar).Contains(part)), "the status, the sync and the shortcuts are beside the search");

        void Apart(string when)
        {
            var title = (FrameworkElement)view.FindName("PageHeader");
            double end = title.TransformToVisual(view).TransformPoint(new(title.ActualWidth, 0)).X, commands = Left("BarCommands"), start = Left("PageHeader");
            double page = Navigation().IsPaneOpen ? Navigation().OpenPaneLength : 0;
            Expect(start > page && end > start && end <= commands, $"{when}: the title goes from {start:0} to {end:0}, the commands start at {commands:0}");
        }
        double Left(string name) => ((UIElement)view.FindName(name)).TransformToVisual(view).TransformPoint(default).X;
        await Settled();
        Apart("in a wide window");

        await Press("titlebar.search");
        Apart("with the search open");
        Expect(Find("titlebar.search.input") is AutoSuggestBox { Visibility: Visibility.Visible, ActualWidth: 320 } && ((UIElement)view.FindName("SearchButton")).Visibility == Visibility.Collapsed, "the search opens in place of its button");
        ((Control)view.FindName("SettingsButton")).Focus(FocusState.Programmatic);
        await Settled();
        Expect(((UIElement)view.FindName("SearchBox")).Visibility == Visibility.Collapsed, "an empty search closes when the keyboard leaves it");

        // A row that was freed closes the app when the sidebar changes its width: not at once, but always within a few rounds.
        var size = (view.Width, view.Height);
        for (int round = 0; round < 8; round++)
        {
            Last = $"round {round} of the sidebar's rows";
            Change(Model.Courses, courses => courses["courses"]!.AsArray().RemoveAt(0));
            session.Published(EngineEventKind.Courses);
            view.Recolour();
            await Settled();
            documents.Clear();
            foreach (var (key, json) in before) documents.Add(key, json);
            session.Published(EngineEventKind.Courses);
            await Settled();
            GC.Collect();
            GC.WaitForPendingFinalizers();
            foreach (double width in new[] { 900, size.Width })
            {
                view.Width = width;
                view.UpdateLayout();
                await Settled();
                await Settled();
            }
        }
        view.Width = size.Width;
        Expect(ReferenceEquals(course, Find("nav.item[3]")), "a course keeps its row when it goes and comes back, and when the colours change");

        await ChooseAsync(view, "Palette e colori…");
        Expect(Look.Below(view).OfType<SelectorBar>().First().SelectedItem?.Text == "Aspetto", "the palettes open in their tab");

        await Click("nav.item[0]");
        Expect(Title() == home, "Home opens again");
        Expect(Menu() is var menu && menu.Contains("Disposizione dei corsi") && !menu.Contains("Materiali"), $"the view menu of Home: {string.Join(", ", Menu())}");
        while (((TitleBar)view.FindName("Bar")).IsBackButtonEnabled) session.Back();
        if (_failures.Count > 0) throw new InvalidOperationException("The main window does not do this:\n" + string.Join('\n', _failures));
    }

    /// <summary>The last thing that was checked: an error of WinUI that closes the app does not say where it was.</summary>
    internal static string? Last { get; private set; }

    private void Expect(bool holds, string what)
    {
        Last = what;
        if (!holds) _failures.Add(what);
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
        var drawn = new TaskCompletionSource();
        void Drawn(ShellContent content) => drawn.TrySetResult();
        session.Changed += Drawn;
        try
        {
            var peer = FrameworkElementAutomationPeer.CreatePeerForElement(control);
            if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider click) click.Invoke();
            else ((ISelectionItemProvider)peer.GetPattern(PatternInterface.SelectionItem)).Select();
            await drawn.Task.WaitAsync(TimeSpan.FromSeconds(5));
        }
        finally { session.Changed -= Drawn; }
    }

    /// <summary>For what draws no page.</summary>
    private async Task Press(string id)
    {
        if (Find(id) is not Control control) { _failures.Add($"there is no {id}"); return; }
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(control);
        if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider click) click.Invoke();
        else ((ISelectionItemProvider)peer.GetPattern(PatternInterface.SelectionItem)).Select();
        await Settled();
    }

    private Task Settled()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }

    private string Title() => ((TextBlock)view.FindName("PageTitle")).Text;
    private NavigationView Navigation() => (NavigationView)view.FindName("Navigation");
    private IEnumerable<NavigationViewItem> Rows() => Navigation().MenuItems.OfType<NavigationViewItem>();

    private DependencyObject? Find(string id)
    {
        view.UpdateLayout();
        return Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);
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
