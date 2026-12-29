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

    public async Task RunAsync()
    {
        var before = new Dictionary<(int Model, long Argument), string>(documents);
        string home = Title();

        var course = Find("nav.item[3]");
        await Click("nav.item[3]");
        Expect(Title() != home && course is NavigationViewItem { IsSelected: true }, "a click on a course opens and marks it");
        await Click("nav.account.settings");
        Expect(Navigation().SelectedItem is null, "no row is marked while the settings are open");
        Expect(Find("settings.tab[4]") is SelectorBarItem { IsSelected: false }, "the gear opens the settings where they were");
        await Click("nav.item[3]");
        await Click("nav.account.open");
        await Settled(); // the page opens first, then its tab
        Expect(Find("settings.tab[4]") is SelectorBarItem { IsSelected: true }, "a click on the account opens its page of the settings");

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

        double wide = view.Width;
        view.Width = 800; // from 832 the open sidebar moves the page
        view.UpdateLayout();
        await Settled();
        Navigation().IsPaneOpen = true;
        view.UpdateLayout();
        var pane = Below(Navigation()).OfType<SplitView>().First();
        Expect(pane is { DisplayMode: SplitViewDisplayMode.CompactOverlay, IsPaneOpen: true }, "in a narrow window the sidebar opens over the page");
        Expect(pane.PaneBackground is not (null or SolidColorBrush { Color.A: 0 }), "the page is not read through the sidebar that is over it");
        view.Width = wide;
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
        Expect(bar.Title == "BeepBar" && !Below(bar).OfType<TextBlock>().Any(words => words.Text == Title()), "the title bar says the app, not the page");
        Expect(bar.IsPaneToggleButtonVisible && Navigation().IsPaneOpen, "a wide window opens with the sidebar, and the button that puts it away");
        var toggle = Below(bar).OfType<Button>().FirstOrDefault(button => button.Name == "PART_PaneToggleButton");
        Expect(toggle is { ActualWidth: > 0 }, "that button is on the title bar");
        foreach (bool open in new[] { false, true })
        {
            if (toggle is not null) ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(toggle).GetPattern(PatternInterface.Invoke)).Invoke();
            await Settled();
            var icon = ((NavigationViewItem)Find("nav.item[0]")!).Icon;
            double Middle(FrameworkElement part) => part.TransformToVisual(view).TransformBounds(new(0, 0, part.ActualWidth, part.ActualHeight)) is var place ? place.X + place.Width / 2 : 0;
            if (toggle is not null) Expect(Math.Abs(Middle(toggle) - 30) < 1 && Math.Abs(Middle(icon) - 30) < 1.5, $"the button is over the icons, open: {open} ({Middle(toggle):0.#}, {Middle(icon):0.#})");
            Expect(Navigation().IsPaneOpen == open, open ? "another click opens the sidebar again" : "a click makes the sidebar small");
        }
        Expect(new[] { "titlebar.status", "titlebar.sync", "titlebar.shortcuts", "titlebar.search" }.All(id => Find(id) is FrameworkElement { ActualWidth: > 0 } part && Below(bar).Contains(part)), "the status, the sync and the shortcuts are beside the search");

        void Apart(string when)
        {
            double commands = Left("BarCommands"), page = Navigation().IsPaneOpen ? Navigation().OpenPaneLength : 144;
            Expect(commands >= page + 48, $"{when}: the sidebar ends at {page:0}, the commands start at {commands:0}");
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
        foreach (double width in new[] { 900, 700 })
        {
            view.Width = width;
            view.UpdateLayout();
            await Settled();
            await Settled();
            Expect(!Navigation().IsPaneOpen && Titles() == 0, $"at {width}: the closed sidebar has no titles");
            Expect(view.Portrait.Visibility == Visibility.Collapsed, $"at {width}: the closed sidebar has no portrait");
            Navigation().IsPaneOpen = true;
            await Settled();
            Expect(Titles() == 2, $"at {width}: the open sidebar has its titles");
            bool pushes = Navigation().DisplayMode == NavigationViewDisplayMode.Expanded;
            Expect(pushes == width > 832, $"at {width}: the open sidebar {(pushes ? "moves" : "covers")} the page");
            Expect(pushes || ((SolidColorBrush)Navigation().Resources["NavigationViewDefaultPaneBackground"]).Color.A == 255, $"at {width}: the page shows through the open sidebar");
            Navigation().IsPaneOpen = false;
            await Settled();
        }
        view.Width = 1300;
        view.UpdateLayout();
        await Settled();
        await Settled();
        var grip = (FrameworkElement)Find("nav.grip")!;
        foreach (var (wanted, window, width) in new[] { (420d, 1300d, 420d), (900, 1300, 480), (420, 1300, 420), (420, 900, 340), (420, 1300, 420), (100, 1300, 272) })
        {
            if (view.Width != window)
            {
                view.Width = window;
                view.UpdateLayout();
                await Settled();
                await Settled();
                Navigation().IsPaneOpen = true;
            }
            else view.ResizeSidebar(wanted);
            await Settled(); // the grip follows a pane that opens one turn later
            view.UpdateLayout();
            double edge = grip.TransformToVisual(view).TransformPoint(default).X;
            Expect(Navigation().OpenPaneLength == width && grip.Visibility == Visibility.Visible && Math.Abs(edge - width) < 1,
                $"at {window}, a sidebar of {wanted} is {width} wide with the grip on its edge ({Navigation().OpenPaneLength:0.#}, {grip.Visibility} at {edge:0.#})");
            Apart($"with a sidebar of {width}");
        }
        // A wide sidebar while the window goes to the size where it is over the page, and back.
        view.ResizeSidebar(420);
        foreach (var (window, width) in new[] { (900d, 340d), (700, 272), (1300, 420), (700, 272), (1300, 420) })
        {
            view.Width = window;
            view.UpdateLayout();
            await Settled();
            await Settled();
            Expect(Navigation().OpenPaneLength == width, $"at {window}, the wide sidebar is {width} ({Navigation().OpenPaneLength:0.#})");
            Expect(window > 832 || grip.Visibility == Visibility.Collapsed, $"at {window}, the sidebar over the page has no grip");
        }
        view.ResizeSidebar(272);
        Navigation().IsPaneOpen = false;
        await Settled();
        Expect(grip.Visibility == Visibility.Collapsed, "a closed sidebar has no grip");
        Navigation().IsPaneOpen = true;
        await Settled();

        int Titles() => new[] { "nav.section[0]", "nav.section[1]" }.Count(id => Find(id) is UIElement { Visibility: Visibility.Visible, Opacity: 1 });

        view.Width = size.Width;
        Expect(ReferenceEquals(course, Find("nav.item[3]")), "a course keeps its row when it goes and comes back, and when the colours change");

        await Click("nav.item[3]");
        foreach (double width in new[] { 900, 700, 560 })
        {
            view.Width = width;
            view.UpdateLayout();
            await Settled();
            await Settled();
            await Press("titlebar.search");
            await Settled();
            Apart($"at {width}, with the search of a course open");
            double field = ((FrameworkElement)view.FindName("SearchBox")).ActualWidth;
            Expect(field is >= 120 and <= 320, $"at {width}: the search has room for some words ({field:0})");
            ((Control)view.FindName("SettingsButton")).Focus(FocusState.Programmatic);
            await Settled();
            Expect(((UIElement)view.FindName("Commands")).Visibility == Visibility.Visible, $"at {width}: the commands of the course are there when the search closes");
        }
        view.Width = size.Width;
        view.UpdateLayout();
        await Settled();

        await Click("nav.item[0]");
        Expect(Title() == home, "Home opens again");
        foreach (bool can in new[] { true, false, true })
        {
            Change(Model.Watchlist, watchlist => watchlist["canAddLessons"] = can);
            session.Published(EngineEventKind.Recordings);
            await Settled();
            Expect(Find("home.toWatch.add") is not null == can, $"the button that adds a lesson is in Home only while one can be added: {can}");
        }
        foreach (var (key, json) in before) documents[key] = json;
        session.Published(EngineEventKind.Recordings);
        while (((TitleBar)view.FindName("Bar")).IsBackButtonEnabled) session.Back();
        if (_failures.Count > 0) throw new InvalidOperationException("The main window does not do this:\n" + string.Join('\n', _failures));
    }

    /// <summary>The last thing that was checked: an error of WinUI that closes the app does not say where it was.</summary>
    internal static string? Last { get; set; }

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

    private string Title() => AutomationProperties.GetName((DependencyObject)((ContentControl)view.FindName("PageHost")).Content);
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
