#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum CourseMenuBoard { None, Course, File }
    private const double CourseMenuWidth = 292;
    private const double FileMenuWidth = 260;
    private CourseMenuBoard courseMenuBoard;
    private readonly Dictionary<long, int> courseHues = [];
    private readonly Dictionary<long, Border> courseSwatches = [];
    private readonly Dictionary<long, string> courseFolderAliases = [];
    private readonly StackPanel courseToolbar = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    private readonly Button courseMore = new() { Content = new SymbolIcon(Symbol.More) };
    private long? toolbarCourse;

    private string PreviewCoursePath(Course course)
    {
        string documents = culture.TwoLetterISOLanguageName == "it" ? "Documenti" : "Documents";
        return $@"{documents}\Polimi\{courseFolderAliases.GetValueOrDefault(course.CourseId, course.ShortName)}";
    }

    private void DrawCourseToolbar(Course? course)
    {
        if (toolbarCourse == course?.CourseId) return;
        toolbarCourse = course?.CourseId;
        courseToolbar.Children.Clear();
        courseMore.Visibility = course is null ? Visibility.Collapsed : Visibility.Visible;
        if (course is null) return;
        var organize = new Button { Content = S("organize_538a0f") };
        organize.Click += async (_, _) => await ShowCourseFolder(course, organize, organizing: true);
        var openFolder = new Button { Content = S("open_folder_b4b8f7") };
        openFolder.Click += async (_, _) => await ShowCourseFolder(course, openFolder);
        AutomationProperties.SetAutomationId(courseMore, "course.toolbar.more");
        AutomationProperties.SetName(courseMore, course.Name);
        courseMore.Flyout = MenuFlyoutWith(close => BuildCourseMenu(course, courseMore, close, includeOrganizer: true));
        courseToolbar.Children.Add(organize);
        courseToolbar.Children.Add(openFolder);
    }

    private Flyout MenuFlyoutWith(Func<Action, FrameworkElement> build)
    {
        var flyout = new Flyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft };
        // Build on open so the selection, destination list and disabled commands use current fixture state.
        flyout.Opening += (_, _) =>
        {
            var menu = build(flyout.Hide);
            if (navigation.XamlRoot is { } xamlRoot) menu.MaxHeight = Math.Max(0, xamlRoot.Size.Height - 24);
            flyout.Content = menu;
        };
        return flyout;
    }

    private Border BuildCourseMenu(Course course, FrameworkElement anchor, Action close, bool includeOrganizer = false)
    {
        var items = new StackPanel();
        items.Children.Add(MenuButton(Symbol.OpenPane, S("open_50fe3c"), () => { close(); SelectCourse(course.CourseId); }));
        items.Children.Add(MenuButton(Symbol.Folder, S("open_folder_b4b8f7"), async () => { close(); await ShowCourseFolder(course, anchor); }));
        items.Children.Add(MenuButton(Symbol.Sync, S("sync_only_this_course_35cab9"), null));
        items.Children.Add(MenuButton(Symbol.World, S("open_on_webeep_e1842d"), null));
        items.Children.Add(MenuSeparator());
        items.Children.Add(MenuButton(Symbol.Edit, S("rename_folder_2b27c5"), async () => { close(); await RenameCourseFolder(course, anchor); }));
        if (includeOrganizer)
            items.Children.Add(MenuButton(Symbol.MoveToFolder, S("organize_folders_4e1909"), async () => { close(); await ShowCourseFolder(course, anchor, organizing: true); }));
        items.Children.Add(MenuHeading(S("colour_397c5f")));
        var swatches = new Grid { ColumnSpacing = 7, RowSpacing = 6, Padding = new Thickness(8, 2, 8, 8) };
        for (int i = 0; i < 10; i++)
        {
            int hue = i;
            const double swatchSize = 20;
            swatches.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            bool selected = courseHues.GetValueOrDefault(course.CourseId, course.HueIndex) == hue;
            var dot = new Button
            {
                Background = Brush($"BbCourse{hue + 1:00}Brush"), Content = selected ? "✓" : null,
                Padding = new Thickness(0), Width = swatchSize, Height = swatchSize, CornerRadius = new CornerRadius(swatchSize / 2),
                BorderThickness = new Thickness(selected ? 1 : 0), BorderBrush = Brush("BbLabelBrush"),
            };
            AutomationProperties.SetName(dot, $"{S("colour_397c5f")} {hue + 1}");
            dot.Click += (_, _) =>
            {
                close();
                courseHues[course.CourseId] = hue;
                if (courseSwatches.TryGetValue(course.CourseId, out var sidebar)) sidebar.Background = Brush(CourseColor(course));
                Render();
            };
            Grid.SetColumn(dot, i);
            swatches.Children.Add(dot);
        }
        items.Children.Add(swatches);
        items.Children.Add(MenuSeparator());
        items.Children.Add(MenuButton(Symbol.Remove, S("stop_syncing_296b92"), null));
        return PreviewMenuSurface(items, "course.contextMenu", CourseMenuWidth);
    }

    private Border BuildFileMenu(Course course, CourseMaterial file, CourseMaterial[] files, FrameworkElement anchor,
        Action close, Func<Task> preview, Action rename, Func<Task> trash)
    {
        var id = MaterialId(course.CourseId, file);
        var items = new StackPanel();
        items.Children.Add(MenuButton(Symbol.Preview, S("preview_5419f1"), async () => { close(); await preview(); }));
        items.Children.Add(MenuButton(Symbol.OpenFile, S("open_50fe3c"), async () => { close(); await preview(); }));
        items.Children.Add(MenuButton(Symbol.Folder, S("open_folder_b4b8f7"), async () => { close(); await ShowCourseFolder(course, anchor); }));
        items.Children.Add(MenuSeparator());
        items.Children.Add(MenuButton(Symbol.Edit, S("rename_4133b8"), () => { close(); rename(); }));
        items.Children.Add(MenuHeading(S("move_to_21a374")));
        string currentFolder = materialEdits.Folder(id);
        foreach (string folder in files.Select(item => materialEdits.Folder(MaterialId(course.CourseId, item))).Distinct()
            .Where(folder => folder != currentFolder))
        {
            items.Children.Add(MenuButton(Symbol.Folder, folder, async () =>
            {
                close();
                if (HasMaterialNameInFolder(id, folder, materialEdits.Name(id), files))
                {
                    await ShowCourseMessage(anchor, S("move_to_21a374"), S("an_item_with_this_name_already_exists_3e6764"));
                    return;
                }
                materialEdits.Move(id, folder);
                var destination = (course.CourseId, folder);
                if (folder == "Esami" && materialsFilter == MaterialsFilter.All && filter.Length == 0) toggledCourseFolders.Add(destination);
                else toggledCourseFolders.Remove(destination);
                materialNotice = new(course.CourseId, $"{materialEdits.Name(id)} → {folder}", new(id, null, currentFolder));
                RenderCourse(course);
            }));
        }
        items.Children.Add(MenuSeparator());
        items.Children.Add(MenuButton(Symbol.Copy, S("copy_path_9fac60"), () =>
        {
            var data = new DataPackage();
            data.SetText($@"{PreviewCoursePath(course)}\{materialEdits.Folder(id)}\{materialEdits.Name(id)}");
            Clipboard.SetContent(data);
            close();
        }));
        items.Children.Add(MenuButton(Symbol.Delete, S("move_to_trash_c226bf"), async () => { close(); await trash(); }));
        return PreviewMenuSurface(items, "course.materials.contextMenu", FileMenuWidth);
    }

    private Border PreviewMenuSurface(StackPanel items, string id, double width)
    {
        var scroll = new ScrollViewer { Content = items, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var panel = Surface(scroll, id, new Thickness(4));
        panel.Background = Brush("BbLayerSolidBrush");
        panel.Width = width;
        return panel;
    }

    private Button MenuButton(Symbol icon, string label, Action? invoke)
    {
        var words = Text(label, "BbBodyTextStyle", secondary: invoke is null);
        var button = new Button
        {
            Content = TrayRow(new SymbolIcon(icon) { Width = 18 }, words, null, 36),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(10, 0, 10, 0), BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent), IsEnabled = invoke is not null,
        };
        AutomationProperties.SetName(button, label);
        if (invoke is not null) button.Click += (_, _) => invoke();
        return button;
    }

    private Border MenuSeparator() => new() { Height = 1, Margin = new Thickness(5, 3, 5, 3), Background = Brush("BbHairlineBrush") };

    private TextBlock MenuHeading(string title)
    {
        var heading = Text(title, "BbCaptionStrongTextStyle", secondary: true);
        heading.Margin = new Thickness(10, 7, 0, 4);
        return heading;
    }

    private Task ShowCourseFolder(Course course, FrameworkElement anchor, bool organizing = false)
    {
        var folders = CourseMaterialFixtures(course).Select(file => materialEdits.Folder(MaterialId(course.CourseId, file))).Distinct();
        string path = PreviewCoursePath(course);
        return ShowCourseMessage(anchor, S(organizing ? "organize_folders_4e1909" : "course_folder_b6afcc"),
            $"{path}\n\n{string.Join("\n", folders)}");
    }

    private async Task ShowCourseMessage(FrameworkElement anchor, string title, string message)
    {
        if (materialDialogOpen || anchor.XamlRoot is not { } xamlRoot) return;
        materialDialogOpen = true;
        try
        {
            var dialog = new ContentDialog { XamlRoot = xamlRoot, Title = title, Content = message, CloseButtonText = S("close_c35e5c") };
            await dialog.ShowAsync();
        }
        finally { materialDialogOpen = false; }
    }

    private async Task RenameCourseFolder(Course course, FrameworkElement anchor)
    {
        if (materialDialogOpen || anchor.XamlRoot is not { } xamlRoot) return;
        materialDialogOpen = true;
        try
        {
            var input = new TextBox { Text = courseFolderAliases.GetValueOrDefault(course.CourseId, course.ShortName) };
            var dialog = new ContentDialog
            {
                XamlRoot = xamlRoot, Title = S("rename_folder_2b27c5"), Content = input,
                PrimaryButtonText = S("rename_4133b8"), CloseButtonText = S("undo_524dfc"),
            };
            dialog.PrimaryButtonClick += (_, e) =>
            {
                string proposed = input.Text.Trim();
                if (!ValidMaterialName(proposed) || fixture.Cards.Any(other => other.CourseId != course.CourseId &&
                    string.Equals(courseFolderAliases.GetValueOrDefault(other.CourseId, other.ShortName), proposed, StringComparison.OrdinalIgnoreCase)))
                {
                    e.Cancel = true;
                    input.Header = S(ValidMaterialName(proposed) ? "an_item_with_this_name_already_exists_3e6764" : "rename_failed_cf5a5c");
                    return;
                }
                courseFolderAliases[course.CourseId] = proposed;
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary) { SelectCourse(course.CourseId); }
        }
        finally { materialDialogOpen = false; }
    }

    private void AddCourseMenuCapture(Grid root)
    {
        if (courseMenuBoard == CourseMenuBoard.None) return;
        var canvas = new Canvas { Background = new SolidColorBrush(Colors.Transparent) };
        Border menu;
        double x, y;
        if (courseMenuBoard == CourseMenuBoard.Course)
        {
            var course = fixture.Cards.LastOrDefault(item => item.ShortName == "NMPDE") ?? fixture.Cards[0];
            menu = BuildCourseMenu(course, canvas, close: () => canvas.Visibility = Visibility.Collapsed);
            (x, y) = (94, 214);
        }
        else
        {
            Course course = fixture.Cards[0];
            var files = CourseMaterialFixtures(course);
            var file = files.FirstOrDefault(item => item.Name.StartsWith("Lecture 22", StringComparison.Ordinal)) ?? files[0];
            var id = MaterialId(course.CourseId, file);
            menu = BuildFileMenu(course, file, files, canvas, close: () => canvas.Visibility = Visibility.Collapsed,
                () => OpenCourseMaterialPreview(file, root), () => BeginMaterialRename(course, id),
                () => RequestMaterialTrash(course, id, root));
            (x, y) = (844, 338);
        }
        void Place()
        {
            if (root.ActualHeight > 16) menu.MaxHeight = root.ActualHeight - 16;
            Canvas.SetLeft(menu, Math.Clamp(x, 8, Math.Max(8, root.ActualWidth - menu.Width - 8)));
            Canvas.SetTop(menu, Math.Clamp(y, 8, Math.Max(8, root.ActualHeight - menu.ActualHeight - 8)));
        }
        root.SizeChanged += (_, _) => Place();
        menu.SizeChanged += (_, _) => Place();
        canvas.Tapped += (_, e) => { if (ReferenceEquals(e.OriginalSource, canvas)) canvas.Visibility = Visibility.Collapsed; };
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            if (canvas.Visibility != Visibility.Visible) return;
            canvas.Visibility = Visibility.Collapsed;
            e.Handled = true;
        };
        root.KeyboardAccelerators.Add(escape);
        Grid.SetRowSpan(canvas, 2);
        canvas.Children.Add(menu);
        root.Children.Add(canvas);
    }
}
#endif
