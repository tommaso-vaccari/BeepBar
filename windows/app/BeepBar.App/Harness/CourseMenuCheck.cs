using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>
/// Opens the menus of the courses in the real window and answers their questions, as the keyboard and Narrator do. Runs
/// before the capture of a board with --check-preview and leaves the window as it was.
/// </summary>
internal sealed class CourseMenuCheck(ShellView view, ShellSession session, CourseMenuSession menus, ParityContext context, List<(string Path, bool Open)> opened)
{
    private readonly List<string> _failures = [];
    private readonly List<string> _commands = [];

    public async Task RunAsync()
    {
        var before = new Dictionary<(int Model, long Argument), string>(context.Documents);
        context.Folders = (name, arguments) => { if (name != "CourseShowFiles") _commands.Add($"{name}({string.Join(", ", arguments)})"); return Status.Ok; };

        var row = Row("Numerical Analysis for Machine Learning");
        var items = await MenuOf(row);
        Expect(items.Count == 9 && items.Where(item => item is not HuePicker).Count(item => !item.IsEnabled) == 1, "a course at rest offers everything: only the title of the colours is not a command");
        var colours = items.OfType<HuePicker>().Single();
        Expect(AutomationProperties.GetName(colours) == "Colore di NAML: Viola", $"the colour is said, not «{AutomationProperties.GetName(colours)}»");
        colours.Move(4);
        Expect(AutomationProperties.GetName(colours) == "Colore di NAML: Arancio", "the arrows say the colour they are on");
        await Click(colours);
        Expect(_commands[^1] == "CourseSetColor(101, 4)", $"the colour under the keyboard is taken, not {_commands[^1]}");

        await Click((await MenuOf(row))[2]);
        Expect(_commands[^1] == "EngineSyncStart(1, 101)", $"one course is synced, not {_commands[^1]}");
        await Click((await MenuOf(row))[1]);
        Expect(opened.Count == 1 && opened[0].Path.EndsWith("NAML", StringComparison.Ordinal), "its folder is shown");
        opened.Clear();

        // «Non sincronizzare più NAML?»
        await Opened(() => _ = ClickLast(row));
        Expect(Focused() is Button { Name: "PrimaryButton" }, $"the question has its answer under Enter, not {Focused()}");
        Change(Model.Tray, tray => tray["canStop"] = true);
        Expect(Button("PrimaryButton") is { IsEnabled: false }, "a sync that starts holds the answer back");
        Change(Model.Tray, tray => tray["canStop"] = false);
        await Closed(() => _ = Click(Button("PrimaryButton")!));
        Expect(_commands[^1] == "CourseSetEnabled(101, False)", $"the course stops, not {_commands[^1]}");

        // A course that is not synced is turned on by its row too.
        int sent = _commands.Count;
        await Opened(() => _ = Click(Row("Fisica Tecnica")));
        await Closed(() => _ = Click(Button("CloseButton")!));
        Expect(_commands.Count == sent, "«Annulla» changes nothing");
        await Opened(() => _ = Click(Row("Fisica Tecnica")));
        await Closed(() => _ = Click(Button("PrimaryButton")!));
        Expect(_commands.TakeLast(2).SequenceEqual(["CourseSetEnabled(105, True)", "EngineSyncStart(0, 0)"]), "the course is turned on and its files arrive");
        Expect((await MenuOf(Row("Fisica Tecnica"))).Count == 2, "it has its own menu");
        await Hide();

        // «Rinomina la cartella di NAML»
        await Opened(() => view.RenameFolder(101));
        Expect(Focused() is TextBox { Text: "NAML", SelectionLength: 4 }, $"the name can be written at once, not {Focused()}");
        var name = (TextBox)Focused()!;
        name.Text = "Analisi";
        await Later();
        await Click(Button("PrimaryButton")!);
        Expect(_commands[^1] == "CourseRenameFolder(101, Analisi)" && view.IsDialogOpen, $"the question stays until the folder has moved, not {_commands[^1]}");
        Change(Model.Courses, courses => courses["renamingCourseId"] = 101);
        Expect(name.IsReadOnly && ReferenceEquals(Focused(), name), $"the keyboard stays while the folder moves, not {Focused()}");
        Change(Model.Courses, courses => (courses["renamingCourseId"], courses["renameErrors"]) = (null, JsonNode.Parse("""[{"courseId": 101, "message": "Esiste già."}]""")));
        Expect(Dialog().OfType<InfoBar>().Any(bar => bar is { IsOpen: true, Message: "Esiste già." }) && name.Text == "Analisi", "a failure is under the name that caused it");
        await Closed(() => Change(Model.Courses, courses => (courses["renameErrors"], courses["courses"]![0]!["folder"]) = (new JsonArray(), "Analisi")));
        Expect(menus.Renaming is null, "a folder that has moved closes the question");

        foreach (var (key, json) in before) context.Documents[key] = json;
        menus.Published(EngineEventKind.Courses);
        session.Published(EngineEventKind.Courses);
        context.Folders = null;
        if (_failures.Count > 0) throw new InvalidOperationException("The menu of a course does not do this:\n" + string.Join('\n', _failures));
    }

    // ----- Small steps -----

    private async Task<List<MenuFlyoutItem>> MenuOf(NavigationViewItem row)
    {
        await Hide();
        var menu = (MenuFlyout)row.ContextFlyout;
        var shown = new TaskCompletionSource();
        void Shown(object? sender, object e) => shown.TrySetResult();
        menu.Opened += Shown;
        menu.ShowAt(row);
        await shown.Task.WaitAsync(TimeSpan.FromSeconds(5));
        menu.Opened -= Shown;
        return [.. menu.Items.OfType<MenuFlyoutItem>()];
    }

    private async Task Hide()
    {
        foreach (var popup in VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot)) if (popup.Child is MenuFlyoutPresenter) popup.IsOpen = false;
        await Later();
    }

    private async Task ClickLast(NavigationViewItem row) => await Click((await MenuOf(row))[^1]);

    private NavigationViewItem Row(string name) => ((NavigationView)view.FindName("Navigation")).MenuItems.OfType<NavigationViewItem>().Single(item => AutomationProperties.GetName(item) == name);

    private Task Opened(Action open)
    {
        var shown = new TaskCompletionSource();
        view.SheetOpened = () => shown.TrySetResult();
        open();
        return Within(shown.Task, "no question opened");
    }

    /// <summary>What went wrong before is why it does not come.</summary>
    private async Task Within(Task task, string what)
    {
        try { await task.WaitAsync(TimeSpan.FromSeconds(5)); }
        catch (TimeoutException) { throw new InvalidOperationException(string.Join('\n', [.. _failures, $"{what} after {_commands[^1]}"])); }
    }

    private Task Closed(Action close)
    {
        var gone = new TaskCompletionSource();
        view.SheetClosed = () => gone.TrySetResult();
        close();
        return Within(gone.Task, "the question did not close");
    }

    private Task Later()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }

    private void Change(int model, Action<JsonNode> change)
    {
        var document = JsonNode.Parse(context.Documents[(model, 0)])!;
        change(document);
        context.Documents[(model, 0)] = document.ToJsonString();
        menus.Published(EngineEventKind.Courses);
        view.UpdateLayout();
    }

    /// <summary>As Narrator does it. XAML delivers the click later.</summary>
    private async Task Click(Control control)
    {
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(control);
        if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider click) click.Invoke();
        else if (peer.GetPattern(PatternInterface.SelectionItem) is ISelectionItemProvider row) row.Select(); // all that a row of the navigation has
        else _failures.Add($"{control} has no click");
        await Later();
    }

    private IEnumerable<DependencyObject> Dialog() => Look.Below(view).OfType<ContentDialog>().SelectMany(Look.Below);
    private Button? Button(string name) => Dialog().OfType<Button>().FirstOrDefault(button => button.Name == name);
    private object? Focused() => FocusManager.GetFocusedElement(view.XamlRoot);

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }
}
