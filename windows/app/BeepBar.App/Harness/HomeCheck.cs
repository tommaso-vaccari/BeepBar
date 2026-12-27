using System.Diagnostics;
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

        await Leads("home.course.open[1]", ShellPage.Course(102));
        await Leads("home.course.play[0]", ShellPage.Lesson("l101-15", 101));
        await Leads("home.toWatch.row[2]", ShellPage.Lesson("l104-16", 104));
        await Leads("home.newFiles.banner", new(ShellPageKind.News));
        if (Find("home.newFiles.all") is not null) await Leads("home.newFiles.all", new(ShellPageKind.News));

        await Press("home.course.attendance[0]");
        Expect(Find("home.toast") is FrameworkElement { Visibility: Visibility.Visible }, "«In aula» says what it did");
        await Press("home.toast.button");
        Expect(Find("home.toast") is not FrameworkElement { Visibility: Visibility.Visible }, "the message goes when the lesson is taken back");

        foreach (var other in Enum.GetValues<HomeLayout>().Where(other => other != layout).Append(layout))
        {
            Page().SetLayout(other);
            Expect(Find("home.course.open[3]") is not null, $"{other}: every course is there");
            Expect(Find("home.course.play[3]") is not null, $"{other}: every course has its next lesson");
            Expect(Find("home.hero") is not null == (other == HomeLayout.Rows), $"{other}: only the rows have a lesson on top");
            var card = (FrameworkElement)Find("home.course.open[0]")!;
            Expect(card.ActualWidth > 100 && card.ActualHeight > 60, $"{other}: a card is {card.ActualWidth:0} × {card.ActualHeight:0}");
            var home = Page();
            (home.Width, home.Height) = (600, 300); // what a small window at 200 % leaves
            foreach (var (place, id) in new[] { ("home.pane[1]", "home.toWatch"), ("home.pane[2]", "home.newFiles") })
            {
                var pane = (FrameworkElement)Find(place)!;
                double left = pane.TransformToVisual(home).TransformPoint(new(0, 0)).X;
                Expect(left >= 0 && left + pane.ActualWidth <= home.ActualWidth, $"{other}: {id} is inside a small window");
                Expect(((FrameworkElement)Find($"{id}.row[4]")!).TransformToVisual(pane).TransformPoint(new(0, 0)).Y < pane.ActualHeight, $"{other}: in a small window the page scrolls, not {id}");
            }
            (home.Width, home.Height) = (double.NaN, double.NaN);
        }

        await new PictureCheck(view, context, Expect).RunAsync(() => Find("home.course.open[0]") is { } open && Below(VisualTreeHelper.GetParent(open)).OfType<Image>().Any(tile => PictureCheck.Shows(tile)
            && ((Panel)VisualTreeHelper.GetParent(tile)).Children.OfType<TextBlock>().All(label => label.Visibility == Visibility.Collapsed)), "WinHome.picture.png");

        var (first, file) = (Find("home.course.open[0]"), Find("home.newFiles.row[0]"));
        session.Published(EngineEventKind.Courses);
        Expect(ReferenceEquals(first, Find("home.course.open[0]")), "an event without news draws nothing");
        ((Control)first!).Focus(FocusState.Keyboard);
        Change(home => home["cards"]![0]!["toWatch"] = 9);
        Expect(!ReferenceEquals(first, Find("home.course.open[0]")) && ReferenceEquals(file, Find("home.newFiles.row[0]")), "only the pane that changed is drawn again");
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find("home.course.open[0]")), "the card keeps the keyboard when it is drawn again");
        ((Control)Find("home.newFiles.row[0]")!).Focus(FocusState.Keyboard);
        Change(home =>
        {
            var newer = home["fileRows"]![1]!.DeepClone();
            newer["file"]!["id"] = "newer";
            home["fileRows"]!.AsArray().Insert(0, newer);
        });
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find("home.newFiles.row[1]")), "the keyboard stays on its file when a newer one arrives");

        Change(home => home["cards"] = new JsonArray([.. Enumerable.Range(0, 30).Select(i => Course(home["cards"]![i % 4]!.DeepClone(), i))]));
        Expect(Find("home.course.open[29]") is not null, "thirty courses are all there");
        Change(home => (home["cards"], home["lessonRows"], home["fileRows"], home["toResolve"], home["newFilesTotal"]) = (new JsonArray(), new JsonArray(), new JsonArray(), 0, 0));
        Expect(Find("home.course.open[0]") is null && Find("home.toWatch.row[0]") is null && Find("home.newFiles.banner") is null, "an empty page has no rows");

        context.Documents[Home] = before;
        session.Published(EngineEventKind.Courses);
        var times = new List<double>();
        for (int i = 0; i < 5; i++)
        {
            shell.Go(new(ShellPageKind.Settings));
            view.UpdateLayout();
            long started = Stopwatch.GetTimestamp();
            shell.Go(ShellPage.Home);
            view.UpdateLayout();
            times.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
        }
        Console.Error.WriteLine($"Home {layout}: made in {string.Join(", ", times.Select(time => time.ToString("0")))} ms");
        ((Control)Find("home.newFiles.banner")!).Focus(FocusState.Programmatic);
        if (_failures.Count > 0) throw new InvalidOperationException("The page «Home» does not do this:\n" + string.Join('\n', _failures));

        async Task Leads(string id, ShellPage where)
        {
            page = null;
            await Press(id);
            Expect(page == where, $"{id} leads to {where}, not to {page}");
            shell.Go(ShellPage.Home);
        }

        async Task Press(string id)
        {
            if (Find(id) is not Button button) { Expect(false, $"{id} is a button"); return; }
            var clicked = new TaskCompletionSource();
            button.Click += (_, _) => clicked.TrySetResult();
            ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(button).GetPattern(PatternInterface.Invoke)).Invoke();
            await clicked.Task.WaitAsync(TimeSpan.FromSeconds(5));
        }
    }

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
