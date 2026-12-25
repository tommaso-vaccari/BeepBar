using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>
/// Goes through «Organizza le cartelle» and «Cartelle dei moduli» as the keyboard and Narrator do. Runs before the capture
/// of a board with --check-preview and leaves the page as it was.
/// </summary>
internal sealed class OrganizeCheck(ShellView view, OrganizeSession organize, ModuleFoldersSession modules, ParityContext context)
{
    private readonly List<string> _failures = [];
    private readonly List<string> _commands = [];

    public async Task RunAsync()
    {
        context.Folders = (name, arguments) => { _commands.Add($"{name}({string.Join(", ", arguments)})"); return Status.Ok; };
        await OrganizeAsync();
        await ModulesAsync();
        context.Folders = null;
        if (_failures.Count > 0) throw new InvalidOperationException("The sheet does not do this:\n" + string.Join('\n', _failures));
    }

    private async Task OrganizeAsync()
    {
        var steps = new[] { "WinSheetOrganize", "WinOrganize2", "WinOrganize3", "WinOrganize4" };
        string before = context.Documents[(Model.Organize, 0)];
        Step(0);
        Change(Model.Organize, model => model["sheet"]!["isLoading"] = true); // as the engine opens it
        await Opened(() => organize.Open(101, restore: false));
        Change(Model.Organize, model => model["sheet"]!["isLoading"] = false);
        Expect(Focused() is RadioButton { IsChecked: true }, $"the sheet opens on the chosen layout, not on {Focused()}");
        await Click("page.commandBar.button[0]");
        Expect(_commands.Count == 1, "the page under the sheet does nothing");
        var week = (RadioButton)Find("organize.choice[1]")!;
        week.Focus(FocusState.Keyboard);
        week.IsChecked = true;
        await Later();
        Expect(ReferenceEquals(week, Find("organize.choice[1]")) && ReferenceEquals(Focused(), week), "another choice leaves the rows alone, or the arrow keys lose their place");
        await Click("dialog.sheet.button[1]");
        Expect(_commands[^1] == "OrganizePreview(2, True)", $"«Continua» asks for the chosen layout, not {_commands[^1]}");

        Step(1);
        Expect(Name(Focused()) == "Organizza", $"the preview has its answer under Enter, not «{Name(Focused())}»");
        Expect(Find("organize.tree[1]") is FrameworkElement { ActualHeight: > 100 }, "the preview shows the folders");
        Inside(1);
        var sheet = (Grid)Find("dialog.sheet")!;
        var (width, height) = (sheet.Width, sheet.MaxHeight);
        (sheet.Width, sheet.MaxHeight) = (380, 320); // what a small window at 200 % leaves
        Inside(1);
        (sheet.Width, sheet.MaxHeight) = (width, height);
        view.UpdateLayout();
        ((ToggleSwitch)Find("organize.moveEdited")!).IsOn = false;
        await Later();
        Expect(_commands[^1] == "OrganizePreview(1, False)", $"the switch makes the plan again, not {_commands[^1]}");
        await Click("dialog.sheet.button[2]");
        Expect(_commands[^1] == "OrganizeApply(3)", $"«Organizza» moves what is on the screen, not {_commands[^1]}");

        Step(2);
        var bar = (ProgressBar)Find("organize.progress")!;
        Expect(Math.Abs(bar.Value - .6) < .01, $"6 files of 10 are {bar.Value}");
        Change(Model.Organize, model => model["sheet"]!["movedFiles"] = 7);
        Expect(ReferenceEquals(bar, Find("organize.progress")) && Math.Abs(bar.Value - .7) < .01 && Focused() is Button, "the bar moves where it is and the keyboard stays");

        Step(3);
        Expect(Name(Focused()) == "Fine" || Focused() is Button, "the end has a button under Enter");
        Inside(1);
        await Click("dialog.sheet.button[0]");
        Expect(_commands[^1] == "OrganizePreview(0, True)", $"«Annulla» asks for the layout of before, not {_commands[^1]}");
        await Closed(organize.Dismiss);
        Expect(_commands[^1] == "OrganizeClose()" && !view.IsDialogOpen, "the sheet closes in the engine too");

        // A move goes on without its sheet and comes back only when it fails.
        Step(2);
        await Opened(() => organize.Open(101, restore: false));
        await Closed(() => _ = Click("dialog.sheet.button[0]"));
        Expect(_commands[^1].StartsWith("OrganizeOpen", StringComparison.Ordinal), "files that move go on in the background");
        await Opened(() => Change(Model.Organize, model => (model["sheet"]!["step"], model["sheet"]!["isCommitted"], model["sheet"]!["problem"]) = ("preview", false, "Spazio esaurito.")));
        Expect(Look.Below((DependencyObject)Find("dialog.sheet")!).OfType<InfoBar>().Any(), "a move that failed says so");
        await Closed(organize.Dismiss);

        context.Documents[(Model.Organize, 0)] = before;

        void Step(int index)
        {
            context.Documents[(Model.Organize, 0)] = FixtureNative.Documents(steps[index])[(Model.Organize, 0)];
            organize.Published(EngineEventKind.Courses);
            view.UpdateLayout();
        }
    }

    private async Task ModulesAsync()
    {
        string before = context.Documents[(Model.ModuleFolders, 0)];
        context.Documents[(Model.ModuleFolders, 0)] = FixtureNative.Documents("ModuleFolders")[(Model.ModuleFolders, 0)];
        await Opened(() => modules.Open(101));
        Expect(Find("modules.plan.apply") is Button { IsEnabled: true, Flyout: not null }, "files move only after a second question");
        Inside(0);
        await Click("modules.plan.discard");
        Expect(Find("modules.plan") is null, "a plan that is refused goes");
        await Click("modules.edit[203]");
        Expect(Focused() is TextBox, $"«Personalizza» opens the field, not {Focused()}");
        Expect(Find("modules.folder.preview") is Button { IsEnabled: false }, "an empty folder has no preview");
        ((TextBox)Find("modules.folder[203]")!).Text = "esercizi/set 8";
        await Later(); // the field tells of its text afterwards
        Change(Model.ModuleFolders, model => model["sheet"]!["modules"]![1]!["detail"] = "7 file esposti · 7 tracciati");
        Expect(Find("modules.folder[203]") is TextBox { Text: "esercizi/set 8" } && Focused() is TextBox, "news from the engine leave the field, its text and the keyboard");
        await Click("modules.folder.preview");
        Expect(_commands[^1] == "ModuleFoldersPreview(203, esercizi/set 8)", $"the preview is of the written folder, not {_commands[^1]}");
        Change(Model.ModuleFolders, model => (model["sheet"]!["plan"]!["id"], model["sheet"]!["plan"]!["moduleId"]) = ("AAAAAAAA-54C4-4C6B-9F5C-0C1B2A3D4E5F", 203));
        Expect(Find("modules.folder[203]") is null && Name(Focused()) == "Conferma anteprima", $"a new plan has the keyboard, not «{Name(Focused())}»");

        await Click("modules.plan.discard");
        await Click("modules.edit[203]");
        Change(Model.ModuleFolders, model => (model["sheet"]!["isWorking"], model["sheet"]!["plan"]) = (true, null));
        Change(Model.ModuleFolders, model => (model["sheet"]!["isWorking"], model["sheet"]!["problem"]) = (false, "Il percorso non è valido."));
        Expect(AutomationProperties.GetAutomationId((DependencyObject)Focused()!) == "modules.folder[203]", $"after a preview that failed the folder can be corrected at once, not {Focused()}");
        await Click("modules.folder.cancel");
        Expect(AutomationProperties.GetAutomationId((DependencyObject)Focused()!) == "modules.edit[203]", $"leaving the field goes back to its button, not {Focused()}");

        // A course with many modules makes only the rows in sight.
        Change(Model.ModuleFolders, model =>
        {
            var rows = model["sheet"]!["modules"]!.AsArray();
            for (int i = 0; i < 600; i++) { var row = rows[1]!.DeepClone(); (row["moduleId"], row["name"]) = (1000 + i, $"Modulo {i}"); rows.Insert(1, row); }
        });
        int made = Look.Below((DependencyObject)Find("dialog.sheet")!).OfType<Button>().Count();
        Expect(made is > 5 and < 80, $"of 600 modules only those on screen are made, not {made}");
        modules.Edit(1300);
        await Later(); // the list scrolls afterwards
        Expect(AutomationProperties.GetAutomationId((DependencyObject)Focused()!) == "modules.folder[1300]", $"the field of a module far down the list has the keyboard, not {Focused()}");
        var (field, around) = ((FrameworkElement)Focused()!, (FrameworkElement)Find("dialog.sheet")!);
        double y = field.TransformToVisual(around).TransformPoint(new(0, 0)).Y;
        Expect(y > 0 && y < around.ActualHeight, $"and is in sight, not at {y:0}");
        modules.CancelEdit();
        await Closed(modules.Close);
        Expect(_commands[^1] == "ModuleFoldersClose()", "the sheet closes in the engine too");
        context.Documents[(Model.ModuleFolders, 0)] = before;
    }

    // ----- Small steps -----

    private Task Opened(Action open)
    {
        var shown = new TaskCompletionSource();
        view.SheetOpened = () => shown.TrySetResult();
        open();
        return shown.Task.WaitAsync(TimeSpan.FromSeconds(5));
    }

    private Task Closed(Action close)
    {
        var gone = new TaskCompletionSource();
        view.SheetClosed = () => gone.TrySetResult();
        close();
        return gone.Task.WaitAsync(TimeSpan.FromSeconds(5));
    }

    private Task Later()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }

    private void Change(int model, Action<JsonNode> change)
    {
        var document = JsonNode.Parse(context.Documents[(model, 0)])!;
        change(document);
        context.Documents[(model, 0)] = document.ToJsonString();
        organize.Published(EngineEventKind.Courses);
        modules.Published(EngineEventKind.Courses);
        view.UpdateLayout();
    }

    /// <summary>Its buttons are inside the sheet, whole.</summary>
    private void Inside(int last)
    {
        var sheet = (FrameworkElement)Find("dialog.sheet")!;
        for (int i = 0; i <= last; i++)
        {
            if (Find($"dialog.sheet.button[{i}]") is not FrameworkElement button) { _failures.Add($"there is no button {i}"); continue; }
            var place = button.TransformToVisual(sheet).TransformPoint(new(0, 0));
            Expect(place.X >= 0 && place.Y >= 0 && place.X + button.ActualWidth <= sheet.ActualWidth + 1 && place.Y + button.ActualHeight <= sheet.ActualHeight + 1,
                $"button {i} is inside a sheet of {sheet.ActualWidth:0} x {sheet.ActualHeight:0}");
        }
    }

    /// <summary>As Narrator does it. XAML delivers the click later.</summary>
    private async Task Click(string id)
    {
        if (Find(id) is not Control control) { _failures.Add($"there is no {id}"); return; }
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(control);
        if (peer.GetPattern(PatternInterface.Invoke) is IInvokeProvider click) click.Invoke();
        else _failures.Add($"{id} has no click");
        await Later();
    }

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }

    private object? Focused() => FocusManager.GetFocusedElement(view.XamlRoot);
    private static string Name(object? element) => element is DependencyObject found ? AutomationProperties.GetName(found) : "";

    private DependencyObject? Find(string id)
    {
        view.UpdateLayout();
        return Look.Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id && element is FrameworkElement { ActualHeight: > 0 });
    }
}
