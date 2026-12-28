using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>Uses the controls of the real page of a lecture, also over the whole screen, and plays the engine. Runs with --check-preview and leaves the page as it was.</summary>
internal sealed class LectureCheck(ShellView view, ShellSession shell, LectureSession session, ParityPlayer player, ParityContext context)
{
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        string before = context.Documents[(Model.Playback, 0)];
        var asked = new List<string>();
        context.Folders = (name, arguments) => { asked.Add($"{name} {string.Join(' ', arguments)}"); return Status.Ok; };
        await QueueAsync();
        var stage = Look.Below(view).OfType<LectureStage>().Single();
        Expect(Equals(FocusManagerElement(), stage), "the keyboard is on the video, where the space bar plays");
        Expect(Name("lecture.play") == "Pausa" && Text("lecture.title") == "Lezione 15 · Gradient descent and momentum", "the lecture plays by itself and the page says which it is");

        Press("lecture.play");
        Expect(Name("lecture.play") == "Riproduci" && !session.Clock.IsPlaying, "a click pauses");
        Press("lecture.forward");
        Expect(player.Position == 3581, $"ten seconds on: {player.Position}");
        var slider = (Slider)Find("lecture.position")!;
        ((IRangeValueProvider)FrameworkElementAutomationPeer.CreatePeerForElement(slider).GetPattern(PatternInterface.RangeValue)).SetValue(60);
        Expect(player.Position == 60 && AutomationProperties.GetItemStatus(slider) == "1:00 / 1:36:00", $"the slider seeks and says the time: {AutomationProperties.GetItemStatus(slider)}");
        Press("lecture.mute");
        Expect(player.IsMuted && Name("lecture.mute") == "Riattiva l’audio", "the sound goes off");
        Press("lecture.mute");

        asked.Clear();
        Press("lecture.done");
        Press("lecture.watchlist");
        Expect(asked.SequenceEqual(["RecordingsSetDone l101-15 True False", "RecordingsSetWatchlisted l101-15 101 False"]), $"the buttons ask the engine: {string.Join(", ", asked)}");
        var row = (ListViewItem)Find("lecture.next.row[0]")!;
        Expect(AutomationProperties.GetName(row) == "16 · Adam and adaptive methods, mar 3 nov, 1 h 37", $"a row says all it shows: {AutomationProperties.GetName(row)}");

        var file = (ListViewItem)Find("lecture.materials.row[0]")!;
        Expect(AutomationProperties.GetName(file) == "Lecture 15 - Gradient descent.pdf, Modificato da te, Slide · 3,1 MB" && Find("lecture.materials.row[2]") is ListViewItem, $"the files of the lesson are under it: {AutomationProperties.GetName(file)}");
        asked.Clear();
        Press("page.commandBar.button[0]");
        Press("page.commandBar.button[1]");
        Expect(asked.SequenceEqual(["RecordingsFindLink l101-15", "RecordingsFindLink l101-15"]) && Find("page.commandBar.button[1]") is AppBarButton { Label: "Copia il link" }, $"the page on Webex is looked for: {string.Join(", ", asked)}");

        view.FillPlaybackMenu();
        string[] menu = [.. view.LectureMenu.Items.OfType<MenuFlyoutItem>().Select(item => $"{item.Text}{(item.IsEnabled ? "" : " (no)")}")];
        Expect(menu.SequenceEqual(["Lezione 15 · Gradient descent and momentum · NAML (no)", "Riproduci", "Indietro di 10 secondi", "Avanti di 10 secondi", "Più veloce · ora 1,5×", "Più lenta",
            "Audio migliorato (no)", "Spento", "Voce livellata", "Segna come fatta", "Togli dalla watchlist", "Lezione successiva · L16", "Schermo intero", "Ingrandisci la slide", "Riduci la slide", "Apri su Webex", "Copia il link della lezione"]), $"the menu: {string.Join(", ", menu)}");
        Expect(view.LectureMenu.Items.OfType<RadioMenuFlyoutItem>().Single(item => item.IsChecked) is { Text: "Voce livellata" } on && AutomationProperties.GetName(on) == "Audio migliorato: Voce livellata", "the menu does not mark the audio that is on");

        // Over the whole screen, and on to the next lesson there.
        var window = AppWindow.GetFromWindowId(view.XamlRoot.ContentIslandEnvironment.AppWindowId);
        var frame = (OverlappedPresenter)window.Presenter;
        frame.Maximize();
        await QueueAsync();
        Press("lecture.full");
        await QueueAsync();
        Expect(window.Presenter.Kind == AppWindowPresenterKind.FullScreen && stage.Size == LectureSize.Full && Find("page.header") is null, "the video takes the whole screen");
        Expect(Equals(FocusManagerElement(), stage), "and keeps the keyboard");
        Expect(Find("player.exit") is Button && Find("player.done") is Button && Find("lecture.pip") is null, "with its own controls");
        Expect(Find("lecture.speed") is Button && Find("lecture.mute") is Button, "and those of the page that stay");
        Press("player.next.play");
        await QueueAsync();
        var next = Look.Below(view).OfType<LectureStage>().Single();
        Expect(shell.Page.LessonId == "l101-16" && next != stage && next.Size == LectureSize.Full && window.Presenter.Kind == AppWindowPresenterKind.FullScreen, "the next lesson keeps the whole screen");
        shell.Back();
        await QueueAsync();
        Press("player.exit");
        await QueueAsync();
        Expect(window.Presenter.Kind == AppWindowPresenterKind.Overlapped && Find("page.commandBar") is not null && Find("lecture.pip") is Button, "and the page comes back");
        Expect(window.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Maximized }, "in a window as large as it was");
        frame.Restore();
        await QueueAsync();
        Press("lecture.pip");
        await QueueAsync();
        Expect(window.Presenter.Kind == AppWindowPresenterKind.CompactOverlay && Find("lecture.restore") is Button, "the small window");
        shell.Go(ShellPage.Course(101));
        await QueueAsync();
        Expect(window.Presenter.Kind == AppWindowPresenterKind.Overlapped && Find("page.commandBar") is not null && !Look.Below(view).OfType<LectureStage>().Any(), "leaving the lecture gives the window back");
        shell.Back();
        await QueueAsync();

        // An agent opens another lesson while the menu of this one is open: its items would act on that one.
        view.LectureMenu.AreOpenCloseAnimationsEnabled = false;
        var opened = new TaskCompletionSource();
        view.LectureMenu.Opened += (_, _) => opened.TrySetResult();
        view.LectureMenu.ShowAt(view, new Windows.Foundation.Point(400, 98));
        await opened.Task;
        shell.Go(ShellPage.Lesson("l101-16", 101));
        await QueueAsync();
        Expect(shell.Page.LessonId == "l101-16" && !view.LectureMenu.IsOpen, "the menu of a lesson closes when another one opens");
        view.LectureMenu.Hide();
        shell.Back();
        await QueueAsync();

        // What goes wrong.
        Publish("stopped", "Webex non risponde.", null);
        Expect(Text("lecture.notice") == "Webex non risponde." && (Find("lecture.notice.action") as Button)?.Content as string == "Riprova", "a lecture that stopped can be tried again");
        Publish("browser", "Non si riproduce qui.", "https://politecnicomilano.webex.com/x");
        Expect((Find("lecture.notice.action") as Button)?.Content as string == "Apri nel browser" && Find("lecture.position") is Slider { IsEnabled: false }, "or opens in the browser");
        Publish("recovering", null, null);
        Expect(Look.Below(view).OfType<ProgressRing>().Any(ring => ring.IsActive) && Find("lecture.notice") is null, "a search is shown as one");
        context.Documents[(Model.Playback, 0)] = before;
        session.Published(EngineEventKind.Recordings);
        context.Folders = null;
        await QueueAsync();
        if (_failures.Count > 0) throw new InvalidOperationException(string.Join(Environment.NewLine, _failures));

        void Publish(string phase, string? problem, string? browser)
        {
            var model = JsonNode.Parse(before)!;
            var playback = model["playback"]!;
            (playback["phase"], playback["problem"], playback["browserUrl"], playback["streamUrl"]) = (phase, problem, browser, null);
            context.Documents[(Model.Playback, 0)] = model.ToJsonString();
            session.Published(EngineEventKind.Recordings);
            view.UpdateLayout();
        }
    }

    private object? FocusManagerElement() => Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(view.XamlRoot);
    private string Name(string id) => AutomationProperties.GetName(Find(id)!);
    private string? Text(string id) => (Find(id) as TextBlock)?.Text;

    private void Press(string id)
    {
        if (Find(id) is not Button button) { _failures.Add($"FAILED: no button {id}"); return; }
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(button).GetPattern(PatternInterface.Invoke)).Invoke();
        view.UpdateLayout();
    }

    private async Task QueueAsync()
    {
        // Twice: a click arrives through the queue too.
        for (int i = 0; i < 2; i++)
        {
            var done = new TaskCompletionSource();
            view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
            await done.Task;
            view.UpdateLayout();
        }
    }

    private DependencyObject? Find(string id) => Look.Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id && IsSeen(element));

    private static bool IsSeen(DependencyObject? element)
    {
        for (; element is not null; element = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(element)) if (element is UIElement { Visibility: Visibility.Collapsed }) return false;
        return true;
    }

    private void Expect(bool condition, string what)
    {
        if (!condition) _failures.Add($"FAILED: {what}");
    }
}
