#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private FrameworkElement BuildOrganizeWizard(Course course, int initialStep, Action close, bool restore = false)
    {
        int step = Math.Clamp(initialStep, 1, 4);
        var current = CurrentLayout(course);
        var selected = restore || (step == 1 && current != PreviewCourseLayout.WeBeep) ? PreviewCourseLayout.WeBeep
            : course.CourseId == 101 ? PreviewCourseLayout.Module : PreviewCourseLayout.Week;
        bool moveEdited = true;
        bool applied = false;
        bool visible = true;
        Action? undo = null;
        var files = CourseMaterialFixtures(course)
            .Where(f => !materialEdits.IsExcluded(MaterialId(course.CourseId, f))).ToArray();
        var originalFolders = files.ToDictionary(f => f, f => materialEdits.Folder(MaterialId(course.CourseId, f)));
        var root = new Border
        {
            MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Stretch, CornerRadius = Radius,
            Background = Brush(navigation.RequestedTheme == ElementTheme.Dark ? "BbSurface2Brush" : "BbLayerSolidBrush"),
            BorderBrush = Brush("BbHairlineBrush"),
            BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(root, "course.organize");
        AutomationProperties.SetName(root, S("organize_folders_f7aa25"));
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Child = layout;
        var steps = new Grid { ColumnSpacing = 18, RowSpacing = 6, Margin = new Thickness(24, 28, 24, 12) };
        steps.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        steps.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (int i = 0; i < 4; i++) steps.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        steps.SizeChanged += (_, e) => PlaceSteps(e.NewSize.Width);
        var content = new StackPanel { Spacing = 12 };
        var scroll = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Margin = new Thickness(24, 0, 24, 0) };
        Grid.SetRow(scroll, 1);
        var footer = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        var footerBox = new Border { Background = Brush("BbFill2Brush"), Padding = new Thickness(24),
            BorderThickness = new Thickness(0, 1, 0, 0), BorderBrush = Brush("BbHairlineBrush"),
            Margin = new Thickness(0, 12, 0, 0), Child = footer };
        AutomationProperties.SetAutomationId(steps, "course.organize.steps");
        AutomationProperties.SetAutomationId(scroll, "course.organize.body");
        AutomationProperties.SetAutomationId(footerBox, "course.organize.footer");
        Grid.SetRow(footerBox, 2);
        layout.Children.Add(steps);
        layout.Children.Add(scroll);
        layout.Children.Add(footerBox);
        root.Unloaded += (_, _) => visible = false;

        string Label(PreviewCourseLayout mode) => mode switch
        {
            PreviewCourseLayout.Module => S("by_module_03cd4d"),
            PreviewCourseLayout.Week => S("by_week_8029b1"),
            _ => S("as_on_webeep_da76ef"),
        };
        string Destination(CourseMaterial file) => file.Folder == "I tuoi file" || (!moveEdited && file.State == "mine")
            ? originalFolders[file] : PlannedFolder(course, file, selected);
        int Moved() => files.Count(f => originalFolders[f] != Destination(f));
        TextBlock Wrap(string value, string style, bool secondary = false)
        {
            var text = Text(value, style, secondary);
            text.TextWrapping = TextWrapping.Wrap;
            return text;
        }
        void Heading(string text)
        {
            content.Children.Add(Wrap(text, "BbDialogTitleTextStyle"));
        }
        Button ButtonFor(string title, Action action, string id, bool primary = false)
        {
            var button = new Button { Content = Wrap(title, "BbBodyStrongTextStyle"), MinHeight = 32, Padding = new Thickness(8, 4, 8, 4),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Background = Brush(primary ? "BbAccentBrush" : "BbSurface2Brush"),
                Foreground = Brush(primary ? "BbOnAccentBrush" : "BbLabelBrush") };
            ((TextBlock)button.Content).Foreground = button.Foreground;
            ((TextBlock)button.Content).TextAlignment = TextAlignment.Center;
            AutomationProperties.SetAutomationId(button, $"course.organize.{id}");
            AutomationProperties.SetName(button, title);
            button.Click += (_, _) => action();
            return button;
        }
        void StartApply()
        {
            step = 3;
            Draw();
            _ = CompleteSoon();
        }
        async Task CompleteSoon()
        {
            if (!organizingCourses.Add(course.CourseId)) return;
            try
            {
                await Task.Delay(1600);
                undo = ApplyFolderOrganization(course, selected, moveEdited, files);
                step = 4;
                if (visible) Draw();
            }
            catch (InvalidOperationException ex)
            {
                step = 2;
                if (!visible) return;
                Draw();
                content.Children.Add(Wrap(ex.Message, "BbBodyTextStyle"));
            }
            finally { organizingCourses.Remove(course.CourseId); }
        }
        void SetFooter(params Button[] commands)
        {
            footer.ColumnDefinitions.Clear();
            footer.RowDefinitions.Clear();
            foreach (var (command, i) in commands.Select((command, i) => (command, i)))
            {
                footer.ColumnDefinitions.Add(new ColumnDefinition { Width = i == 2 ? GridLength.Auto : new GridLength(1, GridUnitType.Star) });
                Grid.SetColumn(command, i);
                footer.Children.Add(command);
            }
        }
        void PlaceSteps(double available)
        {
            int columns = available > 0 && available < 340 ? 2 : 4;
            for (int i = 0; i < steps.Children.Count; i++)
            {
                var part = (FrameworkElement)steps.Children[i];
                Grid.SetColumn(part, i % columns);
                Grid.SetRow(part, i / columns);
            }
        }
        void Draw()
        {
            steps.Children.Clear();
            content.Children.Clear();
            footer.Children.Clear();
            foreach (var (key, index) in new[] { "choose_b34480", "preview_5419f1", "moving_c45bfc", "done_124266" }.Select((key, i) => (key, i + 1)))
            {
                var part = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                var number = new Border { Width = 18, Height = 18, CornerRadius = Radius,
                    Background = Brush(index == step ? "BbAccentBrush" : index < step ? "BbOkBackgroundBrush" : "BbFill2Brush"),
                    Child = Text(index.ToString(), "BbCaptionStrongTextStyle",
                        color: index == step ? "BbOnAccentBrush" : index < step ? "BbOkInkBrush" : "BbSecondaryBrush") };
                ((TextBlock)number.Child).HorizontalAlignment = HorizontalAlignment.Center;
                ((TextBlock)number.Child).VerticalAlignment = VerticalAlignment.Center;
                part.Children.Add(number);
                part.Children.Add(Text(S(key), "BbCaptionStrongTextStyle", secondary: index != step));
                steps.Children.Add(part);
            }
            PlaceSteps(steps.ActualWidth);
            var cancel = ButtonFor(S("cancel_60cfce"), close, "cancel");
            if (step == 1)
            {
                Heading(Format("how_do_you_want_to_organize_s_folders_76e14d", course.ShortName));
                content.Children.Add(Wrap(S("webeep_splits_files_into_the_sections_of_the_cou_a83587"), "BbBodyTextStyle", true));
                var next = ButtonFor(S("continue_41bb61"), () => { step = 2; Draw(); }, "next", true);
                next.IsEnabled = selected != current;
                var choices = new Dictionary<PreviewCourseLayout, Border>();
                foreach (var mode in new[] { PreviewCourseLayout.Module, PreviewCourseLayout.Week, PreviewCourseLayout.WeBeep })
                {
                    if (mode == PreviewCourseLayout.Module && course.CourseId != 101) continue;
                    string sub = mode switch
                    {
                        PreviewCourseLayout.Module => Format("as_in_the_course_programme_1e4c5a", "1 · Algebra lineare e SVD, 2 · Ottimizzazione, 3 · Reti neurali"),
                        PreviewCourseLayout.Week => S("one_folder_per_week_of_lessons_handy_for_reviewi_6e1a7b"),
                        _ => S("the_sections_of_the_course_page_797108"),
                    };
                    var choiceTitle = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    choiceTitle.Children.Add(Wrap(Label(mode), "BbBodyStrongTextStyle"));
                    if (mode == PreviewCourseLayout.Module)
                        choiceTitle.Children.Add(Badge(S("recommended_a58497"), "BbFill2Brush", "BbSecondaryBrush"));
                    if (mode == current)
                        choiceTitle.Children.Add(Badge(S("now_f80d04"), "BbFill2Brush", "BbSecondaryBrush"));
                    var radio = new RadioButton { GroupName = "organize-layout", IsChecked = selected == mode,
                        Content = new StackPanel { Spacing = 3, Children =
                        {
                            choiceTitle,
                            Wrap(sub, "BbCaptionTextStyle", true)
                        } } };
                    var choice = Surface(radio, $"course.organize.choice.{mode}", new Thickness(14, 12, 14, 12));
                    choices.Add(mode, choice);
                    styleChoice(choice, selected == mode);
                    radio.Checked += (_, _) =>
                    {
                        selected = mode;
                        next.IsEnabled = selected != current;
                        foreach (var item in choices) styleChoice(item.Value, item.Key == selected);
                    };
                    content.Children.Add(choice);
                }
                SetFooter(next, cancel);

                void styleChoice(Border item, bool active)
                {
                    item.MinHeight = 68;
                    item.Background = Brush(active ? "BbSelectionBrush" : "BbSurfaceBrush");
                    item.CornerRadius = Radius;
                    item.BorderThickness = new Thickness(active ? 2 : 1);
                    item.BorderBrush = Brush(active ? "BbAccentBrush" : "BbHairlineBrush");
                }
            }
            else if (step == 2)
            {
                Heading(S("preview_93393c").TrimEnd() + " " + Label(selected).ToLower(culture));
                bool italian = culture.TwoLetterISOLanguageName == "it";
                content.Children.Add(Wrap(italian
                    ? $"{Moved()} di {files.Length} file cambiano cartella. Nessun file viene riscaricato e restano tutti sincronizzati."
                    : $"{Moved()} of {files.Length} files change folders. The files stay synced and are not downloaded again.", "BbBodyTextStyle", true));
                var trees = new Grid { ColumnSpacing = 8 };
                trees.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                trees.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
                trees.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.35, GridUnitType.Star) });
                FrameworkElement Tree(string title, bool after)
                {
                    var tree = new StackPanel { Spacing = 3 };
                    tree.Children.Add(Text(title, "BbCaptionStrongTextStyle", true));
                    var groups = files.GroupBy(f => after ? Destination(f) : originalFolders[f]);
                    if (after && selected == PreviewCourseLayout.Module)
                        groups = groups.OrderBy(group => group.Key, StringComparer.Create(culture, true));
                    if (after && selected == PreviewCourseLayout.Week)
                        groups = groups.OrderBy(group => group.Key == "Esami" ? 1 : group.Key == "I tuoi file" ? 2 : 0)
                            .ThenBy(group => group.Min(f => f.Date));
                    foreach (var group in groups)
                    {
                        var entry = TrayRow(new SymbolIcon(Symbol.Folder) { Width = 12 },
                            Text(group.Key, "BbCaptionStrongTextStyle"), Text(Count("files_edab2b", group.Count()),
                                "BbCaptionTextStyle", secondary: true), 16);
                        tree.Children.Add(entry);
                        if (after)
                        {
                            foreach (var f in group.Take(3))
                            {
                                var id = MaterialId(course.CourseId, f);
                                var name = Text("    " + materialEdits.Name(id), "BbCaptionTextStyle", true);
                                if (originalFolders[f] != group.Key) name.Foreground = Brush("BbNewInkBrush");
                                tree.Children.Add(name);
                            }
                            if (group.Count() > 3) tree.Children.Add(Text($"    {Format("more_26a3ad", group.Count() - 3)}", "BbCaptionTextStyle", true));
                        }
                    }
                    return new Border { Child = tree, Background = Brush("BbFillBrush"), CornerRadius = Radius,
                        Padding = new Thickness(12, 10, 12, 10), VerticalAlignment = VerticalAlignment.Top };
                }
                var before = Tree(S("now_f80d04"), false);
                var arrow = Text("→", "BbBodyTextStyle", true);
                arrow.VerticalAlignment = VerticalAlignment.Center;
                var after = Tree(S("after_e0d5fc"), true);
                Grid.SetColumn(arrow, 1);
                Grid.SetColumn(after, 2);
                trees.Children.Add(before); trees.Children.Add(arrow); trees.Children.Add(after);
                trees.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                trees.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                trees.SizeChanged += (_, e) =>
                {
                    bool stacked = e.NewSize.Width < 440;
                    trees.ColumnSpacing = stacked ? 0 : 8;
                    trees.RowSpacing = stacked ? 8 : 0;
                    trees.ColumnDefinitions[1].Width = new GridLength(stacked ? 0 : 20);
                    trees.ColumnDefinitions[2].Width = stacked ? new GridLength(0) : new GridLength(1.35, GridUnitType.Star);
                    Grid.SetColumn(after, stacked ? 0 : 2);
                    Grid.SetRow(after, stacked ? 1 : 0);
                    arrow.Visibility = stacked ? Visibility.Collapsed : Visibility.Visible;
                };
                content.Children.Add(trees);
                string notesLabel = S("also_move_files_with_your_notes_593553");
                var notes = new ToggleSwitch { IsOn = moveEdited, MinWidth = 0, OnContent = "", OffContent = "",
                    VerticalAlignment = VerticalAlignment.Center };
                AutomationProperties.SetName(notes, notesLabel);
                notes.Toggled += (_, _) => { moveEdited = notes.IsOn; Draw(); };
                var notesText = new StackPanel { Spacing = 2 };
                notesText.Children.Add(Wrap(notesLabel, "BbBodyStrongTextStyle"));
                notesText.Children.Add(Wrap(S("your_files_stay_where_you_put_them_anyway_ffca29"), "BbCaptionTextStyle", true));
                content.Children.Add(TrayRow(null, notesText, notes, 32));
                var back = ButtonFor(S("back_bb3730"), () => { step = 1; Draw(); }, "back");
                SetFooter(ButtonFor(S(selected == PreviewCourseLayout.WeBeep ? "restore_b3e6c2" : "organize_538a0f"), StartApply, "apply", true),
                    cancel, back);
            }
            else
            {
                bool moving = step == 3;
                var done = new StackPanel { Spacing = 10, Margin = new Thickness(0, 12, 0, 4) };
                const double markSize = 44;
                done.Children.Add(new Border
                {
                    Width = markSize, Height = markSize, CornerRadius = new CornerRadius(markSize / 2),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Background = Brush(moving ? "BbNewBackgroundBrush" : "BbOkBrush"),
                    BorderBrush = Brush(moving ? "BbNewBrush" : "BbOkBrush"),
                    BorderThickness = new Thickness(moving ? 3 : 0),
                    Child = moving ? null : new FontIcon { Glyph = "\uE73E",
                        FontSize = (double)Application.Current.Resources["BbTypeDialogTitleSize"], Foreground = Brush("BbOnAccentBrush") },
                });
                bool italian = culture.TwoLetterISOLanguageName == "it";
                string completed = italian ? $"{Moved()} file organizzati {Label(selected).ToLower(culture)}"
                    : $"{Moved()} files organized {Label(selected).ToLower(culture)}";
                var title = Wrap(step == 3 ? S("moving_the_files_6881f4") :
                    selected == PreviewCourseLayout.WeBeep ? Format("follows_webeep_again_54f569", course.ShortName) : completed, "BbDialogTitleTextStyle");
                title.TextAlignment = TextAlignment.Center;
                done.Children.Add(title);
                string progress = italian ? $"Sposto {Moved()} file di {course.ShortName} nelle nuove cartelle." :
                    $"Moving {Moved()} {course.ShortName} files to their new folders.";
                var summary = Wrap(step == 3 ? progress : selected == PreviewCourseLayout.WeBeep
                    ? S("the_folders_are_the_sections_of_the_course_page_01e900")
                    : S("new_files_from_webeep_land_in_the_right_folder_o_3a9393"), "BbBodyTextStyle", true);
                summary.MaxWidth = 440;
                summary.TextAlignment = TextAlignment.Center;
                done.Children.Add(summary);
                if (step == 3)
                {
                    var bar = new Grid { Height = 4, MaxWidth = 320, Background = Brush("BbFill2Brush"), CornerRadius = Radius };
                    bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(62, GridUnitType.Star) });
                    bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(38, GridUnitType.Star) });
                    bar.Children.Add(new Border { Background = Brush("BbNewBrush"), CornerRadius = Radius });
                    AutomationProperties.SetName(bar, S("progress_bd7c8a"));
                    done.Children.Add(bar);
                    var backgroundHint = Wrap(S("you_can_close_this_window_and_keep_using_beepbar_95761f"), "BbBodyTextStyle", true);
                    backgroundHint.TextAlignment = TextAlignment.Center;
                    done.Children.Add(backgroundHint);
                }
                content.Children.Add(done);
                if (step == 3) SetFooter(ButtonFor(S("continue_in_background_feb283"), close, "background"));
                else
                {
                    var finish = ButtonFor(S("done_edec9e"), close, "finish", true);
                    var folder = ButtonFor(italian ? "Mostra in Esplora file" : "Show in File Explorer", async () =>
                    {
                        close();
                        await ShowCourseFolder(course, courseMore);
                    }, "folder");
                    if (undo is null) SetFooter(finish, folder);
                    else SetFooter(finish, folder, ButtonFor(S("undo_524dfc"), () => { undo(); close(); }, "undo"));
                }
            }
        }
        Draw();
        if (step == 4)
        {
            root.Loaded += (_, _) =>
            {
                if (applied) return;
                undo = ApplyFolderOrganization(course, selected, moveEdited, files);
                applied = true;
                Draw();
            };
        }
        else if (step == 3 && !capturePlayer) root.Loaded += (_, _) => _ = CompleteSoon();
        return root;
    }
}
#endif
