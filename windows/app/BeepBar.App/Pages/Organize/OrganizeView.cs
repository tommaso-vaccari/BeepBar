using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The sheet «Organizza le cartelle» (#484): choose a layout, look at what would move, move it.</summary>
internal sealed class OrganizeView
{
    private static readonly string[] Steps = ["choose_b34480", "preview_5419f1", "moving_c45bfc", "done_124266"];
    private readonly OrganizeSession _session;
    private readonly Func<string, string> _text;
    private readonly Look _look;
    private readonly Grid _steps = new() { ColumnSpacing = 18, RowSpacing = 6, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
    private readonly Dictionary<LayoutChoice, Border> _choices = [];
    private Button? _next;
    private ProgressBar? _bar;
    private OrganizePage? _shown;

    public Sheet Sheet { get; }

    public OrganizeView(OrganizeSession session, Look look, Func<string, string> text)
    {
        (_session, _look, _text) = (session, look, text);
        for (int i = 0; i < Steps.Length; i++) _steps.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _steps.SizeChanged += (_, e) => PlaceSteps(e.NewSize.Width);
        Sheet = new Sheet(look, "dialog.sheet", text("organize_folders_f7aa25"), _steps);
    }

    public void Draw(OrganizePage page)
    {
        var before = _shown;
        _shown = page;
        bool same = before?.Step == page.Step;
        // The choice and the progress change in place: the radio buttons would lose the arrow keys, the bar its movement.
        if (same && before! with { Target = page.Target, CanContinue = page.CanContinue, Progress = page.Progress } == page)
        {
            foreach (var (layout, choice) in _choices) Style(choice, layout == page.Target);
            if (_next is not null) _next.IsEnabled = page.CanContinue;
            if (_bar is not null) _bar.Value = page.Progress;
            return;
        }
        string? focused = same ? Sheet.Focused() : null;
        (_next, _bar) = (null, null);
        _choices.Clear();
        Sheet.Body.Children.Clear();
        if (!same) DrawSteps((int)page.Step);
        switch (page.Step)
        {
            case OrganizeSheetStep.Choose: Choose(page); break;
            case OrganizeSheetStep.Preview: Preview(page); break;
            default: End(page); break;
        }
        if (same)
        {
            // While the course was read only «Annulla» could have the keyboard: Enter would close what has just arrived.
            if (page.Step == OrganizeSheetStep.Choose && before!.IsLoading && !page.IsLoading) Sheet.Focus($"organize.choice[{_choices.Keys.ToList().IndexOf(page.Target)}]");
            else if (focused is not null) Sheet.Focus(focused);
            if (page.PlanId is not null && page.PlanId != before!.PlanId) Sheet.Say(page.Detail ?? page.Title);
            return;
        }
        Sheet.ScrollToTop();
        if (before is null) return; // the dialog finds the first control and says its own name
        Sheet.Focus();
        Sheet.Say(string.Format(System.Globalization.CultureInfo.CurrentCulture, _text("OrganizeStep"), (int)page.Step + 1, _text(Steps[(int)page.Step])));
    }

    // ----- «Scegli» «Anteprima» «Sposto» «Fatto» -----

    private void DrawSteps(int current)
    {
        _steps.Children.Clear();
        for (int i = 0; i < Steps.Length; i++)
        {
            var number = _look.Text($"{i + 1}", "CaptionStrong", i == current ? "OnAccent" : i < current ? "OkInk" : "Secondary");
            var box = Look.Dot(18, _look.Brush(i == current ? "Accent" : i < current ? "OkBackground" : "Fill2"), number);
            box.CornerRadius = Look.Radius;
            var step = Look.Line(6, box, _look.Text(_text(Steps[i]), "CaptionStrong", i == current ? "Label" : "Secondary"));
            AutomationProperties.SetAutomationId(step, $"organize.step[{i}]");
            _steps.Children.Add(step);
        }
        PlaceSteps(_steps.ActualWidth);
    }

    private void PlaceSteps(double width)
    {
        int columns = width is > 0 and < 340 ? 2 : Steps.Length;
        for (int i = 0; i < _steps.Children.Count; i++)
        {
            Grid.SetColumn((FrameworkElement)_steps.Children[i], i % columns);
            Grid.SetRow((FrameworkElement)_steps.Children[i], i / columns);
        }
    }

    private void Top(OrganizePage page)
    {
        Sheet.Body.Children.Add(Sheet.Heading(page.Title));
        if (page.Detail is { } detail) Sheet.Body.Children.Add(Sheet.Text(detail, "Body", "Secondary"));
    }

    private void Problem(OrganizePage page)
    {
        if (page.Problem is { } problem) Sheet.Body.Children.Add(Sheet.Problem(problem));
    }

    // ----- 1 -----

    private void Choose(OrganizePage page)
    {
        Top(page);
        foreach (var choice in page.Choices)
        {
            var title = Look.Line(6, [_look.Text(choice.Title, "BodyStrong"), .. choice.Badges.Select(badge => _look.Pill(badge, _look.Brush("Fill2"), _look.Brush("Secondary")))]);
            var radio = new RadioButton
            {
                GroupName = "organize", IsChecked = choice.Layout == page.Target, IsEnabled = choice.IsEnabled,
                Content = new StackPanel { Spacing = 3, Children = { title, Sheet.Text(choice.Detail, "Caption", "Secondary") } },
            };
            AutomationProperties.SetName(radio, string.Join(", ", [choice.Title, .. choice.Badges, choice.Detail]));
            AutomationProperties.SetAutomationId(radio, $"organize.choice[{_choices.Count}]");
            radio.Checked += (_, _) => _session.Choose(choice.Layout);
            var card = new Border { Child = radio, CornerRadius = Look.Radius, MinHeight = 68, Opacity = choice.IsEnabled ? 1 : .6 };
            Style(card, choice.Layout == page.Target);
            _choices.Add(choice.Layout, card);
            Sheet.Body.Children.Add(card);
        }
        if (page.IsLoading) Sheet.Body.Children.Add(Sheet.Waiting(_text("loading_1a875c")));
        Problem(page);
        _next = Sheet.Command(_text("continue_41bb61"), _session.Continue, primary: true, page.CanContinue);
        Sheet.Buttons(2, _next, Sheet.Command(_text("cancel_60cfce"), _session.Dismiss));
    }

    /// <summary>The thicker edge takes its room from the padding: nothing moves.</summary>
    private void Style(Border card, bool chosen)
    {
        double edge = chosen ? 2 : 1;
        (card.Background, card.BorderBrush) = (_look.Brush(chosen ? "Selection" : "Surface"), _look.Brush(chosen ? "Accent" : "Hairline"));
        (card.BorderThickness, card.Padding) = (new Thickness(edge), new Thickness(14 - edge, 10 - edge, 14 - edge, 10 - edge));
    }

    // ----- 2 -----

    private void Preview(OrganizePage page)
    {
        Top(page);
        if (page.PlanId is not null) Sheet.Body.Children.Add(Trees(page));
        else if (page.IsLoading) Sheet.Body.Children.Add(Sheet.Waiting(_text("preparing_the_preview_b5d22c")));
        foreach (string note in page.Notes) Sheet.Body.Children.Add(Sheet.Text(note, "Caption", "Secondary"));
        Problem(page);

        string name = _text("also_move_files_with_your_notes_593553"), detail = _text("your_files_stay_where_you_put_them_anyway_ffca29");
        var edited = new ToggleSwitch { IsOn = page.MovesEditedFiles, OnContent = "", OffContent = "", MinWidth = 0, Margin = new Thickness(0, 0, -12, 0) };
        AutomationProperties.SetName(edited, name);
        AutomationProperties.SetHelpText(edited, detail);
        AutomationProperties.SetAutomationId(edited, "organize.moveEdited");
        edited.Toggled += (_, _) => _session.MoveEditedFiles(edited.IsOn);
        Sheet.Body.Children.Add(Look.Row(12, null, new StackPanel { Spacing = 2, Children = { Sheet.Text(name, "BodyStrong"), Sheet.Text(detail, "Caption", "Secondary") } }, edited));

        Sheet.Buttons(2, Sheet.Command(page.ApplyText, _session.Apply, primary: true, page.CanApply),
            Sheet.Command(_text("cancel_60cfce"), _session.Dismiss), Sheet.Command(_text("back_bb3730"), _session.Back));
    }

    /// <summary>«Adesso» → «Dopo», one over the other where there is no room.</summary>
    private Grid Trees(OrganizePage page)
    {
        var (before, after) = (Tree(_text("current_182a1b"), page.Before, 0), Tree(_text("after_e0d5fc"), page.After, 1));
        var arrow = Look.Icon("\uE72A", 12, _look.Brush("Secondary"));
        AutomationProperties.SetAccessibilityView(arrow, AccessibilityView.Raw);
        var trees = new Grid
        {
            RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } },
            ColumnDefinitions = { new(), new() { Width = new GridLength(36) }, new() { Width = new GridLength(1.35, GridUnitType.Star) } }, Children = { before, arrow, after },
        };
        Grid.SetColumn(arrow, 1);
        Grid.SetColumn(after, 2);
        trees.SizeChanged += (_, e) =>
        {
            bool stacked = e.NewSize.Width < 440;
            if (stacked == (Grid.GetRow(after) == 1)) return;
            (trees.ColumnDefinitions[1].Width, trees.ColumnDefinitions[2].Width) = stacked ? (new GridLength(0), new GridLength(0)) : (new GridLength(36), new GridLength(1.35, GridUnitType.Star));
            trees.RowSpacing = stacked ? 8 : 0;
            Grid.SetColumn(after, stacked ? 0 : 2);
            Grid.SetRow(after, stacked ? 1 : 0);
            arrow.Visibility = stacked ? Visibility.Collapsed : Visibility.Visible;
        };
        return trees;
    }

    private Border Tree(string title, Values<OrganizeFolder> folders, int index)
    {
        var rows = new ItemsRepeater { ItemsSource = folders, ItemTemplate = new RowFactory(folder => Folder((OrganizeFolder)folder)), Layout = new StackLayout { Spacing = 6 } };
        AutomationProperties.SetName(rows, title);
        var tree = new Border
        {
            Background = _look.Brush("Fill"), CornerRadius = Look.Radius, Padding = new Thickness(12, 10, 12, 10), VerticalAlignment = VerticalAlignment.Top,
            Child = new StackPanel { Spacing = 6, Children = { _look.Text(title, "CaptionStrong", "Secondary"), rows } },
        };
        AutomationProperties.SetAutomationId(tree, $"organize.tree[{index}]");
        return tree;
    }

    private StackPanel Folder(OrganizeFolder folder)
    {
        var rows = new StackPanel { Spacing = 3, Children = { Look.Row(6, Look.Icon("\uE8B7", 12, _look.Brush("Secondary")), _look.Text(folder.Name, "CaptionStrong"), _look.Text(folder.Count, "Caption", "Secondary")) } };
        ToolTipService.SetToolTip(rows, folder.Name);
        foreach (var file in folder.Files) Under(file.Name, file.IsMoved ? "NewInk" : "Secondary");
        if (folder.More is { } more) Under(more, "Secondary");
        return rows;

        void Under(string text, string ink)
        {
            var line = _look.Text(text, "Caption", ink);
            line.Margin = new Thickness(20, 0, 0, 0);
            rows.Children.Add(line);
        }
    }

    // ----- 3 and 4 -----

    private void End(OrganizePage page)
    {
        bool moving = page.Step == OrganizeSheetStep.Moving;
        FrameworkElement mark = moving
            ? new ProgressRing { Width = 44, Height = 44 }
            : Look.Dot(44, _look.Brush("Ok"), Look.Check(20, _look.IsContrast ? _look.OnFill : _look.Brush("OnAccent")));
        AutomationProperties.SetAccessibilityView(mark, AccessibilityView.Raw);
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        var words = new StackPanel { Spacing = 10, Margin = new Thickness(0, 12, 0, 4), Children = { mark, Middle(Sheet.Heading(page.Title)), Middle(Sheet.Text(page.Detail ?? "", "Body", "Secondary")) } };
        if (moving)
        {
            _bar = new ProgressBar { Maximum = 1, Value = page.Progress, MaxWidth = 320, HorizontalAlignment = HorizontalAlignment.Stretch };
            AutomationProperties.SetName(_bar, _text("progress_bd7c8a"));
            AutomationProperties.SetAutomationId(_bar, "organize.progress");
            words.Children.Add(_bar);
            words.Children.Add(Middle(Sheet.Text(_text("you_can_close_this_window_and_keep_using_beepbar_95761f"), "Body", "Secondary")));
        }
        Sheet.Body.Children.Add(words);
        Problem(page);
        if (moving) Sheet.Buttons(1, Sheet.Command(_text("continue_in_background_feb283"), _session.Dismiss));
        else Sheet.Buttons(2, Sheet.Command(_text("done_edec9e"), _session.Dismiss, primary: true), Sheet.Command(_text("ShellShowInExplorer"), _session.ShowFolder),
            Sheet.Command(_text("undo_524dfc"), _session.Undo, enabled: page.CanUndo));

        static TextBlock Middle(TextBlock text)
        {
            (text.TextAlignment, text.HorizontalAlignment, text.MaxWidth) = (TextAlignment.Center, HorizontalAlignment.Center, 440);
            return text;
        }
    }
}
