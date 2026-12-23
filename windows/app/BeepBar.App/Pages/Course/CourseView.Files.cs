using System.Numerics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;

namespace BeepBar.App;

/// <summary>What the user does to the files of a course: the menu, the keys, the name in its row, dragging and the message afterwards.</summary>
internal sealed partial class CourseView
{
    private const double ToastWidth = 600, ToastBar = 4;
    /// <summary>As on the Mac. It stays while the pointer or the keyboard is on it.</summary>
    private static readonly TimeSpan ToastTime = TimeSpan.FromSeconds(6);

    private readonly Border _toast = new() { Visibility = Visibility.Collapsed, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(20, 0, 20, 32) };
    private DispatcherQueueTimer? _toastEnd;
    private bool _toastHeld;
    private QuickLook? _preview;
    internal QuickLook? Shown => _preview;
    /// <summary>The user has just asked to rename: the field takes the keyboard from wherever it is.</summary>
    private bool _wantsField;
    /// <summary>Takes the buttons away from the row that has them.</summary>
    private Action? _hideButtons;

    /// <summary>The message is about to go, for the checks.</summary>
    internal bool IsToastRunning => _toastEnd?.IsRunning == true;

    private void SetUpFiles()
    {
        _fileList.Press = Press;
        _fileList.Drags = row => row is CourseFileRow { Id: not null, IsAway: false } && _shown?.CanEdit == true;
        _fileList.DropOn = DropOn;
        _fileList.DragItemsStarting += (_, _) => _hideButtons?.Invoke();
        _problem.CloseButtonClick += (_, _) => _session.HideProblem();
        AutomationProperties.SetAutomationId(_toast, "course.toast");
        (_toast.Shadow, _toast.Translation) = (new ThemeShadow(), new Vector3(0, 0, 32));
        _toast.PointerEntered += (_, _) => HoldToast(true);
        _toast.PointerExited += (_, _) => HoldToast(false);
        _toast.GettingFocus += (_, _) => HoldToast(true);
        _toast.LostFocus += (_, _) => HoldToast(false);
        Unloaded += (_, _) =>
        {
            _toastEnd?.Stop();
            _preview?.Close();
        };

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
        _preview = new QuickLook(this, _session, file, page.Cover.ShortName, _scale, _text);
        _preview.Closed += last =>
        {
            _preview = null;
            if (_shown is null || !IsLoaded) return;
            _session.Unfold(last); // the preview goes through closed folders too
            _fileList.Go($"file {last.Id}", focus: _session.IsActive && !IsUnderDialog);
        };
        _preview.Open();
    }

    /// <summary>The menu of a file, made when it opens: null for a folder.</summary>
    internal MenuFlyout? Menu(object row)
    {
        if (row is not CourseFileRow { Id: not null } file) return null;
        bool canEdit = _shown?.CanEdit == true;
        var menu = new MenuFlyout();
        if (file.IsAway)
        {
            Add(_text("download_again_480ba9"), "\uE896", () => _session.DownloadAgain(file), canEdit);
            return menu;
        }
        bool isThere = _session.Find(file) is not null;
        Add(_text("open_50fe3c"), "\uE7C3", () => _session.OpenFile(file), isThere, _text("KeyEnter"));
        Add(_text("ShellShowInExplorer"), "\uE838", () => _session.Reveal(file), isThere, "Ctrl+Alt+R");
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(_text("rename_4133b8"), "\uE70F", () => Rename(file), canEdit, "F2");
        if (_session.MoveTargets(file) is { Count: > 0 } folders)
        {
            menu.Items.Add(new MenuFlyoutItem { Text = _text("move_to_21a374"), IsEnabled = false });
            foreach (var (path, name) in folders) Add(name, "\uE8B7", () => _session.Move(file, path), canEdit);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(_text("copy_path_9fac60"), "\uE71B", () => Copy(file), isThere, $"Ctrl+{_text("KeyShift")}+C");
        var trash = Add(_text("move_to_trash_c226bf"), "\uE74D", () => _session.Trash(file), canEdit, _text("KeyDelete"));
        if (canEdit) trash.Icon.Foreground = _look.Brush("Bad");
        return menu;

        MenuFlyoutItem Add(string text, string glyph, Action click, bool enabled, string keys = "")
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph }, IsEnabled = enabled, KeyboardAcceleratorTextOverride = keys };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
            return item;
        }
    }

    private void Rename(CourseFileRow file)
    {
        _wantsField = true;
        _session.StartRename(file);
    }

    private void Copy(CourseFileRow file)
    {
        if (_session.Find(file) is not { } path) return;
        var text = new DataPackage();
        text.SetText(path);
        // Another program can hold the clipboard, and nothing catches an error in a click.
        try { Clipboard.SetContent(text); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); }
    }

    // ----- In the row -----

    /// <summary>The name as a field: Enter renames, Esc leaves it as it was.</summary>
    private TextBox Field(CourseFileRow file)
    {
        var field = new TextBox { Text = _session.RenameText, Style = (Style)Application.Current.Resources["DefaultTextBoxStyle"], MinHeight = 28, Padding = new Thickness(7, 3, 7, 3), Margin = new Thickness(0, 4, 0, 4), VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(field, _text("new_name_dfca05"));
        AutomationProperties.SetAutomationId(field, "course.materials.rename");
        field.TextChanged += (_, _) => _session.RenameText = field.Text;
        field.Loaded += (_, _) =>
        {
            // A name that comes back minutes later, after a sync, does not take the keyboard from something else.
            bool isWanted = _wantsField || (_session.IsActive && IsInFiles(FocusManager.GetFocusedElement(XamlRoot)));
            _wantsField = false;
            if (!isWanted) return;
            field.Focus(FocusState.Programmatic);
            // As in Explorer: what is typed takes the place of the name and leaves the extension.
            int dot = field.Text.LastIndexOf('.');
            if (field.Text == file.Name && dot > 0) field.Select(0, dot);
            else field.SelectAll();
        };
        field.KeyDown += (_, e) =>
        {
            // The list would move to another row and take the keyboard from the field.
            e.Handled = e.Key is VirtualKey.Enter or VirtualKey.Escape or VirtualKey.Up or VirtualKey.Down or VirtualKey.PageUp or VirtualKey.PageDown or VirtualKey.Home or VirtualKey.End or VirtualKey.Space;
            if (e.KeyStatus.WasKeyDown) return;
            if (e.Key == VirtualKey.Enter)
            {
                _session.RenameText = field.Text; // TextChanged comes later than the key
                _session.SubmitRename();
            }
            else if (e.Key == VirtualKey.Escape) _session.CancelRename();
        };
        return field;
    }

    private bool IsInFiles(object? element)
    {
        for (var at = element as DependencyObject; at is not null; at = VisualTreeHelper.GetParent(at)) if (ReferenceEquals(at, _fileList)) return true;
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

    private void DrawToast(CourseToast? toast, bool isNew)
    {
        _toast.Visibility = toast is null ? Visibility.Collapsed : Visibility.Visible;
        if (toast is null)
        {
            _toast.Child = null;
            _toastEnd?.Stop();
            _toastHeld = false;
            return;
        }
        var says = _look.Text(toast.Text, "Body");
        (says.TextWrapping, says.TextTrimming, says.MaxLines) = (TextWrapping.Wrap, TextTrimming.CharacterEllipsis, 3);
        Button? button = null;
        if (toast.Action != CourseToastAction.None)
        {
            string answer = _text(toast.Action == CourseToastAction.Undo ? "undo_524dfc" : "download_again_480ba9");
            button = _look.Raised(_look.Text(answer, "Body"), answer, "course.toast.button", _session.Undo);
            (button.MinHeight, button.Padding) = (32, new Thickness(11, 4, 11, 4));
        }
        var row = Look.Row(Gap, Look.Icon(toast.IsTrash ? "\uE74D" : "\uE73E", 16, _look.Brush("Ok")), says, button);
        row.Padding = new Thickness(16, 9, 6, 9);
        var bar = new Border { Width = ToastBar, Background = _look.Brush("Ok"), CornerRadius = new CornerRadius(ToastBar / 2), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 10, 0, 10) };
        _toast.Child = new Grid { Children = { row, bar } };
        (_toast.Width, _toast.MinHeight) = (double.NaN, 52);
        _toast.MaxWidth = ToastWidth * _scale;
        (_toast.Background, _toast.BorderBrush, _toast.BorderThickness, _toast.CornerRadius) = (_look.Brush(_look.IsDark ? "Surface2" : "LayerSolid"), _look.Brush("Hairline"), new Thickness(1), Look.Radius);
        if (!isNew) return;
        FrameworkElementAutomationPeer.CreatePeerForElement(_fileList).RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, toast.Text, "course.file");
        if (_toastEnd is null)
        {
            (_toastEnd = DispatcherQueue.CreateTimer()).Interval = ToastTime;
            _toastEnd.IsRepeating = false;
            _toastEnd.Tick += (_, _) => _session.HideToast();
        }
        _toastEnd.Stop();
        if (!_toastHeld) _toastEnd.Start();
    }

    private void HoldToast(bool held)
    {
        _toastHeld = held;
        if (_shown?.Toast is null) return;
        _toastEnd?.Stop();
        if (!held) _toastEnd?.Start();
    }
}
