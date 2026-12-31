using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace BeepBar.App;

/// <summary>What the items of the menu do.</summary>
internal sealed record FileMenuActions(Action Preview, Action Open, Action Reveal, Action Rename, Action<string> Move, Action Copy, Action Trash);

/// <summary>The menu of a file of a course and the field for its name: the same wherever the file is shown.</summary>
internal static class FileMenu
{
    /// <param name="isThere">The file is on the disk.</param>
    /// <param name="canPreview">BeepBar has what the preview says of it.</param>
    /// <param name="canEdit">It can be changed now.</param>
    /// <param name="folders">Where it can go: the path inside the course, and the name.</param>
    public static void Fill(MenuFlyout menu, Look look, Func<string, string> text, bool isThere, bool canPreview, bool canEdit, IReadOnlyList<(string Path, string Name)> folders, FileMenuActions does)
    {
        Add(menu, text("preview_5419f1"), "\uE890", does.Preview, isThere && canPreview, text("space_4492b2"));
        Add(menu, text("open_50fe3c"), "\uE7C3", does.Open, isThere, text("KeyEnter"));
        Add(menu, text("ShellShowInExplorer"), "\uE838", does.Reveal, isThere, "Ctrl+Alt+R");
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(menu, text("rename_4133b8"), "\uE70F", does.Rename, canEdit, "F2");
        if (folders.Count > 0)
        {
            menu.Items.Add(look.MenuTitle(text("move_to_21a374")));
            foreach (var (path, name) in folders) Add(menu, name, "\uE8B7", () => does.Move(path), canEdit);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(menu, text("copy_path_9fac60"), "\uE71B", does.Copy, isThere, $"Ctrl+{text("KeyShift")}+C");
        var trash = Add(menu, text("move_to_trash_c226bf"), "\uE74D", does.Trash, canEdit, text("KeyDelete"));
        if (canEdit && !look.IsContrast) trash.Icon.Foreground = look.Brush("Bad");
    }

    public static MenuFlyoutItem Add(MenuFlyout menu, string text, string glyph, Action click, bool isEnabled = true, string keys = "")
    {
        var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph }, IsEnabled = isEnabled, KeyboardAcceleratorTextOverride = keys };
        item.Click += (_, _) => click();
        menu.Items.Add(item);
        return item;
    }

    /// <summary>The name as a field: Enter renames, Esc leaves it as it was.</summary>
    /// <param name="name">The name that the file has.</param>
    /// <param name="typed">What is in the field, which may be another name that the engine did not take.</param>
    /// <param name="takesKeyboard">Asked when the field is there: a name that comes back minutes later, after a sync, does not take the keyboard from something else.</param>
    public static TextBox Field(Func<string, string> text, string id, string name, string typed, Func<bool> takesKeyboard, Action<string> type, Action submit, Action cancel)
    {
        var field = new TextBox { Text = typed, Style = (Style)Application.Current.Resources["DefaultTextBoxStyle"], MinHeight = 28, Padding = new Thickness(7, 3, 7, 3), Margin = new Thickness(0, 4, 0, 4), VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(field, text("new_name_dfca05"));
        AutomationProperties.SetAutomationId(field, id);
        field.TextChanged += (_, _) => type(field.Text);
        field.Loaded += (_, _) =>
        {
            if (!takesKeyboard()) return;
            field.Focus(FocusState.Programmatic);
            // As in Explorer: what is typed takes the place of the name and leaves the extension.
            int dot = field.Text.LastIndexOf('.');
            if (field.Text == name && dot > 0) field.Select(0, dot);
            else field.SelectAll();
        };
        field.KeyDown += (_, e) =>
        {
            // The list would move to another row and take the keyboard from the field.
            e.Handled = e.Key is VirtualKey.Enter or VirtualKey.Escape or VirtualKey.Up or VirtualKey.Down or VirtualKey.Left or VirtualKey.Right or VirtualKey.PageUp or VirtualKey.PageDown or VirtualKey.Home or VirtualKey.End or VirtualKey.Space;
            if (e.KeyStatus.WasKeyDown) return;
            if (e.Key == VirtualKey.Enter)
            {
                type(field.Text); // TextChanged comes later than the key
                submit();
            }
            else if (e.Key == VirtualKey.Escape) cancel();
        };
        return field;
    }
}
