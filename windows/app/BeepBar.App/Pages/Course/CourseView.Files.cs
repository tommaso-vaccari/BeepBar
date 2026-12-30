using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace BeepBar.App;

/// <summary>What the user does to the files of a course: the menu, the keys, the name in its row, dragging and the message afterwards.</summary>
internal sealed partial class CourseView
{
    private readonly Toast _toast;
    private QuickLook? _preview;
    internal QuickLook? Shown => _preview;
    /// <summary>The user has just asked to rename: the field takes the keyboard from wherever it is.</summary>
    private bool _wantsField;
    /// <summary>Takes the buttons away from the row that has them.</summary>
    private Action? _hideButtons;

    /// <summary>The message is about to go, for the checks.</summary>
    internal bool IsToastRunning => _toast.IsRunning;

    private void SetUpFiles()
    {
        _fileList.Press = Press;
        SetUpDragging(_fileList);
        _problem.CloseButtonClick += (_, _) => _session.HideProblem();
        Unloaded += (_, _) => _preview?.Close();

        var undo = new KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control };
        undo.Invoked += (_, e) =>
        {
            // In a field it takes back what was typed; under a dialog the page does nothing.
            if (FocusManager.GetFocusedElement(XamlRoot) is TextBox || _preview is not null || IsUnderDialog) return;
            e.Handled = true;
            _session.Undo();
        };
        KeyboardAccelerators.Add(undo);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    private void SetUpDragging(CourseList list)
    {
        list.Drags = row => row is CourseFileRow { Id: not null, IsAway: false } && _shown?.CanEdit == true;
        list.DropOn = DropOn;
        list.DragItemsStarting += (_, _) => _hideButtons?.Invoke();
    }

    private bool IsUnderDialog => VisualTreeHelper.GetOpenPopupsForXamlRoot(XamlRoot).Any(popup => popup.Child is ContentDialog);

    private bool Press(object row, VirtualKey key, VirtualKeyModifiers modifiers)
    {
        if (row is not CourseFileRow { Id: not null } file) return false;
        switch (key, modifiers)
        {
            case (VirtualKey.Space, VirtualKeyModifiers.None): Preview(file); return true;
            case (VirtualKey.F2, VirtualKeyModifiers.None): Rename(file); return true;
            case (VirtualKey.Delete, VirtualKeyModifiers.None): _session.Trash(file); return true;
            case (VirtualKey.R, VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu): _session.Reveal(file); return true;
            case (VirtualKey.C, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift): Copy(file); return true;
            default: return false;
        }
    }

    internal void Preview(CourseFileRow file)
    {
        if (_preview is not null || file.IsAway || _shown is not { } page) return;
        _preview = new QuickLook(this, _session, file, page.Cover.ShortName, page.Cover.Hue, _scale, _text);
        _preview.Closed += last =>
        {
            _preview = null;
            if (_shown is null || !IsLoaded) return;
            _session.Unfold(last); // the preview goes through closed folders too
            ListOf(last).Go($"file {last.Id}", focus: _session.IsActive && !IsUnderDialog);
        };
        _preview.Open();
    }

    /// <summary>The menu of a file, made when it opens: null for a folder.</summary>
    internal MenuFlyout? Menu(object row)
    {
        if (row is not CourseFileRow { Id: not null } file) return null;
        bool canEdit = _shown?.CanEdit == true;
        var menu = new MenuFlyout();
        if (file.IsAway) FileMenu.Add(menu, _text("download_again_480ba9"), "\uE896", () => _session.DownloadAgain(file), canEdit);
        else FileMenu.Fill(menu, _look, _text, isThere: _session.Find(file) is not null, canPreview: true, canEdit, _session.MoveTargets(file),
            new(() => Preview(file), () => _session.OpenFile(file), () => _session.Reveal(file), () => Rename(file), folder => _session.Move(file, folder), () => Copy(file), () => _session.Trash(file)));
        return menu;
    }

    internal void Rename(CourseFileRow file)
    {
        _wantsField = true;
        // There the field is under the selected file.
        if (Layout == CourseFileLayout.Gallery) _fileList.Go($"file {file.Id}", focus: false);
        _session.StartRename(file);
    }

    private void Copy(CourseFileRow file)
    {
        if (_session.Find(file) is not { } path) return;
        ClipboardText.Copy(path);
    }

    // ----- In the row -----

    private TextBox Field(CourseFileRow file) => FileMenu.Field(_text, "course.materials.rename", file.Name, _session.RenameText, () =>
    {
        bool isWanted = _wantsField || (_session.IsActive && IsInFiles(FocusManager.GetFocusedElement(XamlRoot)));
        _wantsField = false;
        return isWanted;
    }, name => _session.RenameText = name, _session.SubmitRename, _session.CancelRename);

    private bool IsInFiles(object? element)
    {
        for (var at = element as DependencyObject; at is not null; at = VisualTreeHelper.GetParent(at)) if (at is CourseList list) return !ReferenceEquals(list, _lessonList);
        return false;
    }

    /// <summary>The buttons of a row are made when the pointer is on it: most rows never need them. The keyboard has the menu.</summary>
    private void AddButtons(Grid row, CourseFileRow file, params UIElement[] under)
    {
        StackPanel? buttons = null;
        bool hasMenu = false;
        // Without a background the empty parts of the row would not feel the pointer.
        row.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        row.PointerEntered += (_, _) => Show();
        row.PointerExited += (_, _) => { if (!hasMenu) Hide(); };
        row.PointerCanceled += (_, _) => Hide();

        void Show()
        {
            if (buttons is not null) return;
            _hideButtons?.Invoke();
            _hideButtons = Hide;
            buttons = Look.Line(2, Button("\uE7B3", "quick_look_space_6ee486", "preview", () => Preview(file)), Button("\uE70F", "rename_4133b8", "rename", () => Rename(file)), Button("\uE74D", "move_to_trash_c226bf", "trash", () => _session.Trash(file)));
            Button more = null!;
            more = Button("\uE712", "more_actions_8b9a91", "more", () =>
            {
                if (Menu(file) is not { } menu) return;
                hasMenu = true; // the menu stays under its button
                menu.Closed += (_, _) => { hasMenu = false; Hide(); };
                menu.ShowAt(more);
            });
            foreach (var always in new[] { (Button)buttons.Children[0], more }) Look.Enable(always, true);
            buttons.Children.Add(more);
            buttons.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(buttons, 1);
            Grid.SetColumnSpan(buttons, 2);
            row.Children.Add(buttons);
            foreach (var part in under) part.Opacity = 0;
        }

        void Hide()
        {
            if (buttons is null) return;
            _hideButtons = null;
            row.Children.Remove(buttons);
            buttons = null;
            foreach (var part in under) part.Opacity = 1;
        }

        Button Button(string glyph, string name, string id, Action click)
        {
            var button = _look.IconButton(glyph, _text(name), $"course.materials.{id}", 32, click);
            button.IsTabStop = false;
            Look.Enable(button, _shown?.CanEdit == true);
            return button;
        }
    }

    // ----- Dragging -----

    internal CourseList.Landing? DropOn(object dragged, object over)
    {
        if (dragged is not CourseFileRow file || over is not CourseFileRow target || _session.DropFolder(file, target) is not { } folder) return null;
        string name = folder.Length == 0 ? _text("course_folder_b6afcc") : folder;
        return new($"folder {folder}", $"{_text("move_to_21a374")} {name}", () => _session.Move(file, folder));
    }

    // ----- The message -----

    private void DrawToast(CourseToast? toast, bool isNew) => _toast.Show(_look, _scale, toast?.Text, toast?.IsTrash == true ? "\uE74D" : "\uE73E",
        toast is null or { Action: CourseToastAction.None } ? null : (_text(toast.Action == CourseToastAction.Undo ? "undo_524dfc" : "download_again_480ba9"), _session.Undo), isNew);
}
