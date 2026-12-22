#if DEBUG
using System.Text.RegularExpressions;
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
    private enum PreviewCourseLayout { WeBeep, Module, Week }

    private const string MaterialDragFormat = "BeepBar.Preview.Material";
    private const string ExampleDropFolder = "Esercitazioni";
    private static readonly PreviewMaterialId ExampleDraggedFile = new(101, "Slide", "Lecture 16 - Adam.pdf");
    private readonly Dictionary<long, PreviewCourseLayout> previewCourseLayouts = [];
    private readonly HashSet<long> organizingCourses = [];
    private readonly Grid organizeLayer = new() { Visibility = Visibility.Collapsed };
    private PreviewMaterialId? draggedMaterial;
    private int initialOrganizeStep;

    private PreviewCourseLayout CurrentLayout(Course course) => previewCourseLayouts.GetValueOrDefault(course.CourseId);

    private string PlannedFolder(Course course, CourseMaterial file, PreviewCourseLayout layout)
    {
        if (layout == PreviewCourseLayout.WeBeep || file.Folder == "I tuoi file") return file.Folder;
        if (file.Name.StartsWith("Exam", StringComparison.Ordinal)) return "Esami";
        if (layout == PreviewCourseLayout.Week) return Format("week_of_7ba7e5", Day(MondayOf(file.Date), "d MMM"));
        if (course.CourseId != 101) return file.Folder;
        if (Regex.IsMatch(file.Name, @"^Lecture (1[1-7])\b|^Lab 0[56]|^Problem set")) return "2 · Ottimizzazione";
        if (Regex.IsMatch(file.Name, @"^Lecture (1[89]|2\d)\b|^Lab 07")) return "3 · Reti neurali";
        if (Regex.IsMatch(file.Name, @"^Lecture (0?[1-9]|10)\b|^Lab 0[1-4]")) return "1 · Algebra lineare e SVD";
        return file.Folder;
    }

    private string OrganizationDestination(Course course, CourseMaterial file, PreviewCourseLayout layout, bool moveEdited)
    {
        if (file.Folder == "I tuoi file" || (!moveEdited && file.State == "mine"))
            return materialEdits.Folder(MaterialId(course.CourseId, file));
        return PlannedFolder(course, file, layout);
    }

    private Action ApplyFolderOrganization(Course course, PreviewCourseLayout layout, bool moveEdited,
        IReadOnlyList<CourseMaterial> files)
    {
        var existing = CurrentLayout(course);
        var expanded = toggledCourseFolders.Where(folder => folder.Course == course.CourseId).ToArray();
        var active = files.Where(file => !materialEdits.IsExcluded(MaterialId(course.CourseId, file))).ToArray();
        var destinations = active.ToDictionary(file => MaterialId(course.CourseId, file),
            file => OrganizationDestination(course, file, layout, moveEdited));
        var previousFolders = destinations.Keys.ToDictionary(id => id, materialEdits.Folder);
        if (destinations.GroupBy(item => item.Value, StringComparer.OrdinalIgnoreCase).Any(folder =>
            folder.Select(item => materialEdits.Name(item.Key)).Distinct(StringComparer.OrdinalIgnoreCase).Count() != folder.Count()))
            throw new InvalidOperationException(S("an_item_with_this_name_already_exists_3e6764"));

        SetLayout(layout, destinations);
        RefreshVisibleCourse();
        return () =>
        {
            SetLayout(existing, previousFolders);
            toggledCourseFolders.UnionWith(expanded);
            RefreshVisibleCourse();
        };

        void RefreshVisibleCourse()
        {
            if (currentView == View.Course && courseFilter == course.CourseId) RenderCourse(course);
        }

        void SetLayout(PreviewCourseLayout layout, Dictionary<PreviewMaterialId, string> folders)
        {
            previewCourseLayouts[course.CourseId] = layout;
            toggledCourseFolders.RemoveWhere(folder => folder.Course == course.CourseId);
            foreach (var (id, folder) in folders) materialEdits.Move(id, folder);
        }
    }

    private void SeedOrganizedMaterials(Course course)
    {
        previewCourseLayouts[course.CourseId] = PreviewCourseLayout.Module;
        foreach (CourseMaterial file in CourseMaterialFixtures(course))
        {
            var id = MaterialId(course.CourseId, file);
            if (!materialEdits.IsExcluded(id)) materialEdits.Move(id, PlannedFolder(course, file, PreviewCourseLayout.Module));
        }
    }

    private IEnumerable<IGrouping<string, CourseMaterial>> SortMaterialFolders(Course course, IEnumerable<CourseMaterial> files)
    {
        var folders = files.GroupBy(file => materialEdits.Folder(MaterialId(course.CourseId, file)));
        var layout = CurrentLayout(course);
        if (layout == PreviewCourseLayout.WeBeep) return folders;
        return folders.OrderBy(folder => folder.Key switch { "Esami" => 2, "I tuoi file" => 3, _ => 0 })
            .ThenBy(folder => layout == PreviewCourseLayout.Week ? folder.Min(file => file.Date) : default)
            .ThenBy(folder => folder.Key, StringComparer.Create(culture, ignoreCase: true));
    }

    private bool MaterialFolderOpensByDefault(string folder) =>
        materialsFilter != MaterialsFilter.All || filter.Length > 0 || folder != "Esami";

    private bool MoveFixtureMaterial(Course course, PreviewMaterialId id, string folder, CourseMaterial[] files)
    {
        string previous = materialEdits.Folder(id);
        string name = materialEdits.Name(id);
        if (previous == folder || materialEdits.IsExcluded(id) || HasMaterialNameInFolder(id, folder, name, files)) return false;
        materialEdits.Move(id, folder);
        var destination = (course.CourseId, folder);
        if (MaterialFolderOpensByDefault(folder)) toggledCourseFolders.Remove(destination);
        else toggledCourseFolders.Add(destination);
        materialNotice = new(course.CourseId, $"{name} → {folder}", new(id, null, previous));
        RenderCourse(course);
        return true;
    }

    private void ConfigureMaterialDrag(Button row, PreviewMaterialId id)
    {
        row.CanDrag = true;
        if (courseMaterialsBoard == CourseMaterialsBoard.Drag && id == ExampleDraggedFile)
        {
            row.Opacity = .4; // WinCourseDrag .frow.dph
            row.Background = Brush("BbFillBrush");
        }
        row.DragStarting += (_, e) =>
        {
            draggedMaterial = id;
            row.Opacity = .4;
            e.Data.SetData(MaterialDragFormat, id.OriginalName);
            e.AllowedOperations = DataPackageOperation.Move;
        };
        row.DropCompleted += (_, _) =>
        {
            draggedMaterial = null;
            row.Opacity = 1;
        };
    }

    private bool IsExampleDropTarget(Course course, string folder) =>
        courseMaterialsBoard == CourseMaterialsBoard.Drag && course.CourseId == ExampleDraggedFile.CourseId && folder == ExampleDropFolder;

    private void ConfigureFolderDrop(Button row, Course course, string folder, CourseMaterial[] files)
    {
        bool seeded = IsExampleDropTarget(course, folder);
        row.AllowDrop = true;
        Mark(seeded);
        row.DragOver += (_, e) =>
        {
            bool valid = CanDrop(e);
            e.AcceptedOperation = valid ? DataPackageOperation.Move : DataPackageOperation.None;
            e.DragUIOverride.IsCaptionVisible = false;
            Mark(valid || seeded);
            e.Handled = true;
        };
        row.DragLeave += (_, _) => Mark(seeded);
        row.Drop += (_, e) =>
        {
            Mark(seeded);
            if (!CanDrop(e) || draggedMaterial is not { } id) return;
            e.AcceptedOperation = DataPackageOperation.Move;
            e.Handled = true;
            MoveFixtureMaterial(course, id, folder, files);
        };

        bool CanDrop(DragEventArgs e) => e.DataView.Contains(MaterialDragFormat) && draggedMaterial is { } id
            && id.CourseId == course.CourseId && materialEdits.Folder(id) != folder
            && !HasMaterialNameInFolder(id, folder, materialEdits.Name(id), files);

        void Mark(bool active)
        {
            if (active && Brush(CourseColor(course)) is SolidColorBrush courseBrush)
            {
                var tint = courseBrush.Color;
                tint.A = (byte)(255 * .19); // WinCourseDrag .frow.dto
                row.Background = new SolidColorBrush(tint);
            }
            else row.Background = new SolidColorBrush(Colors.Transparent);
            row.BorderBrush = active ? Brush(CourseColor(course)) : null;
            row.BorderThickness = new Thickness(active ? 1 : 0);
        }
    }

    private FrameworkElement ExampleDragGhost(Course course)
    {
        var ghost = Surface(TrayRow(new SymbolIcon(Symbol.Document) { Foreground = Brush(CourseColor(course)) },
            Text(ExampleDraggedFile.OriginalName, "BbBodyStrongTextStyle"),
            Text(Count("files_edab2b", 1), "BbCaptionTextStyle", secondary: true), 40),
            "course.materials.dragGhost", new Thickness(10, 0, 10, 0));
        ghost.HorizontalAlignment = HorizontalAlignment.Right;
        ghost.Margin = new Thickness(12, -30, 12, 0);
        ghost.Background = Brush("BbLayerSolidBrush");
        ghost.BorderBrush = Brush(CourseColor(course));
        ghost.IsHitTestVisible = false;
        return ghost;
    }

    private FrameworkElement ExampleDropPosition(Course course)
    {
        var hint = Text(culture.TwoLetterISOLanguageName == "it" ? "In ordine alfabetico, come nel Finder" : "In alphabetical order",
            "BbCaptionTextStyle", secondary: true);
        hint.HorizontalAlignment = HorizontalAlignment.Center;
        var position = Surface(hint, "course.materials.dropPosition", new Thickness(4));
        position.Margin = new Thickness(18, 0, 3, 0);
        position.Background = Brush("BbFillBrush");
        position.BorderBrush = Brush(CourseColor(course));
        return position;
    }

    private void AttachOrganizeLayer(Grid root)
    {
        organizeLayer.Background = Brush("BbScrimBrush");
        Grid.SetRowSpan(organizeLayer, 2);
        root.Children.Add(organizeLayer);
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            if (organizeLayer.Visibility != Visibility.Visible) return;
            e.Handled = true;
            CloseOrganizeWizard();
        };
        organizeLayer.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        organizeLayer.KeyboardAccelerators.Add(escape);
        if (initialOrganizeStep > 0 && courseFilter is long id) ShowOrganizeWizard(courses[id], initialOrganizeStep);
    }

    private void ShowOrganizeWizard(Course course, int initialStep = 1, bool restore = false)
    {
        if (organizeLayer.Visibility == Visibility.Visible || materialDialogOpen || organizingCourses.Contains(course.CourseId)) return;
        if (currentView != View.Course || courseFilter != course.CourseId) SelectCourse(course.CourseId);
        var wizard = BuildOrganizeWizard(course, initialStep, CloseOrganizeWizard, restore);
        wizard.VerticalAlignment = VerticalAlignment.Center;
        wizard.Margin = new Thickness(16, 24, 16, 24);
        organizeLayer.TabFocusNavigation = KeyboardNavigationMode.Cycle;
        if (!capturePlayer)
            wizard.Loaded += (_, _) => (FocusManager.FindFirstFocusableElement(wizard) as Control)?.Focus(FocusState.Programmatic);
        organizeLayer.Children.Add(wizard);
        organizeLayer.Visibility = Visibility.Visible;
        navigation.IsHitTestVisible = false;
    }

    private void CloseOrganizeWizard()
    {
        organizeLayer.Children.Clear();
        organizeLayer.Visibility = Visibility.Collapsed;
        navigation.IsHitTestVisible = true;
        if (!capturePlayer) courseMore.Focus(FocusState.Programmatic);
    }
}
#endif
