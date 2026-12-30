using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>What the user does to the files of Home: the menu, the keys, the name in its row and the preview (#978).</summary>
internal sealed partial class HomeView
{
    private QuickLook? _preview;
    /// <summary>The user has just asked to rename: the field takes the keyboard from wherever it is.</summary>
    private bool _wantsField;
    /// <summary>The files changed while the user was typing a name.</summary>
    private bool _filesAreOld;

    /// <summary>For the checks and the boards.</summary>
    internal QuickLook? Shown => _preview;
    internal HomePage? Drawn => _shown;

    /// <summary>Made when it opens: what can be done changes without the row.</summary>
    internal void Fill(MenuFlyout menu, HomeFileRow file)
    {
        menu.Items.Clear();
        var offers = _session.Menu(file);
        FileMenu.Fill(menu, _look, _text, isThere: _session.PathOf(file) is not null, canPreview: offers.Preview is not null, offers.CanEdit, offers.Folders,
            new(() => Preview(file), () => _session.OpenFile(file), () => _session.Reveal(file), () => Rename(file), folder => _session.Move(file, folder), () => Copy(file), () => _session.Trash(file)));
        menu.Items.Add(new MenuFlyoutSeparator());
        FileMenu.Add(menu, _text("open_the_course_in_beepbar_37023a"), "\uE7BE", () => _session.OpenCourse(file.CourseId));
    }

    /// <summary>The keys that the menu names; Enter is the click of the row.</summary>
    /// <returns>Whether the key was for the file.</returns>
    private bool Press(HomeFileRow file, VirtualKey key, VirtualKeyModifiers modifiers, bool isHeld)
    {
        Action? does = (key, modifiers) switch
        {
            (VirtualKey.Space, VirtualKeyModifiers.None) => () => Preview(file),
            (VirtualKey.F2, VirtualKeyModifiers.None) => () => Rename(file),
            (VirtualKey.Delete, VirtualKeyModifiers.None) => () => _session.Trash(file),
            (VirtualKey.R, VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu) => () => _session.Reveal(file),
            (VirtualKey.C, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift) => () => Copy(file),
            _ => null,
        };
        if (does is null) return false;
        // Held down, Delete would go on with the file that takes the place of this one.
        if (!isHeld) does();
        return true;
    }

    internal void Rename(HomeFileRow file)
    {
        _wantsField = true;
        _session.StartRename(file);
        if (_shown?.Renaming is null) _wantsField = false; // not now
    }

    private void Copy(HomeFileRow file)
    {
        if (_session.PathOf(file) is { } path) ClipboardText.Copy(path);
    }

    internal void Preview(HomeFileRow file)
    {
        if (_preview is not null || _session.PathOf(file) is null || _session.Preview(file) is not { } files) return;
        string course = _shown?.Cards.FirstOrDefault(card => card.Id == file.CourseId)?.ShortName ?? "";
        var preview = _preview = new QuickLook(this, files, files.Previews()[0], course, file.Hue, _scale, _text);
        _session.FilesChanged = () =>
        {
            files.Update();
            preview.Refresh();
        };
        preview.Closed += _ =>
        {
            (_preview, _session.FilesChanged) = (null, null);
            if (IsLoaded && _session.IsActive && !Look.IsUnderDialog(XamlRoot)) FocusFile(file);
        };
        preview.Open();
    }

    /// <summary>The row of the file has the keyboard again, wherever it is now.</summary>
    private void FocusFile(HomeFileRow file) =>
        Look.Below(_files.Root).OfType<Button>().FirstOrDefault(button => button.Tag is string tag && tag == $"file {file.Id}")?.Focus(FocusState.Programmatic);

    /// <summary>The row while its name is a field. With the tag of the row, the keyboard goes from one to the other and back.</summary>
    private Grid Field(HomeFileRow file)
    {
        var field = FileMenu.Field(_text, "home.files.rename", file.Name, _session.RenameText, () =>
        {
            bool isWanted = _wantsField;
            _wantsField = false;
            return isWanted || Focused()?.Tag is string tag && tag == $"file {file.Id}";
        }, name => _session.RenameText = name, _session.SubmitRename, _session.CancelRename);
        // In words: the field has a cross of its own, which empties it.
        var cancel = _look.Raised(_look.Text(_text("cancel_60cfce"), "Body"), _text("cancel_60cfce"), "home.files.rename.cancel", _session.CancelRename);
        (cancel.MinHeight, cancel.Padding) = (32, new Thickness(11, 4, 11, 4));
        (field.Tag, cancel.Tag) = ($"file {file.Id}", $"file {file.Id}");
        var row = Look.Row(10, FileIcon.Of(_look, file.Name), field, cancel);
        (row.MinHeight, row.Padding) = (RowHeight, new Thickness(10, 0, 4, 0));
        return row;
    }
}
