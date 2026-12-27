using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>The menus of a course, in the navigation and on its page, and the questions they ask (#483).</summary>
internal sealed partial class ShellView
{
    /// <summary>In place of a glyph: the icon of the courses that are not synced.</summary>
    private const string CloudOff = "cloud-off";

    private readonly CourseMenuSession _menus;

    /// <summary>One for every course of the navigation: it reads the engine when it opens.</summary>
    private readonly MenuFlyout _courseMenu = new();

    /// <summary>What can be done with a course changes with every sync: a menu is made when it opens.</summary>
    internal void FillCourseMenu(MenuFlyout menu, long id, bool onPage)
    {
        menu.Items.Clear();
        var course = _menus.Actions(id);
        bool canChange = course?.CanChange == true;
        if (_unsynced.Any(other => other.Id == id))
        {
            Add("sync_this_course_3db8ac", "\uE895", () => AskToSync(id), canChange);
            Add("open_on_webeep_e1842d", "\uE774", () => _menus.OpenSite(id));
            return;
        }
        if (!onPage)
        {
            Add("open_50fe3c", "\uE72A", () => _session.Go(ShellPage.Course(id)));
            Add("ShellShowInExplorer", "\uE838", () => _menus.Reveal(id), course?.CanReveal == true, "Ctrl+Alt+R");
        }
        Add("sync_only_this_course_35cab9", "\uE895", () => _menus.Sync(id), course?.CanSync == true);
        Add("open_on_webeep_e1842d", "\uE774", () => _menus.OpenSite(id));
        if (!onPage) menu.Items.Add(new MenuFlyoutSeparator());
        Add("rename_folder_2b27c5", "\uE70F", () => RenameFolder(id), canChange);
        if (onPage)
        {
            Add("organize_folders_4e1909", "\uF246", () => _organize.Open(id, restore: false));
            Add("OrganizeRestoreLayout", "\uE7A7", () => _organize.Open(id, restore: true));
        }
        Add("module_folders_c81e73", "\uE8B7", () => _modules.Open(id), canChange);
        if (onPage && _menus.Lessons(id) is { } archive)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            Add("refresh_the_recordings_4ad1d1", "\uE72C", () => _menus.RefreshLessons(id), archive is { IsLoading: false, Access: CourseRecordingsAccess.Ready });
            Add(archive.AllDone ? "mark_all_as_unseen_c76eca" : "mark_all_as_completed_652d38", "\uE73E", () => _menus.MarkAll(id, !archive.AllDone), archive.CanMarkAll);
        }
        if (!onPage && course is not null)
        {
            menu.Items.Add(Look.Of(this).MenuTitle(_text("colour_397c5f")));
            var picker = new HuePicker(Look.Of(this), _text, course.ShortName, course.Hue);
            AutomationProperties.SetAutomationId(picker, "menu.colours");
            picker.Click += (_, _) => _menus.SetColour(id, picker.Hue);
            menu.Items.Add(picker);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("stop_syncing_296b92", CloudOff, () => AskToStop(id), canChange);

        void Add(string key, string glyph, Action click, bool enabled = true, string keys = "")
        {
            var item = new MenuFlyoutItem { Text = _text(key), Icon = glyph == CloudOff ? ShellIcons.CloudOff() : new FontIcon { Glyph = glyph }, IsEnabled = enabled, KeyboardAcceleratorTextOverride = keys };
            item.Click += (_, _) => { if (!IsDialogOpen) click(); };
            menu.Items.Add(item);
        }
    }

    /// <summary>The menu of a file on the page that is shown, for the boards.</summary>
    internal MenuFlyout? FileMenu(CourseFileRow file) => Look.Below(this).OfType<CourseView>().Single().Menu(file);

    /// <summary>«Mostra in Esplora file» also without the menu, for the row that has the keyboard.</summary>
    private void AddRevealKey(NavigationViewItem item, long id)
    {
        var key = new KeyboardAccelerator { Key = VirtualKey.R, Modifiers = VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu, ScopeOwner = item };
        key.Invoked += (_, args) =>
        {
            args.Handled = true;
            if (!IsDialogOpen) _menus.Reveal(id);
        };
        item.KeyboardAccelerators.Add(key);
    }

    // ----- Questions -----

    internal void AskToStop(long id)
    {
        if (_menus.Actions(id) is not { } course) return;
        Ask(Named("stop_syncing_c77b44", course.ShortName), Named("the_files_stay_in_but_no_more_updates_arrive_its_c0eba5", course.Place ?? course.Folder), "stop_syncing_31717b",
            () => _menus.Actions(id)?.CanChange == true, () => _menus.SetSynced(id, false),
            cover: CourseArtwork.Tile(Look.Of(this), id, course.ShortName, course.Hue, 56, 14, showLabel: true));
    }

    internal void AskToSync(long id) => Ask(_text("sync_this_course_8dae28"), _text("the_course_materials_will_be_downloaded_to_your_3f73d7"), "sync_36d337",
        () => _menus.Actions(id)?.CanChange == true, () =>
        {
            if (!_menus.SetSynced(id, true)) return false;
            _session.Go(ShellPage.Course(id)); // Home until the engine has it
            return true;
        });

    /// <summary>False when another dialog is open: the name goes back to its field.</summary>
    private bool AskExtension(string name)
    {
        if (IsDialogOpen) return false;
        Ask(_text("change_the_file_extension_640640"), _text("the_file_may_open_in_a_different_app_or_stop_ope_3d9707"), "change_extension_4219bf", () => _course.Shown?.CanEdit == true, () => _course.ConfirmExtension() || !_course.IsAsking, () => !_course.IsAsking);
        return true;
    }

    private string Named(string key, string name) => string.Format(CultureInfo.CurrentCulture, _text(key), name);

    /// <param name="can">Asked again whenever the engine changes: a sync may start while the question is open.</param>
    /// <param name="isOver">There is nothing left to answer.</param>
    /// <param name="yes">False when it could not be done after all, which leaves the question open.</param>
    /// <param name="cover">Of the course it is about, beside the words.</param>
    private void Ask(string title, string detail, string answer, Func<bool> can, Func<bool> yes, Func<bool>? isOver = null, Border? cover = null)
    {
        var dialog = Question(title, _text(answer), cover is null ? Wrapped(detail) : Look.Row(16, cover, Wrapped(detail), null));
        dialog.PrimaryButtonClick += (_, args) => args.Cancel = !yes();
        ShowQuestion(dialog, () =>
        {
            dialog.IsPrimaryButtonEnabled = can();
            if (isOver?.Invoke() == true) dialog.Hide();
        });
    }

    internal void RenameFolder(long id)
    {
        if (IsDialogOpen) return;
        _menus.OpenRename(id);
        if (_menus.Renaming is not { } start) return;
        var name = new TextBox { Text = start.Folder, PlaceholderText = _text("folder_name_048eb0") };
        AutomationProperties.SetName(name, _text("folder_name_048eb0"));
        AutomationProperties.SetAutomationId(name, "dialog.rename.name");
        name.Loaded += (_, _) => name.SelectAll();
        var problem = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Warning };
        var busy = new ProgressBar { IsIndeterminate = true, Visibility = Visibility.Collapsed };
        AutomationProperties.SetName(busy, _text("applying_31a062"));
        var dialog = Question(start.Title, _text("rename_4133b8"), new StackPanel { Spacing = 12, Children = { Wrapped(_text("the_files_stay_synced_beepbar_moves_the_folder_a_3232e1")), name, problem, busy } });
        name.TextChanged += (_, _) => Draw();
        dialog.PrimaryButtonClick += (_, args) =>
        {
            _menus.SubmitRename(name.Text);
            args.Cancel = _menus.Renaming is not null; // the dialog goes when the folder has moved
            Draw();
        };
        dialog.Closed += (_, _) => _menus.CloseRename();
        ShowQuestion(dialog, Draw);

        void Draw()
        {
            if (_menus.Renaming is not { } rename) { dialog.Hide(); return; }
            dialog.IsPrimaryButtonEnabled = rename.CanRename && !string.IsNullOrWhiteSpace(name.Text);
            name.IsReadOnly = rename.IsBusy; // disabled, it would lose the keyboard
            busy.Visibility = rename.IsBusy ? Visibility.Visible : Visibility.Collapsed;
            (problem.Message, problem.IsOpen) = (rename.Problem ?? "", rename.Problem is not null);
        }
    }

    private ContentDialog Question(string title, string answer, FrameworkElement content)
    {
        var look = Look.Of(this);
        var dialog = new ContentDialog
        {
            Title = title, Content = content, PrimaryButtonText = answer, CloseButtonText = _text("cancel_60cfce"), DefaultButton = ContentDialogButton.Primary,
            Background = look.Brush(look.IsDark ? "Surface2" : "LayerSolid"), BorderBrush = look.Brush("Hairline"),
        };
        AutomationProperties.SetName(dialog, title);
        // The key that chose in the menu, still held down, is not an answer.
        dialog.PreviewKeyDown += (_, e) => e.Handled = e.Key == VirtualKey.Enter && e.KeyStatus.WasKeyDown;
        return dialog;
    }

    private TextBlock Wrapped(string text)
    {
        var block = Look.Of(this).Text(text, "Body", "Secondary");
        (block.TextWrapping, block.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        return block;
    }

    private async void ShowQuestion(ContentDialog dialog, Action draw)
    {
        if (IsDialogOpen) return;
        draw();
        _menus.Changed += draw;
        try { await ShowAsync(dialog, SheetOpened); }
        catch (COMException error) { Debug.WriteLine(error); } // another dialog opened in the meantime
        finally { _menus.Changed -= draw; }
        SheetClosed?.Invoke();
    }
}
