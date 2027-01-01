using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>What a test without a window cannot see of the settings: the colours change at once, and the keyboard stays where it was.</summary>
internal sealed class SettingsCheck(FrameworkElement view, ShellSession shell, SettingsSession session, Func<SettingsOptions> options, Action<PanelPreferences> elsewhere, ParityContext context)
{
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        var (start, tab) = (options(), session.Tab);
        session.Show(SettingsTab.General);
        Login().Focus(FocusState.Keyboard);
        Login().IsOn = false; // each change makes the switch again
        Expect(options().Login == LoginItemStatus.NotRegistered && !Login().IsOn, "the switch turns opening at login off");
        Expect(Login().FocusState == FocusState.Keyboard, "and keeps the keyboard");
        Login().IsOn = true;
        Expect(options().Login == LoginItemStatus.Enabled && Login().IsOn, "and on again");
        var progress = (SelectorBar)Find("settings.segment[1]")!;
        progress.SelectedItem = progress.Items[1];
        Expect(options().Panel.Progress == PanelProgress.Pie, "the progress of the panel is chosen here");
        elsewhere(new(Grid: true, PanelProgress.Hidden));
        session.Activated(true);
        Expect(ReferenceEquals(progress.SelectedItem, progress.Items[2]) && Find("settings.segment[0]") is SelectorBar courses && ReferenceEquals(courses.SelectedItem, courses.Items[1]), "what the panel changed shows here");
        Expect(options().Panel == new PanelPreferences(true, PanelProgress.Hidden), "and showing it changes nothing");

        session.Show(SettingsTab.Look);
        await Later();
        var (ink, mica, picture) = (Ink(), Colour("BbMicaBrush"), Picture());
        var themes = (GridView)Find("settings.theme")!;
        themes.SelectedIndex = -1;
        Expect(themes.SelectedIndex == (int)options().Theme, "one theme is always chosen");
        var tile = (GridViewItem)Find("settings.palette[2]")!;
        tile.Focus(FocusState.Keyboard);
        ((GridView)Find("settings.palette")!).SelectedIndex = 2;
        await Later();
        Expect(options().Palette == Palette.Carta && Colour("BbMicaBrush") != mica, "a palette is used at once");
        Expect(Ink() != ink, $"and the page is drawn with it ({ink}, then {Ink()})");
        Expect(((SolidColorBrush)Look.Below(view).OfType<NavigationViewItem>().First().Foreground).Color == Colour("BbLabelBrush"), "and the sidebar");
        Expect(Picture() != picture, "the pictures of the themes too");
        Expect(FocusManager.GetFocusedElement(view.XamlRoot) is GridViewItem now && AutomationProperties.GetAutomationId(now) == "settings.palette[2]", "the keyboard stays on the palette");
        Expect(((GridView)Find("settings.palette")!).SelectedIndex == 2, "which is the chosen one");
        ((GridView)Find("settings.theme")!).SelectedIndex = 2;
        await Later();
        Expect(options().Theme == ShellTheme.Dark && view.ActualTheme == ElementTheme.Dark, "the theme changes at once");
        var general = Look.Below(view).OfType<SelectorBarItem>().First(tab => AutomationProperties.GetAutomationId(tab) == "settings.tab[0]");
        Expect(((SolidColorBrush)general.Foreground).Color == Colour("BbSecondaryBrush"), "the ink of the tabs too");
        view.RequestedTheme = ElementTheme.Light; // as Windows does, without a word to the session
        await Later();
        Expect(((SolidColorBrush)general.Foreground).Color == Colour("BbSecondaryBrush"), "also when Windows changes it");
        view.RequestedTheme = ElementTheme.Dark;
        await Later();

        // The place of a palette of one's own opens the editor, and is never the chosen one.
        var create = (GridViewItem)Find("settings.palette.edit")!;
        var palettes = (GridView)Find("settings.palette")!;
        var used = options().Palette;
        create.Focus(FocusState.Keyboard);
        await Later();
        Expect(palettes.SelectedIndex == (int)used && Find("palette.cancel") is null, "the keyboard can pass over it");
        palettes.SelectedItem = create;
        await Later();
        Expect(Find("palette.cancel") is not null, "which opens the editor");
        Press("palette.cancel");
        await Later();
        Expect(options().Palette == used && ((GridView)Find("settings.palette")!).SelectedIndex == (int)used, "and leaving it changes nothing");
        ((Control)Find("settings.palette.edit")!).Focus(FocusState.Keyboard);
        Below<SettingsView>().Single().Edit(new("Mia", Palette.Politecnico, "#2F8AF0", -.8, Palette.Politecnico));
        await Until(() => FocusManager.GetFocusedElement(view.XamlRoot) is TextBox name && ReferenceEquals(name, Find("palette.name"))); // or it takes the keyboard back later
        var save = (Button)Find("palette.save")!;
        Expect(!save.IsEnabled, "a colour that cannot be read is not saved");
        Press("palette.fix");
        Expect(save.IsEnabled, "and is corrected with one click");
        long begun = System.Diagnostics.Stopwatch.GetTimestamp();
        var tone = (Slider)Find("palette.tone")!;
        for (int i = 0; i < 50; i++) tone.Value = i;
        Console.Error.WriteLine($"Palette editor: a step of a slider in {System.Diagnostics.Stopwatch.GetElapsedTime(begun).TotalMilliseconds / 50:0.0} ms");
        var walls = (GridView)Find("palette.wall")!;
        walls.SelectedIndex = -1;
        Expect(walls.SelectedIndex == (int)Palette.Politecnico, "one of the wallpapers is always chosen");
        tone.Focus(FocusState.Keyboard);
        var before = view.ActualTheme;
        session.SetTheme(before == ElementTheme.Dark ? ShellTheme.Light : ShellTheme.Dark);
        await Until(() => !ReferenceEquals(Find("palette.tone"), tone) && ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find("palette.tone")));
        Expect(view.ActualTheme != before && !ReferenceEquals(Find("palette.tone"), tone) && ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), Find("palette.tone")), $"another theme leaves the keyboard where it was, not on {FocusManager.GetFocusedElement(view.XamlRoot)}");
        var editor = Below<PaletteEditor>().Single();
        Expect(Math.Abs(editor.Draft.Tone - .49) < .001 && options().Custom is null, "nothing changes until it is saved");
        (editor.Width, editor.Height) = (600, 300);
        view.UpdateLayout();
        foreach (var part in Look.Below(editor).OfType<Control>().Where(part => AutomationProperties.GetAutomationId(part).StartsWith("palette.", StringComparison.Ordinal) && part.ActualWidth > 0))
        {
            double left = part.TransformToVisual(editor).TransformPoint(new(0, 0)).X;
            Expect(left >= 0 && left + part.ActualWidth <= 600.5, $"{AutomationProperties.GetAutomationId(part)} is inside a small window ({left:0} + {part.ActualWidth:0})");
        }
        Press("palette.save");
        await Later();
        Expect(options() is { Palette: Palette.Custom, Custom.Name: "Mia" } && Colour("BbAccentBrush") == PaletteEditor.Colour(Look.Maker.Make(options().Custom!, view.ActualTheme == ElementTheme.Dark)["Accent"]), "the palette is used once it is saved");
        Expect(((GridView)Find("settings.palette")!).SelectedIndex == (int)Palette.Custom, "and is one of the palettes");
        Expect(FocusManager.GetFocusedElement(view.XamlRoot) is Button { } edit && AutomationProperties.GetAutomationId(edit) == "settings.palette.edit", "the keyboard is back on the button");

        var colours = (Expander)Find("settings.colours")!;
        Expect(!colours.IsExpanded && Find("settings.colours.course[0]") is null, "the colours of the courses are closed, and not made");
        colours.IsExpanded = true;
        await Later();
        view.UpdateLayout();
        var course = (Button)Find("settings.colours.course[0]")!;
        course.Focus(FocusState.Keyboard);
        course.Flyout.ShowAt(course);
        HuePicker? Picker() => VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).SelectMany(popup => Look.Below(popup.Child)).OfType<HuePicker>().SingleOrDefault();
        await Until(() => Picker() is not null);
        Expect(Picker() is not null, "a course opens the ten colours");
        course.Flyout.Hide();
        await Later();
        var (said, dot) = (AutomationProperties.GetName(course), Look.Below(course).OfType<Border>().First(border => border.Width == 22));
        var (colour, documents) = (dot.Background, context.Documents[(CoursesModel.ModelId, 0)]);
        var list = JsonNode.Parse(documents)!;
        long id = session.Shown!.Colours![0].Id;
        var changed = list["courses"]!.AsArray().Single(each => each!["id"]!.GetValue<long>() == id)!;
        changed["hueIndex"] = (changed["hueIndex"]!.GetValue<int>() + 5) % 10;
        context.Documents[(CoursesModel.ModelId, 0)] = list.ToJsonString();
        session.Published(EngineEventKind.Courses);
        Expect(ReferenceEquals(Find("settings.colours.course[0]"), course) && dot.Background != colour && AutomationProperties.GetName(course) != said, "another colour is painted and named on the row it has");
        context.Documents[(CoursesModel.ModelId, 0)] = documents;
        session.Published(EngineEventKind.Courses);
        List<string> commands = [];
        context.Folders = (name, arguments) => { commands.Add($"{name}({string.Join(", ", arguments)})"); return Status.Ok; };
        ((IInvokeProvider)new ButtonAutomationPeer((Button)Find("settings.colours.reset")!)).Invoke();
        await Later();
        Expect(commands is ["CourseResetColors()"] && colours.IsExpanded, "the palette's colours come back, and the list stays open");
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), course), "and gives the keyboard back");
        ((GridView)Find("settings.palette")!).SelectedIndex = 1;
        await Later();
        view.UpdateLayout();
        Expect(((Expander)Find("settings.colours")!).IsExpanded && Find("settings.colours.course[0]") is not null, "another palette leaves them open");

        session.Show(SettingsTab.Sync);
        await Later();
        var excluded = (Button)Find("settings.sync.excluded")!;
        Expect(excluded.IsEnabled, "the files left out can be shown");
        excluded.Flyout.ShowAt(excluded);
        await Later();
        Expect(((MenuFlyout)excluded.Flyout).Items.Count == session.Shown!.Sync!.Synced.Count, "with one line for each synced course");
        excluded.Flyout.Hide();
        long first = session.Shown.Sync.Synced[0].Id;
        var materials = JsonNode.Parse(context.Documents[(CourseModel.ModelId, first)])!;
        materials["files"] = JsonNode.Parse("""[{"id":"x","path":"Slide/a.pdf","name":"a.pdf","folder":"Slide","extension":"pdf","iconKey":"pdf","modified":"2026-12-17T07:20:00Z","bytes":1,"state":"excluded","updatedOnMoodle":false,"isLocallyModified":false}]""");
        materials["materials"]!["isLoaded"] = true;
        string whole = context.Documents[(CourseModel.ModelId, first)];
        context.Documents[(CourseModel.ModelId, first)] = materials.ToJsonString();
        session.ShowExcluded(first);
        await Until(() => shell.Page == ShellPage.Course(first) && Below<CourseView>().Any());
        Expect(shell.Page == ShellPage.Course(first) && Below<CourseView>().Any(), "choosing one opens its page");
        await Later();
        await Until(() => Find("course.materials.excluded.title") is not null);
        Expect(Find("course.materials.excluded.title") is not null, "with the files that are left out");
        context.Documents[(CourseModel.ModelId, first)] = whole;
        shell.Go(new(ShellPageKind.Settings));
        await Later();
        view.UpdateLayout();
        var organize = (Button)Find("settings.sync.organize")!;
        Expect(organize.IsEnabled == session.Shown.Sync.CanOrganize, "organizing waits for the engine");
        commands.Clear();
        session.Organize(first);
        await Later();
        Expect(commands.Contains($"OrganizeOpen({first}, False)") && shell.Page == ShellPage.Course(first), "organizing opens the page and the sheet");
        context.Folders = null;
        shell.Go(new(ShellPageKind.Settings));
        await Later();

        session.Show(SettingsTab.Lessons);
        await Later();
        var speed = (ComboBox)Find("settings.player.speed")!;
        speed.Focus(FocusState.Keyboard);
        speed.SelectedIndex = 4;
        Expect(options().Player is { Speed: 1.5, MediaControls: true } && ReferenceEquals(Find("settings.player.speed"), speed), "the default speed is chosen here");
        context.Folders = (name, _) => { commands.Add(name); return name == "RecordingsSetEnabled" ? Status.Busy : Status.Ok; };
        var show = (ToggleSwitch)Find("settings.lessons.show")!;
        bool wasOn = show.IsOn;
        show.IsOn = !wasOn;
        Expect(show.IsOn == wasOn && commands.Contains("RecordingsSetEnabled"), "a switch that the engine refuses turns back");
        context.Folders = null;

        await Account(commands);
        await Universities();

        session.Show(SettingsTab.Advanced);
        await Later();
        var automatic = (ToggleSwitch)Find("settings.updates.automatic")!;
        automatic.Focus(FocusState.Keyboard);
        automatic.IsOn = false;
        Expect(!automatic.IsOn && ReferenceEquals(Find("settings.updates.automatic"), automatic) && automatic.FocusState == FocusState.Keyboard, "the automatic check can be turned off");
        automatic.IsOn = true;
        Expect(Find("settings.privacy") is HyperlinkButton privacy && await OnboardingCheck.ReadNoticeAsync(privacy) is null, "the privacy notice is at the end of the tab, and opens and closes");
        Expect(Find("settings.agents") is null, "the agents have a tab of their own");
        session.Show(SettingsTab.Agents);
        await Later();
        Expect(Find("settings.agents.setup") is Button { Visibility: Visibility.Visible, IsEnabled: true } && Find("settings.agents.copy") is Button { IsEnabled: true }, "the agents can be set up, and the instructions copied");
        var agents = (ToggleSwitch)Find("settings.agents")!;
        Expect(agents is { IsOn: false, IsEnabled: true }, "agents are not allowed until the user says so");
        agents.Focus(FocusState.Keyboard);
        agents.IsOn = true;
        Expect(agents.IsOn && ReferenceEquals(Find("settings.agents"), agents) && agents.FocusState == FocusState.Keyboard, "agents can be allowed");
        session.Refresh(); // the fixture's engine takes the change and still says no: the switch follows the engine
        Expect(!agents.IsOn && agents.FocusState == FocusState.Keyboard, "and the switch shows what the engine says");
        var choose = (Button)Find("settings.agents.folder.choose")!;
        string Folder() => Look.Below(RowOf("settings.agents.folder.choose")).OfType<TextBlock>().ElementAt(1).Text;
        Expect(choose.IsEnabled && Folder() == @"Downloads\BeepBar", $"the folder of the agents is under their switch, not {Folder()}");
        choose.Focus(FocusState.Keyboard);
        context.Folders = (_, _) => Status.InvalidArgument;
        Press("settings.agents.folder.choose");
        await Later();
        Expect(Folder() == @"Downloads\BeepBar", "a folder that the engine refuses is not shown");
        context.Folders = null;
        Press("settings.agents.folder.choose");
        await Later();
        Expect(Folder() == @"D:\Agenti" && ReferenceEquals(Find("settings.agents.folder.choose"), choose) && choose.FocusState == FocusState.Keyboard, "another folder is shown at once, and the keyboard stays");

        var page = Below<SettingsView>().Single();
        (page.Width, page.Height) = (600, 300);
        foreach (var each in new[] { SettingsTab.General, SettingsTab.Look, SettingsTab.Sync, SettingsTab.Lessons, SettingsTab.Account, SettingsTab.Agents, SettingsTab.Advanced })
        {
            session.Show(each);
            view.UpdateLayout();
            foreach (var part in Look.Below(page).OfType<FrameworkElement>().Where(part => AutomationProperties.GetAutomationId(part).StartsWith("settings.", StringComparison.Ordinal) && part.ActualWidth > 0))
            {
                double left = part.TransformToVisual(page).TransformPoint(new(0, 0)).X;
                Expect(left >= 0 && left + part.ActualWidth <= page.ActualWidth + .5, $"{AutomationProperties.GetAutomationId(part)} is inside a small window ({left:0} + {part.ActualWidth:0})");
            }
        }
        // The sign-in is checked: three buttons in the smallest window, and the keyboard stays on the one pressed.
        string signedIn = context.Documents[(AccountModel.ModelId, 0)];
        void SignedInAs(string state, string? check)
        {
            var changed = JsonNode.Parse(signedIn)!;
            (changed["state"], changed["credentialCheck"]) = (state, check);
            context.Documents[(AccountModel.ModelId, 0)] = changed.ToJsonString();
            session.Published(EngineEventKind.Account);
        }
        page.Width = 500;
        session.Show(SettingsTab.Account);
        SignedInAs("expired", null);
        await Later();
        view.UpdateLayout();
        var places = new List<Windows.Foundation.Point>();
        foreach (string button in new[] { "settings.account.verify", "settings.account.signOut", "settings.account.signIn" })
        {
            var part = (Button)Find(button)!;
            places.Add(part.TransformToVisual(page).TransformPoint(new(0, 0)));
            double left = places[^1].X;
            Expect(left >= 0 && left + part.ActualWidth <= page.ActualWidth + .5, $"{button} is inside the smallest window ({left:0} + {part.ActualWidth:0})");
        }
        Expect(places.All(place => Math.Abs(place.X - places[0].X) < 1) && places[0].Y < places[1].Y && places[1].Y < places[2].Y, $"the three buttons are one under the other ({string.Join(" ", places)})");
        ((Button)Find("settings.account.verify")!).Focus(FocusState.Keyboard);
        Press("settings.account.verify");
        await Later();
        bool Kept() => FocusManager.GetFocusedElement(view.XamlRoot) is Button on && AutomationProperties.GetAutomationId(on) == "settings.account.verify";
        Expect(!((Button)Find("settings.account.verify")!).IsEnabled && !((Button)Find("settings.account.signIn")!).IsEnabled && Kept(), "a check is waited for, with the keyboard on its button");
        string waiting = session.Shown!.Account!.Detail;
        SignedInAs("expired", "failed");
        await Later();
        Expect(((Button)Find("settings.account.verify")!).IsEnabled && session.Shown.Account!.Detail != waiting && Kept(), "and its end is said, with the keyboard still there");
        context.Documents[(AccountModel.ModelId, 0)] = signedIn;
        session.Published(EngineEventKind.Account);
        (page.Width, page.Height) = (double.NaN, double.NaN);

        var times = new List<double>();
        for (int i = 0; i < 5; i++)
        {
            shell.Go(ShellPage.Home);
            view.UpdateLayout();
            long started = System.Diagnostics.Stopwatch.GetTimestamp();
            shell.Go(new(ShellPageKind.Settings));
            view.UpdateLayout();
            times.Add(System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds);
        }
        Console.Error.WriteLine($"Settings, appearance: made in {string.Join(", ", times.Select(time => time.ToString("0")))} ms");

        // The capture that follows is of the board.
        elsewhere(start.Panel);
        session.SetPalette(start.Palette);
        session.SetTheme(start.Theme);
        session.Show(tab);
        await Later();
        if (_failures.Count > 0) throw new InvalidOperationException("The settings do not do this:\n" + string.Join('\n', _failures));
    }

    /// <summary>The rows of the Polimi: the address is typed, refused and kept, and the study data is asked about first.</summary>
    private async Task Account(List<string> commands)
    {
        context.Folders = (name, _) => { commands.Add(name); return name == "RecordingsSetEmail" ? Status.InvalidArgument : Status.Ok; };
        commands.Clear();
        session.Show(SettingsTab.Account);
        await Later();
        Expect(commands.Contains("RecordingsShowAccount"), "the page of the account asks for the address and the end of the session");
        var box = (TextBox)Find("settings.polimi.email")!;
        var confirm = (Button)Find("settings.polimi.email.confirm")!;
        Expect(box.Text.Length > 0 && AutomationProperties.GetName(box).Length > 0 && confirm.Visibility == Visibility.Collapsed, "the address is shown, with nothing to confirm");
        box.Focus(FocusState.Keyboard);
        box.Text = "no@example.org";
        await Later();
        Expect(confirm.Visibility == Visibility.Visible && ReferenceEquals(Find("settings.polimi.email"), box), "another one can be confirmed, on the same field");
        confirm.Focus(FocusState.Keyboard);
        var note = session.Shown!.Polimi!.Note;
        Press("settings.polimi.email.confirm");
        await Later();
        Expect(box.Text == "no@example.org" && session.Shown.Polimi!.Note != note && confirm.Visibility == Visibility.Collapsed, "one that is not of the Polimi stays typed and is said");
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), box), "with the keyboard on the field");

        var forget = (Button)Find("settings.study.forget")!;
        Expect(forget.IsEnabled, "the study data can be forgotten");
        commands.Clear();
        foreach (bool yes in new[] { false, true })
        {
            await Asked();
            Press("settings.study.forget"); // a second one does not open
            var open = VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).Select(popup => popup.Child).OfType<ContentDialog>().ToList();
            Expect(open is [{ DefaultButton: ContentDialogButton.Close }], $"one question, with Cancel as the default button ({open.Count})");
            if (open.FirstOrDefault() is not { } dialog) break;
            var closed = new TaskCompletionSource();
            dialog.Closed += (_, _) => closed.TrySetResult();
            if (yes) ((IInvokeProvider)new ButtonAutomationPeer(Look.Below(dialog).OfType<Button>().First(button => button.Name == "PrimaryButton"))).Invoke();
            else dialog.Hide();
            await closed.Task;
            await Later();
            // The answer reaches whoever asked after the dialog says it has closed.
            for (int turn = 0; yes && !commands.Contains("RecordingsForgetStudyData") && turn < 100; turn++) await Later();
            Expect(commands.Count(name => name == "RecordingsForgetStudyData") == (yes ? 1 : 0), yes ? "yes forgets" : "Cancel forgets nothing");
        }

        // Another account comes in while the question is open: it goes away and nothing is forgotten.
        commands.Clear();
        await Asked();
        var asked = VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).Select(popup => popup.Child).OfType<ContentDialog>().Single();
        bool closing = false;
        var gone = new TaskCompletionSource();
        asked.Closing += (_, _) => closing = true;
        asked.Closed += (_, _) => gone.TrySetResult();
        string account = context.Documents[(AccountModel.ModelId, 0)];
        var other = JsonNode.Parse(account)!;
        other["userId"] = 2;
        context.Documents[(AccountModel.ModelId, 0)] = other.ToJsonString();
        session.Published(EngineEventKind.Account);
        Expect(closing, "a question about one account closes when another comes in");
        if (!closing) asked.Hide();
        await gone.Task;
        Expect(!commands.Contains("RecordingsForgetStudyData"), "and forgets nothing");
        context.Documents[(AccountModel.ModelId, 0)] = account;
        session.Published(EngineEventKind.Account);

        // What could not be deleted: said in full, tried again, and gone when the engine says so.
        string settings = context.Documents[(SettingsModel.ModelId, 0)];
        Expect(Find("settings.study.retry") is null && Find("settings.polimi.retry") is null, "nothing is left to delete");
        var left = JsonNode.Parse(settings)!;
        (left["recordings"]!["studyDeletionFailed"], left["recordings"]!["sessionDeletionFailed"]) = (true, true);
        context.Documents[(SettingsModel.ModelId, 0)] = left.ToJsonString();
        session.Published(EngineEventKind.Recordings);
        await Later();
        view.UpdateLayout();
        var said = Look.Below(view).OfType<TextBlock>().Where(text => text.Text == AutomationProperties.GetHelpText(Find("settings.study.retry")!) || text.Text == AutomationProperties.GetHelpText(Find("settings.polimi.retry")!)).ToList();
        Expect(said.Count == 2 && said.All(text => !text.IsTextTrimmed && text.ActualWidth > 0), "both are said in full");
        Expect(!((Button)Find("settings.polimi.retry")!).IsEnabled, "the session is not deleted while the recordings are on");
        commands.Clear();
        Press("settings.study.retry");
        Expect(commands is ["RecordingsRetryStudyDeletion"], "the history is deleted again");
        context.Documents[(SettingsModel.ModelId, 0)] = settings;
        session.Published(EngineEventKind.Recordings);
        await Later();
        Expect(Find("settings.study.retry") is null, "the rows go when the files are gone");
        context.Folders = null;
    }

    /// <summary>Without an account another university can be chosen here too.</summary>
    private async Task Universities()
    {
        Expect(Find("settings.site.university") is null, "with an account the university is what it is");
        var (account, settings) = (context.Documents[(AccountModel.ModelId, 0)], context.Documents[(SettingsModel.ModelId, 0)]);
        void Edit(int model, string key, string value)
        {
            var document = JsonNode.Parse(context.Documents[(model, 0)])!;
            document[key] = value;
            context.Documents[(model, 0)] = document.ToJsonString();
        }
        context.SetSite = site => { Edit(SettingsModel.ModelId, "moodleSite", site); session.Published(EngineEventKind.Settings); return Status.Ok; };
        Edit(AccountModel.ModelId, "state", "notConnected");
        session.Published(EngineEventKind.Account);
        await Later();
        ComboBox List() => (ComboBox)Find("settings.site.university")!;
        Expect((string)List().SelectedItem == "Politecnico di Milano" && ((ComboBox)Find("settings.site.area")!).Visibility == Visibility.Collapsed, "the university of the engine is chosen");
        List().Focus(FocusState.Keyboard);
        List().SelectedItem = "Università di Padova";
        await Later();
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), List()) && (string)List().SelectedItem == "Università di Padova", "another one is chosen, and the keyboard stays on the list");
        await Keyboard.PressAsync(view, Windows.System.VirtualKey.Down);
        await Later();
        Expect(List().IsDropDownOpen && (string)List().SelectedItem == "Università di Padova", "an arrow on the closed list opens it: a choice would forget the courses");
        List().IsDropDownOpen = false;
        await Later();
        List().SelectedItem = "Università di Torino";
        await Later();
        var areas = (ComboBox)Find("settings.site.area")!;
        Expect(areas is { Visibility: Visibility.Visible, SelectedIndex: 0 }, "the areas follow the university");
        areas.SelectedIndex = 1;
        await Later();
        Expect(session.Shown!.Account!.Site!.University.Id == "unito" && Look.Below(view).OfType<TextBlock>().Any(text => text.Text == session.Shown.Account.Name), $"the area is the name of the account, not {session.Shown.Account.Name}");
        context.SetSite = null;
        (context.Documents[(AccountModel.ModelId, 0)], context.Documents[(SettingsModel.ModelId, 0)]) = (account, settings);
        session.Published(EngineEventKind.Settings);
        session.Published(EngineEventKind.Account);
        await Later();
    }

    /// <summary>Presses the button and waits until its question is open.</summary>
    private async Task Asked()
    {
        var page = Below<SettingsView>().Single();
        var opened = new TaskCompletionSource();
        page.QuestionOpened = () => opened.TrySetResult();
        Press("settings.study.forget");
        await opened.Task;
        page.QuestionOpened = null;
    }

    private void Press(string id) => ((Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider)new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer((Button)Find(id)!)).Invoke();
    private ToggleSwitch Login() => (ToggleSwitch)Find("settings.toggle[0]")!;
    private Windows.UI.Color Picture() => ((SolidColorBrush)Look.Below(Find("settings.theme[1]")!).OfType<Border>().First(border => border.Child is Canvas).Background).Color;
    private Windows.UI.Color Ink() => ((SolidColorBrush)Look.Below(FirstRow()).OfType<TextBlock>().First().Foreground).Color;
    // A card is numbered by its place, so a new one above it moves the number: rows are found by what they hold.
    private static bool IsRow(DependencyObject part) => part is Border && AutomationProperties.GetAutomationId(part).StartsWith("settings.row[", StringComparison.Ordinal);
    private DependencyObject FirstRow() => Look.Below(view).First(IsRow);

    private DependencyObject RowOf(string control)
    {
        var at = Find(control)!;
        while (!IsRow(at)) at = VisualTreeHelper.GetParent(at);
        return at;
    }
    private Windows.UI.Color Colour(string key) => ((SolidColorBrush)((ResourceDictionary)Application.Current.Resources.MergedDictionaries[^2].ThemeDictionaries[view.ActualTheme == ElementTheme.Dark ? "Dark" : "Light"])[key]).Color;

    /// <summary>What a frame has to make first does not come at a known turn.</summary>
    private async Task Until(Func<bool> holds)
    {
        long begun = System.Diagnostics.Stopwatch.GetTimestamp();
        while (!holds() && System.Diagnostics.Stopwatch.GetElapsedTime(begun).TotalSeconds < 3) await Later();
    }

    private Task Later()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }

    private void Expect(bool holds, string rule)
    {
        if (!holds) _failures.Add(rule);
    }

    private IEnumerable<T> Below<T>() => Look.Below(view).OfType<T>();

    private DependencyObject? Find(string id)
    {
        view.UpdateLayout();
        return Look.Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id);
    }
}
