#if DEBUG
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum CourseMaterialsBoard { Default, Excluded, Rename, Trash, Drag, Organized }

    // Keep commands keyed by fixture identity even after changing the name shown in the UI.
    private readonly record struct PreviewMaterialId(long CourseId, string Folder, string OriginalName);
    private readonly record struct PreviewMaterialUndo(PreviewMaterialId Id, string? PreviousName, string? PreviousFolder = null);
    private sealed record PreviewMaterialNotice(long CourseId, string Text, PreviewMaterialUndo Undo);

    private sealed class PreviewMaterialEdits
    {
        private readonly Dictionary<PreviewMaterialId, string> renamed = [];
        private readonly Dictionary<PreviewMaterialId, string> moved = [];
        private readonly HashSet<PreviewMaterialId> excluded = [];

        internal string Name(PreviewMaterialId id) => renamed.GetValueOrDefault(id, id.OriginalName);
        internal string Folder(PreviewMaterialId id) => moved.GetValueOrDefault(id, id.Folder);
        internal bool IsExcluded(PreviewMaterialId id) => excluded.Contains(id);
        internal void Exclude(PreviewMaterialId id) => excluded.Add(id);
        internal void Restore(PreviewMaterialId id) => excluded.Remove(id);
        internal void Rename(PreviewMaterialId id, string name)
        {
            if (name == id.OriginalName) renamed.Remove(id);
            else renamed[id] = name;
        }
        internal void Move(PreviewMaterialId id, string folder)
        {
            if (folder == id.Folder) moved.Remove(id);
            else moved[id] = folder;
        }
    }

    private static readonly CourseMaterial[] InitiallyExcludedMaterials =
    [
        new("Problem set", "Problem set 7.pdf", "", new(2026, 11, 18)),
        new("Slide", "Lecture 01 - Introduction.pdf", "", new(2026, 10, 2)),
    ];

    private readonly PreviewMaterialEdits materialEdits = new();
    private readonly HashSet<long> showExcludedMaterials = [];
    private readonly ContentControl materialFeedback = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(18, 0, 18, 20),
        Visibility = Visibility.Collapsed,
    };
    private CourseMaterialsBoard courseMaterialsBoard;
    private bool materialBoardInitialized;
    private PreviewMaterialId? editingMaterial;
    private string? seededRename;
    private PreviewMaterialNotice? materialNotice;
    private bool materialDialogOpen;
    private ScrollViewer? materialsScroll;
    private double materialScrollOffset;
    private bool scrollToExcluded;

    private static PreviewMaterialId MaterialId(long courseId, CourseMaterial file) => new(courseId, file.Folder, file.Name);

    private void InitializeMaterialBoard(Course course)
    {
        if (materialBoardInitialized || course.CourseId != 101) return;
        materialBoardInitialized = true;
        foreach (CourseMaterial file in InitiallyExcludedMaterials) materialEdits.Exclude(MaterialId(course.CourseId, file));
        if (courseMaterialsBoard == CourseMaterialsBoard.Excluded) showExcludedMaterials.Add(course.CourseId);
        else if (courseMaterialsBoard == CourseMaterialsBoard.Rename)
        {
            editingMaterial = new PreviewMaterialId(101, "Slide", "Lecture 23 - Training in practice.pdf");
            seededRename = "L23 Training in practice.pdf";
        }
        else if (courseMaterialsBoard == CourseMaterialsBoard.Trash)
            StagePreviewTrash(new PreviewMaterialId(101, "Problem set", "Problem set 8.pdf"));
        else if (courseMaterialsBoard == CourseMaterialsBoard.Organized)
            SeedOrganizedMaterials(course);
    }

    private CourseMaterial[] CourseMaterialFixtures(Course course)
    {
        CourseMaterial[] files = ReadCourseMaterials(course);
        return course.CourseId == 101 ? [.. files, .. InitiallyExcludedMaterials] : files;
    }

    private FrameworkElement BuildMaterialFileRow(Course course, CourseMaterial file, CourseMaterial[] files,
        CourseMaterial[] quickLookFiles, int index)
    {
        var id = MaterialId(course.CourseId, file);
        string title = materialEdits.Name(id);
        if (editingMaterial == id)
        {
            var editor = new TextBox
            {
                Text = seededRename ?? title,
                Padding = new Thickness(6, 2, 6, 2),
                MinHeight = 28, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center,
            };
            AutomationProperties.SetAutomationId(editor, "course.materials.rename");
            AutomationProperties.SetName(editor, S("new_name_dfca05"));
            var errorText = Text(string.Empty, "BbCaptionTextStyle", color: "BbBadInkBrush");
            errorText.TextWrapping = TextWrapping.Wrap;
            errorText.Visibility = Visibility.Collapsed;
            var row = new StackPanel();
            row.Children.Add(MaterialFileGrid(editor, file, title));
            row.Children.Add(errorText);
            AutomationProperties.SetAutomationId(row, $"course.materials.row[{index}]");
            editor.KeyDown += async (_, e) =>
            {
                if (e.Key == VirtualKey.Escape && !materialDialogOpen)
                {
                    e.Handled = true;
                    EndMaterialRename(course);
                }
                else if (e.Key == VirtualKey.Enter)
                {
                    e.Handled = true;
                    if (materialDialogOpen) return;
                    string proposed = editor.Text.Trim();
                    string? error = RenameMaterialError(id, proposed, files);
                    if (error is not null)
                    {
                        errorText.Text = S(error);
                        errorText.Visibility = Visibility.Visible;
                        return;
                    }
                    if (!string.Equals(Path.GetExtension(title), Path.GetExtension(proposed), StringComparison.OrdinalIgnoreCase)
                        && !await ConfirmMaterialChange(editor, S("change_extension_4219bf"), $"{title} → {proposed}", S("change_extension_4219bf")))
                        return;
                    if (proposed != title)
                    {
                        materialEdits.Rename(id, proposed);
                        materialNotice = new(course.CourseId, Format("renamed_to_stays_synced_db02bd", proposed), new(id, title));
                    }
                    EndMaterialRename(course);
                }
            };
            if (!capturePlayer)
                editor.Loaded += (_, _) =>
                {
                    editor.Focus(FocusState.Programmatic);
                    editor.Select(0, title.Length - Path.GetExtension(title).Length);
                };
            return row;
        }

        var name = Text(title, "BbBodyStrongTextStyle");
        var contents = MaterialFileGrid(name, file, title);
        var rowButton = new Button
        {
            Content = contents, Padding = new Thickness(0), BorderThickness = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = new SolidColorBrush(Colors.Transparent),
        };
        AutomationProperties.SetName(rowButton, title);
        AutomationProperties.SetAutomationId(rowButton, $"course.materials.row[{index}]");
        ConfigureMaterialDrag(rowButton, id);
        rowButton.ContextFlyout = MenuFlyoutWith(close => BuildFileMenu(course, file, files, rowButton, close, PreviewFile, BeginRename, TrashFile));
        rowButton.DoubleTapped += (_, _) => PreviewFile();
        rowButton.KeyDown += async (_, e) =>
        {
            if (e.Key == VirtualKey.F2) { e.Handled = true; BeginRename(); }
            else if (e.Key == VirtualKey.Delete) { e.Handled = true; await TrashFile(); }
            else if (e.Key == VirtualKey.Space) { e.Handled = true; PreviewFile(); }
            else if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                await ShowPreviewMaterialPath(course, id, rowButton, S("open_with_default_app_3ac5d7"));
            }
        };
        return rowButton;

        void PreviewFile() => OpenCourseMaterialPreview(course, file, quickLookFiles, rowButton);

        void BeginRename() => BeginMaterialRename(course, id);

        Task TrashFile() => RequestMaterialTrash(course, id, rowButton);
    }

    private void BeginMaterialRename(Course course, PreviewMaterialId id)
    {
        if (materialDialogOpen) return;
        editingMaterial = id;
        seededRename = null;
        RenderCourse(course);
    }

    private async Task<bool> RequestMaterialTrash(Course course, PreviewMaterialId id, FrameworkElement anchor)
    {
        string title = materialEdits.Name(id);
        if (!await ConfirmMaterialChange(anchor, S("move_to_trash_c226bf"),
            $"{title} · {S("no_longer_downloaded_31a62d")}", S("move_to_trash_c226bf"))) return false;
        StagePreviewTrash(id);
        if (editingMaterial == id) { editingMaterial = null; seededRename = null; }
        if (currentView == View.Course && courseFilter == course.CourseId) RenderCourse(course);
        else if (currentView == View.Lecture) RenderLecture();
        return true;
    }

    private Grid MaterialFileGrid(FrameworkElement label, CourseMaterial file, string displayName)
    {
        FrameworkElement? badge = file.State switch
        {
            "new" => Badge(S("new_373317"), "BbNewBackgroundBrush", "BbNewInkBrush"),
            "mine" => Badge(S("edited_by_you_228724"), "BbFill2Brush", "BbSecondaryBrush"),
            _ => null,
        };
        var name = TrayRow(MaterialTypeIcon(displayName), label, badge, 36);
        if (badge is not null) name.SizeChanged += (_, e) => badge.Visibility = e.NewSize.Width < 240 ? Visibility.Collapsed : Visibility.Visible;
        name.Margin = new Thickness(24, 0, 0, 0);
        return CourseFileColumns(name, file.Time ?? Day(file.Date, "d MMM"), file.Size, 38);
    }

    private Grid MaterialTypeIcon(string name)
    {
        string type = Path.GetExtension(name).ToLowerInvariant() switch { ".pdf" => "PDF", ".ipynb" => "NB", ".md" => "MD", _ => "" };
        var root = new Grid { Width = 24, Height = 28 };
        root.Children.Add(new SymbolIcon(Symbol.Document) { Foreground = Brush("BbSecondaryBrush") });
        if (type.Length > 0)
        {
            var label = Badge(type, type == "PDF" ? "BbBadBackgroundBrush" : "BbFill2Brush", type == "PDF" ? "BbBadInkBrush" : "BbSecondaryBrush");
            label.Padding = new Thickness(2, 0, 2, 0);
            label.HorizontalAlignment = HorizontalAlignment.Center;
            label.VerticalAlignment = VerticalAlignment.Bottom;
            root.Children.Add(label);
        }
        return root;
    }

    private string? RenameMaterialError(PreviewMaterialId id, string proposed, CourseMaterial[] files)
    {
        if (!ValidMaterialName(proposed)) return "rename_failed_cf5a5c";
        return HasMaterialNameInFolder(id, materialEdits.Folder(id), proposed, files) ? "an_item_with_this_name_already_exists_3e6764" : null;
    }

    private static bool ValidMaterialName(string value) =>
        !string.IsNullOrWhiteSpace(value) && value is not ("." or "..") && !value.EndsWith('.')
        && value.IndexOfAny(Path.GetInvalidFileNameChars()) < 0;

    private bool HasMaterialNameInFolder(PreviewMaterialId id, string folder, string name, CourseMaterial[] files)
    {
        foreach (CourseMaterial file in files)
        {
            var other = MaterialId(id.CourseId, file);
            if (other != id && materialEdits.Folder(other) == folder && string.Equals(materialEdits.Name(other), name, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private void EndMaterialRename(Course course)
    {
        editingMaterial = null;
        seededRename = null;
        if (currentView == View.Course && courseFilter == course.CourseId) RenderCourse(course);
    }

    private async Task<bool> ConfirmMaterialChange(FrameworkElement anchor, string title, string message, string action)
    {
        if (materialDialogOpen || anchor.XamlRoot is not { } xamlRoot) return false;
        materialDialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = xamlRoot, Title = title, Content = message, PrimaryButtonText = action,
                CloseButtonText = S("undo_524dfc"), DefaultButton = ContentDialogButton.Close,
            };
            return await dialog.ShowAsync() == ContentDialogResult.Primary;
        }
        finally { materialDialogOpen = false; }
    }

    private void StagePreviewTrash(PreviewMaterialId id)
    {
        materialEdits.Exclude(id);
        materialNotice = new(id.CourseId, Format("in_trash_will_no_longer_be_downloaded_a2111c", materialEdits.Name(id)), new(id, null));
    }

    private void RestorePreviewMaterial(Course course, PreviewMaterialId id)
    {
        materialEdits.Restore(id);
        if (materialNotice?.Undo is { } undo && undo.Id == id) materialNotice = null;
        RenderCourse(course);
    }

    private FrameworkElement BuildExcludedMaterials(Course course, IEnumerable<CourseMaterial> files)
    {
        var items = new StackPanel { Spacing = 6, Padding = new Thickness(14) };
        items.Children.Add(Text(S("excluded_files_88dc31"), "BbHeadingTextStyle"));
        int index = 0;
        foreach (CourseMaterial file in files)
        {
            var id = MaterialId(course.CourseId, file);
            string title = materialEdits.Name(id);
            var again = new Button { Content = S("download_again_480ba9") };
            AutomationProperties.SetAutomationId(again, $"course.materials.restore[{index}]");
            again.Click += (_, _) => RestorePreviewMaterial(course, id);
            var labels = Row(MaterialTypeIcon(title), title, S("no_longer_downloaded_31a62d"), rowHeight: 40);
            var row = ResponsiveHeader(labels, again, 370, 8);
            AutomationProperties.SetAutomationId(row, $"course.materials.excluded[{index++}]");
            items.Children.Add(row);
        }
        AutomationProperties.SetAutomationId(items, "course.materials.excludedList");
        return items;
    }

    private void DrawMaterialFeedback(Course course)
    {
        if (materialNotice is not { } notice || notice.CourseId != course.CourseId) return;
        var title = Text(notice.Text, "BbBodyTextStyle");
        title.TextWrapping = TextWrapping.Wrap;
        var undo = new Button { Content = S("undo_524dfc") };
        AutomationProperties.SetAutomationId(undo, "course.materials.undo");
        undo.Click += (_, _) => UndoMaterialChange(course);
        var banner = Surface(ResponsiveHeader(title, undo, 420, 10), "course.materials.feedback", new Thickness(12, 8, 8, 8));
        banner.Background = Brush("BbLayerSolidBrush");
        banner.MaxWidth = 540;
        materialFeedback.Content = banner;
        materialFeedback.Visibility = Visibility.Visible;
    }

    private bool UndoMaterialChange(Course course)
    {
        if (materialNotice?.Undo is not { } action || action.Id.CourseId != course.CourseId) return false;
        if (action.PreviousFolder is not null) materialEdits.Move(action.Id, action.PreviousFolder);
        else if (action.PreviousName is not null) materialEdits.Rename(action.Id, action.PreviousName);
        else materialEdits.Restore(action.Id);
        materialNotice = null;
        RenderCourse(course);
        return true;
    }

    private void CheckMaterialFixtureEdits()
    {
        var edits = new PreviewMaterialEdits();
        var first = new PreviewMaterialId(101, "Slide", "Lecture 16 - Adam.pdf");
        var other = first with { CourseId = 102 };
        edits.Rename(first, "Lesson 16.pdf");
        edits.Exclude(first);
        if (edits.Name(first) != "Lesson 16.pdf" || !edits.IsExcluded(first) || edits.IsExcluded(other))
            throw new InvalidOperationException("The renamed material lost its identity when excluded.");
        edits.Restore(first);
        edits.Rename(first, first.OriginalName);
        edits.Move(first, "Esami");
        if (edits.IsExcluded(first) || edits.Name(first) != other.OriginalName ||
            edits.Folder(first) != "Esami" || edits.Folder(other) != "Slide" ||
            RenameMaterialError(first, "Lecture 23 - training IN Practice.pdf", NamlMaterials) is null ||
            RenameMaterialError(first, @"..\bad.pdf", NamlMaterials) is null ||
            RenameMaterialError(first, "L16.pdf", NamlMaterials) is not null)
            throw new InvalidOperationException("Fixture restoration or Windows filename validation failed.");
    }
}
#endif
