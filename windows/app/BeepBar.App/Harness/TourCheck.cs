using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>Opens the guided tour over a board, and with --check-preview goes through it as the user does.</summary>
internal sealed class TourCheck
{
    private readonly List<string> _failures = [];
    private readonly List<bool> _demos = [];
    private int _opened, _taskbars;
    private bool _isCalm = true;
    private readonly TaskCompletionSource _demoOver = new();

    public TourHost Host { get; }

    public TourCheck(ParityContext context, Action<bool> demo)
    {
        using var json = new StreamReader(typeof(TourCheck).Assembly.GetManifestResourceStream("BeepBar.Harness.Tour.json")!);
        context.Documents[(Model.Tour, 0)] = json.ReadToEnd();
        Host = new TourHost
        {
            Read = () => context.Engine.Read<TourModel>(0, out var tour) == Status.Ok ? tour : null, Opened = () => _opened++, Demo = on => { demo(on); _demos.Add(on); if (!on) _demoOver.TrySetResult(); }, OpenTaskbar = () => _taskbars++,
            Ui = new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()), Time = context.Time, IsCalm = () => _isCalm,
        };
    }

    public async Task ShowAsync(ShellView view, int step)
    {
        if (!view.TryStartTour()) throw new InvalidOperationException("The tour does not open.");
        for (int i = 0; i < step; i++) { await Quiet(view); Click(view, "tour.next"); }
        await Quiet(view);
    }

    public async Task RunAsync(ShellView view, ShellSession session, SettingsSession settings)
    {
        var course = ShellPage.Course(101);
        session.Go(course);
        await Quiet(view);
        var pages = new List<ShellPageKind>();
        var window = (view.Width, view.Height); // given back as it was: by itself the view would be as wide as its content
        Expect(view.TryStartTour() && !view.TryStartTour(), "it opens, and only once");
        for (int step = 0; step < 10; step++)
        {
            await Quiet(view);
            pages.Add(session.Page.Kind);
            Expect(Focused(view) == "tour.next", $"step {step}: the keyboard is on the card, not on «{Focused(view)}»");
            var card = Find(view, "tour.card")!;
            Expect(Peers(view).Any(peer => peer.GetAutomationId() == "tour.card" && peer.IsDialog() && peer.GetName().Length > 0), $"step {step}: the card is a dialog with a name");
            bool isTried = step is 1 or 2; // the look and the agents can be used during the tour
            if (isTried) Expect(settings.Tab == (step == 1 ? SettingsTab.Look : SettingsTab.Agents), $"step {step}: the settings are on their tab, not on {settings.Tab}");
            Expect(isTried || Peers(view).Count == 1, $"step {step}: the screen reader finds only the card");
            var place = card.TransformToVisual(view).TransformBounds(new(0, 0, card.ActualWidth, card.ActualHeight));
            Expect(place.X >= 0 && place.Y >= 0 && place.Right <= view.ActualWidth && place.Bottom <= view.ActualHeight, $"step {step}: the card is in the window");
            if (Find(view, "tour") is TourOverlay { Hole: { } hole } overlay)
            {
                var middle = overlay.TransformToVisual(null).TransformPoint(new(hole.X + hole.Width / 2, hole.Y + hole.Height / 2));
                var hit = VisualTreeHelper.FindElementsInHostCoordinates(middle, view).FirstOrDefault();
                Expect(hit is not null && isTried != (hit == overlay || Look.Below(overlay).Contains(hit)), $"step {step}: a click in the cut-out reaches the page only where the user may try something");
            }
            foreach (var (width, height) in new[] { (900.0, 620.0), (640.0, 480.0), window })
            {
                (view.Width, view.Height) = (width, height);
                await Quiet(view);
                string? away = await AdriftAsync(view);
                Expect(away is null, $"step {step}, {width} x {height}: «{away}» is not where the tour points");
            }
            if (step == 3)
            {
                view.Height = 180; // lower than the card, as the smallest window with a large text
                await Quiet(view);
                Expect(card.TransformToVisual(view).TransformPoint(new(0, card.ActualHeight)).Y <= 180, "the card is never higher than the window");
                view.Height = window.Height;
                await Quiet(view);
            }
            ((Control)view.FindName("SearchButton")).Focus(FocusState.Keyboard);
            await Quiet(view);
            Expect(Focused(view) != "titlebar.search", $"step {step}: the keyboard does not reach what is behind");
            Find(view, "tour.next")!.Focus(FocusState.Programmatic);
            if (step == 2)
            {
                var allow = (ToggleSwitch)Find(view, "settings.agents")!;
                Expect(!allow.IsOn && Find(view, "settings.agents.setup") is { Visibility: Visibility.Visible }, "the tour does not allow agents by itself");
                Find(view, "settings.agents.setup")!.Focus(FocusState.Keyboard);
                await Quiet(view);
                Expect(Focused(view) == "settings.agents.setup", "the button of the agents can be reached");
                Click(view, "tour.back");
                await Quiet(view);
                Expect(settings.Tab == SettingsTab.Look, "back is on the look");
                Click(view, "tour.next");
                await Quiet(view);
                Expect(settings.Tab == SettingsTab.Agents, "and forward on the agents again");
            }
            if (step == 1)
            {
                var tile = (GridViewItem)Find(view, "settings.palette[3]")!;
                tile.Focus(FocusState.Keyboard);
                await Quiet(view);
                Expect(Focused(view) == "settings.palette[3]", "the palettes can be reached");
                view.Height = 480; // the page fits in the window of the board
                await Quiet(view);
                var scroller = Look.Below((DependencyObject)view.FindName("PageHost")).OfType<ScrollViewer>().First(at => at.ScrollableHeight > 0);
                foreach (double offset in new[] { scroller.ScrollableHeight / 2, scroller.ScrollableHeight, 0 })
                {
                    var moved = new TaskCompletionSource();
                    void OnMoved(object? sender, ScrollViewerViewChangedEventArgs e) { if (!e.IsIntermediate) moved.TrySetResult(); }
                    scroller.ViewChanged += OnMoved;
                    scroller.ChangeView(null, offset, null, disableAnimation: true);
                    try { await moved.Task.WaitAsync(TimeSpan.FromSeconds(5)); }
                    catch (TimeoutException) { throw new TimeoutException($"The page does not scroll to {offset} of {scroller.ScrollableHeight}: it is at {scroller.VerticalOffset}."); }
                    scroller.ViewChanged -= OnMoved;
                    await Quiet(view);
                    string? away = await AdriftAsync(view);
                    Expect(away is null, $"scrolled to {offset}: «{away}» is not where the tour points");
                }
                view.Height = window.Height;
                await Quiet(view);
                settings.SetPalette(Palette.Nebbia);
                await Quiet(view);
                Expect(settings.Shown!.Options.Palette == Palette.Nebbia && Find(view, "tour.card") is not null, "a palette can be chosen, and the tour goes on");
                settings.SetPalette(default);
                await Quiet(view);
                Find(view, "tour.next")!.Focus(FocusState.Programmatic);
            }
            if (step == 9)
            {
                Click(view, "tour.taskbar");
                await Quiet(view);
                Expect(_taskbars == 1 && Find(view, "tour.card") is not null, "the taskbar settings open, and the tour stays");
            }
            Click(view, "tour.next");
        }
        await Quiet(view);
        Expect(pages.SequenceEqual([ShellPageKind.Home, ShellPageKind.Settings, ShellPageKind.Settings, ShellPageKind.Home, ShellPageKind.Home, ShellPageKind.Course, ShellPageKind.Course, ShellPageKind.Course, ShellPageKind.News, ShellPageKind.Home]), $"every step has its page: {string.Join(' ', pages)}");
        Expect(Find(view, "tour") is null && !view.IsDialogOpen, "at the end it is gone");
        Expect(session.Page == course && settings.Tab == SettingsTab.General, "the user is back on their page, with the settings as they were");
        Expect(_opened == 1, "it says that it opened");

        // With its script, as long as the longest one: the palette that it shows and takes back.
        _isCalm = false;
        view.TryStartTour();
        await Quiet(view);
        Click(view, "tour.next"); // the look is the first step
        await _demoOver.Task.WaitAsync(TimeSpan.FromSeconds(10));
        await Quiet(view);
        Expect(_demos.SequenceEqual([true, false]) && settings.Shown!.Options.Palette == default, "the script shows another palette, and does not choose it");
        Expect(Find(view, "tour.tag[1]") is { Opacity: 1, Visibility: Visibility.Visible }, "the labels have come");
        (view.FindName("SettingsButton") as Control)!.Focus(FocusState.Programmatic);
        view.EndTour(back: true);
        await Quiet(view);
        _isCalm = true;

        view.TryStartTour();
        await Quiet(view);
        session.Go(ShellPage.Home); // from the panel, for example
        session.Go(new(ShellPageKind.Watchlist));
        await Quiet(view);
        Expect(Find(view, "tour") is null && session.Page.Kind == ShellPageKind.Watchlist, "a page that is asked for ends the tour, and stays");
        session.Go(ShellPage.Home);
        await Quiet(view);
        if (_failures.Count > 0) throw new InvalidOperationException("The tour does not do this:\n" + string.Join('\n', _failures));
    }

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }

    /// <summary>What the tour does not follow. It follows one turn after the page, and on a slow computer the page still moves for some turns.</summary>
    private static async Task<string?> AdriftAsync(ShellView view)
    {
        string? away = null;
        for (int turn = 0; turn < 8 && (away = ((TourOverlay)Find(view, "tour")!).Adrift()) is not null; turn++) await Quiet(view);
        return away;
    }

    /// <summary>After everything that is waiting for the UI thread, and the layout that follows it.</summary>
    private static async Task Quiet(ShellView view)
    {
        for (int i = 0; i < 4; i++)
        {
            view.UpdateLayout();
            var done = new TaskCompletionSource();
            view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, done.SetResult);
            await done.Task;
        }
    }

    private static IList<AutomationPeer> Peers(ShellView view) => FrameworkElementAutomationPeer.CreatePeerForElement(view).GetChildren() ?? [];

    private static string Focused(ShellView view) => FocusManager.GetFocusedElement(view.XamlRoot) is DependencyObject at ? AutomationProperties.GetAutomationId(at) : "";

    private static FrameworkElement? Find(ShellView view, string id) => Look.Below(view).OfType<FrameworkElement>().FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);

    private static void Click(ShellView view, string id) => ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(Find(view, id)!).GetPattern(PatternInterface.Invoke)).Invoke();
}
