using System.Diagnostics;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>Clicks around the real page «Home» in every layout. Runs before the capture of a board with --check-preview and leaves the page as it was.</summary>
internal sealed class HomeCheck(FrameworkElement view, ShellSession shell, HomeSession session, ParityContext context, HomeLayout layout)
{
    private static readonly (int, long) Home = (Model.Home, 0);
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        string before = context.Documents[Home];
        ShellPage? page = null;
        shell.Changed += content => page = content.Page;

        (string Id, ShellPage? Where)[] clicks = layout switch
        {
            HomeLayout.Week => [("home.go", Next(3)), ("home.week.slot[0]", First())],
            HomeLayout.Mosaic => [("home.mosaic.tile[1]", ShellPage.Course(102)), ("home.course.play[0]", Next(0))],
            HomeLayout.Semester => [("home.go", Next(3)), ("home.semester.course[1]", ShellPage.Course(102)), ("home.semester.box[0]", First())],
            _ => [("home.course.open[1]", ShellPage.Course(102)), ("home.course.play[0]", Next(0))],
        };
        foreach (var (id, where) in clicks) await Leads(id, where);
        if (Row(2) is { } row) await Leads("home.toWatch.row[2]", row);
        if (Find("home.toWatch.all") is not null) await Leads("home.toWatch.all", new(ShellPageKind.Watchlist));
        await Leads("home.newFiles.banner", new(ShellPageKind.News));
        if (Find("home.newFiles.all") is not null) await Leads("home.newFiles.all", new(ShellPageKind.News));

        string? ticked = null;
        context.Folders = (name, arguments) => { if (name == "RecordingsSetDone") ticked = (string)arguments[0]!; return Status.Ok; };
        if (layout is HomeLayout.Column or HomeLayout.Mosaic) await Press("home.course.attendance[0]");
        else await Press("home.toWatch.check[0]");
        context.Folders = null;
        // The message comes with the outcome, not with the click (#918).
        HomeFixtures.Ticked(context.Documents, ticked ?? "");
        session.Published(EngineEventKind.Recordings);
        context.Documents[Home] = before;
        session.Published(EngineEventKind.Recordings); // the page has the ticked lesson: without this the next event has news
        Expect(Find("home.toast") is FrameworkElement { Visibility: Visibility.Visible }, "«In aula» says what it did");
        await Press("home.toast.button");
        Expect(Find("home.toast") is not FrameworkElement { Visibility: Visibility.Visible }, "the message goes when the lesson is taken back");

        await SwitchAsync();
        if (layout == HomeLayout.Column) await FilesAsync();
        if (layout == HomeLayout.Mosaic)
        {
            var mark = (Button)Find("home.course.attendance[0]")!;
            Expect(!mark.IsHitTestVisible && mark.Opacity == 0, "a tap does not find «In aula» where it is not seen");
            await FocusAsync((Control)Find("home.mosaic.tile[0]")!, FocusState.Keyboard);
            Expect(mark.IsHitTestVisible && mark.Opacity == 1, "the keyboard shows «In aula»");
            await FocusAsync((Control)Find("home.newFiles.row[0]")!, FocusState.Programmatic);
        }
        foreach (var other in Enum.GetValues<HomeLayout>().Where(other => other != layout).Append(layout))
        {
            Page().SetLayout(other);
            foreach (string id in other switch
            {
                HomeLayout.Week => ["home.week.slot[0]", "home.go"],
                HomeLayout.Mosaic => ["home.mosaic.tile[3]", "home.course.play[3]"],
                HomeLayout.Semester => ["home.semester.box[0]", "home.semester.course[3]", "home.go"],
                _ => new[] { "home.course.open[3]", "home.course.play[3]" },
            }) Expect(Find(id) is not null, $"{other}: {id} is there");
            var unnamed = Below(Page()).OfType<ButtonBase>().Where(button => button is not RepeatButton) // of a scroll bar
                .Where(button => FrameworkElementAutomationPeer.CreatePeerForElement(button).GetName().Length == 0 || !button.IsTabStop).ToArray();
            Expect(unnamed.Length == 0, $"{other}: a screen reader and the keyboard reach everything, not {string.Join(", ", unnamed.Select(AutomationProperties.GetAutomationId))}");
            var pane = (FrameworkElement)Find("home.pane[0]")!;
            foreach (var button in Below(pane).OfType<ButtonBase>().Where(button => button is not RepeatButton && button.ActualWidth > 0))
            {
                double start = button.TransformToVisual(pane).TransformPoint(new(0, 0)).X;
                Expect(start >= 0 && start + button.ActualWidth <= pane.ActualWidth + 1, $"{other}: {AutomationProperties.GetAutomationId(button)} is inside its pane");
            }
            var home = Page();
            foreach (double height in new[] { 560d, 640, 705, 760 })
            {
                (home.Width, home.Height) = (1000, height);
                home.UpdateLayout();
                foreach (string place in new[] { "home.pane[1]", "home.pane[2]" })
                {
                    var list = Below(Find(place)!).OfType<ScrollViewer>().First(scroll => scroll.Content is StackPanel);
                    var cut = ((StackPanel)list.Content).Children.Cast<FrameworkElement>().FirstOrDefault(row => row.TransformToVisual(list).TransformPoint(new(0, 0)).Y is var top && top < list.ViewportHeight - 2 && top + row.ActualHeight > list.ViewportHeight + 1);
                    Expect(cut is null, $"{other}: at {height} no row of {place} is cut");
                }
            }
            (home.Width, home.Height) = (600, 300); // what a small window at 200 % leaves
            foreach (var (place, id) in new[] { ("home.pane[1]", "home.toWatch"), ("home.pane[2]", "home.newFiles") })
            {
                var part = (FrameworkElement)Find(place)!;
                double left = part.TransformToVisual(home).TransformPoint(new(0, 0)).X;
                Expect(left >= 0 && left + part.ActualWidth <= home.ActualWidth, $"{other}: {id} is inside a small window");
                Expect(Find($"{id}.row[4]") is not FrameworkElement fifth || fifth.TransformToVisual(part).TransformPoint(new(0, 0)).Y < part.ActualHeight, $"{other}: in a small window the page scrolls, not {id}");
            }
            (home.Width, home.Height) = (double.NaN, double.NaN);
        }

        if (layout == HomeLayout.Column)
            await new PictureCheck(view, context, Expect).RunAsync(() => Find("home.course.open[0]") is { } open && Below(VisualTreeHelper.GetParent(open)).OfType<Image>().Any(tile => PictureCheck.Shows(tile)
                && ((Panel)VisualTreeHelper.GetParent(tile)).Children.OfType<TextBlock>().All(label => label.Visibility == Visibility.Collapsed)), "WinHome.picture.png");

        string course = layout switch { HomeLayout.Week => "home.week.slot", HomeLayout.Mosaic => "home.mosaic.tile", HomeLayout.Semester => "home.semester.course", _ => "home.course.open" };
        var (first, file) = (Find($"{course}[0]"), Find("home.newFiles.row[0]"));
        session.Published(EngineEventKind.Courses);
        Expect(ReferenceEquals(first, Find($"{course}[0]")), "an event without news draws nothing");
        ((Control)first!).Focus(FocusState.Keyboard);
        Change(home =>
        {
            home["cards"]![0]!["toWatch"] = 9;
            foreach (var lesson in home["cards"]![0]!["lessons"]!.AsArray()) lesson!["title"] = "Altro"; // the week shows the lessons and not the card
        });
        Expect(!ReferenceEquals(first, Find($"{course}[0]")) && ReferenceEquals(file, Find("home.newFiles.row[0]")), "only the pane that changed is drawn again");
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find($"{course}[0]")), "the card keeps the keyboard when it is drawn again");
        ((Control)Find("home.newFiles.row[0]")!).Focus(FocusState.Keyboard);
        Change(home =>
        {
            var newer = home["fileRows"]![1]!.DeepClone();
            newer["file"]!["id"] = "newer";
            home["fileRows"]!.AsArray().Insert(0, newer);
        });
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find("home.newFiles.row[1]")), "the keyboard stays on its file when a newer one arrives");

        Change(home => home["cards"] = new JsonArray([.. Enumerable.Range(0, 30).Select(i => Course(home["cards"]![i % 4]!.DeepClone(), i))]));
        Expect(Find($"{course}[29]") is not null, "thirty courses are all there");
        Change(home => (home["cards"], home["lessonRows"], home["fileRows"], home["toResolve"], home["newFilesTotal"]) = (new JsonArray(), new JsonArray(), new JsonArray(), 0, 0));
        Expect(Find($"{course}[0]") is null && Find("home.toWatch.row[0]") is null && Find("home.newFiles.banner") is null, "an empty page has no rows");

        context.Documents[Home] = before;
        session.Published(EngineEventKind.Courses);
        Measure();
        var drawn = Find($"{course}[0]");
        var idle = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, idle.SetResult);
        await idle.Task;
        Expect(ReferenceEquals(drawn, Find($"{course}[0]")), "coming to the page draws it once");
        ((Control)Find("home.newFiles.banner")!).Focus(FocusState.Programmatic);
        if (_failures.Count > 0) throw new InvalidOperationException("The page «Home» does not do this:\n" + string.Join('\n', _failures));

        async Task Leads(string id, ShellPage? where)
        {
            page = null;
            await Press(id);
            Expect(page == where, $"{id} leads to {where}, not to {page}");
            shell.Go(ShellPage.Home);
        }

        async Task Press(string id)
        {
            if (Find(id) is CheckBox box)
            {
                var ticked = new TaskCompletionSource();
                box.Click += (_, _) => ticked.TrySetResult();
                ((IToggleProvider)FrameworkElementAutomationPeer.CreatePeerForElement(box).GetPattern(PatternInterface.Toggle)).Toggle();
                await ticked.Task.WaitAsync(TimeSpan.FromSeconds(5));
                return;
            }
            if (Find(id) is not Button button) { Expect(false, $"{id} is a button"); return; }
            var clicked = new TaskCompletionSource();
            button.Click += (_, _) => clicked.TrySetResult();
            ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(button).GetPattern(PatternInterface.Invoke)).Invoke();
            await clicked.Task.WaitAsync(TimeSpan.FromSeconds(5));
        }
    }

    /// <summary>The menu of a file, its name as a field, and where the keyboard is meanwhile (#978).</summary>
    private async Task FilesAsync()
    {
        const string row = "home.newFiles.row[0]", field = "home.files.rename";
        var about = (Model.Course, 101L);
        string before = context.Documents[about];
        var file = session.Page!.Files[0];
        var menu = new MenuFlyout();
        Page().Fill(menu, file);
        Expect(!CanRename(), "a file that the engine has not read cannot be renamed");
        HomeFixtures.Files(context.Documents);
        Page().Fill(menu, file);
        Expect(CanRename(), "the menu of a file that is read offers to rename it");

        await FocusAsync((Control)Find(row)!, FocusState.Keyboard);
        Page().Rename(file);
        view.UpdateLayout();
        var name = (TextBox)Find(field)!;
        var idle = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, idle.SetResult);
        await idle.Task; // the field selects when it is loaded
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), name), "the field takes the keyboard from the row");
        Expect(name.SelectedText == Path.GetFileNameWithoutExtension(file.Name), $"the name is selected without its extension, not «{name.SelectedText}»");
        name.Select(2, 0);
        Change(home => home["fileRows"]!.AsArray().RemoveAt(2));
        Expect(ReferenceEquals(name, Find(field)) && name.SelectionStart == 2, "news of the files do not touch a name that is being typed");
        session.CancelRename();
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find(row)), "the row has the keyboard again");
        Expect(session.Page!.Files.Count == Below(Find("home.pane[2]")!).OfType<Button>().Count(button => button.Tag is string tag && tag.StartsWith("file ", StringComparison.Ordinal)), "what arrived meanwhile is there");
        context.Documents[about] = before;

        bool CanRename() => menu.Items.OfType<MenuFlyoutItem>().Single(item => item.KeyboardAcceleratorTextOverride == "F2").IsEnabled;
    }

    /// <summary>What it takes to come to Home, and from one layout to the next.</summary>
    public Task MeasureAsync() { Measure(); return Task.CompletedTask; }

    private void Measure()
    {
        Report("made", () => { shell.Go(new(ShellPageKind.Settings)); view.UpdateLayout(); }, () => shell.Go(ShellPage.Home));
        foreach (var other in Enum.GetValues<HomeLayout>().Where(other => other != layout))
            Report($"to {other}", () => Page().SetLayout(layout), () => Page().SetLayout(other));
        Page().SetLayout(layout);

        void Report(string what, Action before, Action timed)
        {
            var times = new List<double>();
            for (int i = 0; i < 5; i++)
            {
                before();
                view.UpdateLayout();
                long started = Stopwatch.GetTimestamp();
                timed();
                view.UpdateLayout();
                times.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
            }
            Console.Error.WriteLine($"Home {layout}: {what} in {string.Join(", ", times.Select(time => time.ToString("0")))} ms");
        }
    }

    /// <summary>The four layouts beside the title.</summary>
    private async Task SwitchAsync()
    {
        var all = Enum.GetValues<HomeLayout>().Select(value => (Layout: value, Button: Below(Page()).OfType<ToggleButton>().Single(button => AutomationProperties.GetAutomationId(button) == $"home.layout[{(int)value}]"))).ToArray();
        Expect(all.All(item => item.Button.ActualWidth > 0 == (item.Layout == layout) && item.Button.IsChecked == (item.Layout == layout)), "at rest only the layout in use is seen");
        await FocusAsync(all[0].Button, FocusState.Keyboard);
        Expect(all.All(item => item.Button.ActualWidth == 24), $"the keyboard opens the four layouts, not {string.Join(", ", all.Select(item => item.Button.ActualWidth))} with the focus {all[0].Button.FocusState}");
        var next = all.First(item => item.Layout != layout);
        var clicked = new TaskCompletionSource();
        next.Button.Click += (_, _) => clicked.TrySetResult();
        ((IToggleProvider)FrameworkElementAutomationPeer.CreatePeerForElement(next.Button).GetPattern(PatternInterface.Toggle)).Toggle();
        await clicked.Task.WaitAsync(TimeSpan.FromSeconds(5));
        view.UpdateLayout();
        Expect(session.Layout == next.Layout && next.Button.IsChecked == true, $"the switch leads to {next.Layout}");
        next.Button.IsChecked = true;
        ((IToggleProvider)FrameworkElementAutomationPeer.CreatePeerForElement(all.Single(item => item.Layout == layout).Button).GetPattern(PatternInterface.Toggle)).Toggle();
        while (session.Layout != layout) await Task.Yield();
        await FocusAsync((Control)Find("home.newFiles.row[0]")!, FocusState.Programmatic);
        Expect(all.Count(item => item.Button.ActualWidth > 0) == 1, "without the keyboard the switch closes again");
    }

    /// <summary>The events of the focus come after it has moved.</summary>
    private async Task FocusAsync(Control control, FocusState state)
    {
        var focused = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously); // the shell hears of it after what is in it
        RoutedEventHandler heard = (_, e) => { if (ReferenceEquals(e.OriginalSource, control)) focused.TrySetResult(); };
        view.GotFocus += heard;
        control.Focus(state);
        await focused.Task.WaitAsync(TimeSpan.FromSeconds(5));
        view.GotFocus -= heard;
        view.UpdateLayout();
    }

    // ----- What the board says a click opens -----

    private ShellPage Next(int card)
    {
        var next = Document["cards"]![card]!;
        return ShellPage.Lesson((string)next["nextLessonId"]!, (long)next["courseId"]!);
    }

    private ShellPage? Row(int index) => session.Page?.Lessons is { } rows && rows.Count > index ? ShellPage.Lesson(rows[index].Id, rows[index].CourseId) : null;

    /// <summary>The first lesson of the week, or of the semester.</summary>
    private ShellPage? First() => session.Page switch
    {
        { Week: { } week } => week.Current.Days.SelectMany(day => day.Slots).First() is { Lesson: { } lesson } ? ShellPage.Lesson(lesson.Id, lesson.CourseId) : null,
        { Semester: { } semester } => semester.Weeks.SelectMany(week => week.Boxes).First() is { LessonId: { } id } box ? ShellPage.Lesson(id, box.CourseId) : null,
        _ => null,
    };

    private JsonNode Document => JsonNode.Parse(context.Documents[Home])!;

    private static JsonNode Course(JsonNode card, int id)
    {
        card["courseId"] = 1000 + id;
        return card;
    }

    private void Change(Action<JsonNode> change)
    {
        var home = JsonNode.Parse(context.Documents[Home])!;
        change(home);
        context.Documents[Home] = home.ToJsonString();
        session.Published(EngineEventKind.Courses);
    }

    private HomeView Page()
    {
        view.UpdateLayout();
        return Below(view).OfType<HomeView>().Single();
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
