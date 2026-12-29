using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The dialog with every keyboard shortcut (Ctrl+/).</summary>
internal static class ShortcutsSheet
{
    private const double Width = 940;

    public static ContentDialog Build(Look look, Func<string, string> text)
    {
        var dialog = new ContentDialog { Background = look.Brush(look.IsDark ? "Surface2" : "LayerSolid"), BorderBrush = look.Brush("Hairline") };
        // WinUI stops a dialog at 548: three columns need more, and scroll in a narrow window.
        dialog.Resources["ContentDialogMaxWidth"] = Width;
        dialog.Resources["ContentDialogTopOverlay"] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        dialog.Resources["ContentDialogPadding"] = new Thickness(28, 24, 28, 28);

        string title = text("keyboard_shortcuts_e627a0");
        AutomationProperties.SetName(dialog, title);
        var close = look.IconButton("\uE8BB", text("close_c35e5c"), "shortcuts.close", 32, dialog.Hide);
        ((FontIcon)close.Content).FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"];
        var header = Look.Row(12, Look.Icon("\uE765", 18, look.Brush("Label")), look.Text(title, "DialogTitle"), close);

        var columns = new Grid { ColumnSpacing = 20 };
        int row = 0;
        foreach (var group in ShellShortcuts.Groups(text))
        {
            var column = new StackPanel();
            var name = look.Text(group.Title, "CaptionStrong", "Secondary");
            name.Margin = new Thickness(0, 0, 0, 4);
            column.Children.Add(name);
            foreach (var shortcut in group.Rows) column.Children.Add(Row(shortcut, row++));
            AutomationProperties.SetAutomationId(column, $"shortcuts.group[{columns.ColumnDefinitions.Count}]");
            Grid.SetColumn(column, columns.ColumnDefinitions.Count);
            columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 260 });
            columns.Children.Add(column);
        }
        dialog.Content = new ScrollViewer
        {
            Content = new StackPanel { Spacing = 20, Width = Width - 72, Children = { header, columns } },
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollMode = ScrollMode.Auto,
        };
        return dialog;

        Grid Row(ShortcutRow shortcut, int index)
        {
            var label = look.Text(shortcut.Label, "Body");
            (label.TextWrapping, label.TextTrimming, label.LineHeight, label.VerticalAlignment) = (TextWrapping.Wrap, TextTrimming.None, 18, VerticalAlignment.Center); // two lines in the height of a row
            var keys = Look.Line(4, [.. shortcut.Keys.Select(look.KeyCap)]);
            keys.HorizontalAlignment = HorizontalAlignment.Left;
            var line = new Grid { ColumnSpacing = 12, MinHeight = 36, Children = { label, keys } };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.05, GridUnitType.Star) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(keys, 1);
            // Read as one: «Sincronizza ora, Ctrl R».
            AutomationProperties.SetName(line, $"{shortcut.Label}, {string.Join(' ', shortcut.Keys)}");
            AutomationProperties.SetAutomationId(line, $"shortcuts.row[{index}]");
            return line;
        }
    }
}
