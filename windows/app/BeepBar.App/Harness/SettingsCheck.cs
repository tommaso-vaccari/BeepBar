using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>What a test without a window cannot see of the settings: the colours change at once, and the keyboard stays where it was.</summary>
internal sealed class SettingsCheck(FrameworkElement view, ShellSession shell, SettingsSession session, Func<SettingsOptions> options, Action<PanelPreferences> elsewhere)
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
        Expect(Picture() != picture, "the pictures of the themes too");
        Expect(FocusManager.GetFocusedElement(view.XamlRoot) is GridViewItem now && AutomationProperties.GetAutomationId(now) == "settings.palette[2]", "the keyboard stays on the palette");
        Expect(((GridView)Find("settings.palette")!).SelectedIndex == 2, "which is the chosen one");
        ((GridView)Find("settings.theme")!).SelectedIndex = 2;
        await Later();
        Expect(options().Theme == ShellTheme.Dark && view.ActualTheme == ElementTheme.Dark, "the theme changes at once");

        ((Button)Find("settings.palette.edit")!).Focus(FocusState.Keyboard);
        Below<SettingsView>().Single().Edit(new("Mia", Palette.Politecnico, "#2F8AF0", -.8, Palette.Politecnico));
        await Later();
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
        await Later();
        view.UpdateLayout();
        await Later();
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
        await Later();
        var picker = VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).SelectMany(popup => Look.Below(popup.Child)).OfType<HuePicker>().SingleOrDefault();
        Expect(picker is not null, "a course opens the ten colours");
        course.Flyout.Hide();
        await Later();
        Expect(ReferenceEquals(FocusManager.GetFocusedElement(view.XamlRoot), course), "and gives the keyboard back");
        ((GridView)Find("settings.palette")!).SelectedIndex = 1;
        await Later();
        view.UpdateLayout();
        Expect(((Expander)Find("settings.colours")!).IsExpanded && Find("settings.colours.course[0]") is not null, "another palette leaves them open");

        session.Show(SettingsTab.Sync);
        await Later();
        var organize = (Button)Find("settings.sync.organize")!;
        var excluded = (Button)Find("settings.sync.excluded")!;
        Expect(excluded.IsEnabled, "the files left out can be shown");
        excluded.Flyout.ShowAt(excluded);
        await Later();
        Expect(((MenuFlyout)excluded.Flyout).Items.Count == session.Shown!.Sync!.Synced.Count, "with one line for each synced course");
        excluded.Flyout.Hide();
        long first = session.Shown.Sync.Synced[0].Id;
        session.ShowExcluded(first);
        await Later();
        Expect(shell.Page == ShellPage.Course(first) && Below<CourseView>().Any(), "choosing one opens its page");
        shell.Go(new(ShellPageKind.Settings));
        await Later();
        view.UpdateLayout();
        organize = (Button)Find("settings.sync.organize")!;
        Expect(organize.IsEnabled == session.Shown.Sync.CanOrganize, "organizing waits for the engine");

        session.Show(SettingsTab.Advanced);
        await Later();
        var automatic = (ToggleSwitch)Find("settings.updates.automatic")!;
        automatic.Focus(FocusState.Keyboard);
        automatic.IsOn = false;
        Expect(!automatic.IsOn && ReferenceEquals(Find("settings.updates.automatic"), automatic) && automatic.FocusState == FocusState.Keyboard, "the automatic check can be turned off");
        automatic.IsOn = true;
        var agents = (ToggleSwitch)Find("settings.agents")!;
        Expect(agents is { IsOn: false, IsEnabled: true }, "agents are not allowed until the user says so");
        agents.IsOn = true;
        Expect(agents.IsOn && ReferenceEquals(Find("settings.agents"), agents), "agents can be allowed");

        var page = Below<SettingsView>().Single();
        (page.Width, page.Height) = (600, 300);
        foreach (var each in new[] { SettingsTab.General, SettingsTab.Look, SettingsTab.Sync, SettingsTab.Advanced })
        {
            session.Show(each);
            view.UpdateLayout();
            foreach (var part in Look.Below(page).OfType<FrameworkElement>().Where(part => AutomationProperties.GetAutomationId(part).StartsWith("settings.", StringComparison.Ordinal) && part.ActualWidth > 0))
            {
                double left = part.TransformToVisual(page).TransformPoint(new(0, 0)).X;
                Expect(left >= 0 && left + part.ActualWidth <= page.ActualWidth + .5, $"{AutomationProperties.GetAutomationId(part)} is inside a small window ({left:0} + {part.ActualWidth:0})");
            }
        }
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

    private void Press(string id) => ((Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider)new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer((Button)Find(id)!)).Invoke();
    private ToggleSwitch Login() => (ToggleSwitch)Find("settings.toggle[0]")!;
    private Windows.UI.Color Picture() => ((SolidColorBrush)Look.Below(Find("settings.theme[1]")!).OfType<Border>().First(border => border.Child is Canvas).Background).Color;
    private Windows.UI.Color Ink() => ((SolidColorBrush)Look.Below(Find("settings.row[0]")!).OfType<TextBlock>().First().Foreground).Color;
    private Windows.UI.Color Colour(string key) => ((SolidColorBrush)((ResourceDictionary)Application.Current.Resources.MergedDictionaries[^1].ThemeDictionaries[view.ActualTheme == ElementTheme.Dark ? "Dark" : "Light"])[key]).Color;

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
