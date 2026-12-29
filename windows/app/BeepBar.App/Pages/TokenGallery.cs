#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>
/// Every generated colour and text style, light and dark side by side (#476):
/// <c>BeepBar.exe --preview-tokens [palette] --snapshot tokens.png</c>.
/// </summary>
internal static class TokenGallery
{
    public static bool TryLaunch(out Window? window)
    {
        window = null;
        string[] args = Environment.GetCommandLineArgs();
        int index = Array.IndexOf(args, "--preview-tokens");
        if (index < 0) return false;
        string palette = index + 1 < args.Length && !args[index + 1].StartsWith("--", StringComparison.Ordinal) ? args[index + 1] : "Politecnico";
        var both = new Grid { Width = 1600, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        both.ColumnDefinitions.Add(new ColumnDefinition());
        both.ColumnDefinitions.Add(new ColumnDefinition());
        var source = new Uri($"ms-appx:///Theme/Palette.{palette}.xaml");
        both.Children.Add(Column(palette, "Light", ElementTheme.Light, new ResourceDictionary { Source = source }));
        var dark = Column(palette, "Dark", ElementTheme.Dark, new ResourceDictionary { Source = source });
        Grid.SetColumn(dark, 1);
        both.Children.Add(dark);

        window = new Window { Title = "BeepBar tokens", Content = new ScrollViewer { Content = both } };
        window.AppWindow.Resize(new Windows.Graphics.SizeInt32(1640, 1000));
        int snapshot = Array.IndexOf(args, "--snapshot");
        if (snapshot >= 0 && snapshot + 1 < args.Length) HomePreview.CaptureOnLoad(window, both, args[snapshot + 1], includeBounds: false);
        window.Activate();
        return true;
    }

    private static StackPanel Column(string palette, string mode, ElementTheme theme, ResourceDictionary colours)
    {
        var values = (ResourceDictionary)colours.ThemeDictionaries[mode];
        Brush Token(string key) => (Brush)values[key];
        var column = new StackPanel { RequestedTheme = theme, Background = Token("BbMicaBrush"), Padding = new Thickness(24), Spacing = 16 };
        TextBlock Text(string text, string style, string brush = "BbLabelBrush") => new()
        {
            Text = text, Style = (Style)Application.Current.Resources[style], Foreground = Token(brush), TextTrimming = TextTrimming.CharacterEllipsis,
        };
        column.Children.Add(Text($"{palette} · {mode}", "BbTitleTextStyle"));

        var swatches = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, ItemWidth = 124, ItemHeight = 64, MaximumRowsOrColumns = 6 };
        foreach (string key in values.Keys.OfType<string>().Where(k => k.StartsWith("Bb", StringComparison.Ordinal) && k.EndsWith("Brush", StringComparison.Ordinal)).Order(StringComparer.Ordinal))
        {
            var cell = new StackPanel { Spacing = 4, Margin = new Thickness(0, 0, 8, 8) };
            cell.Children.Add(new Border { Height = 32, Background = Token(key), BorderBrush = Token("BbHairlineBrush"), BorderThickness = new Thickness(1), CornerRadius = (CornerRadius)Application.Current.Resources["BbRadiusControl"] });
            cell.Children.Add(Text(key[2..^5], "BbCaptionTextStyle", "BbSecondaryBrush"));
            swatches.Children.Add(cell);
        }
        column.Children.Add(swatches);

        var shared = Application.Current.Resources.MergedDictionaries.First(d => d.ContainsKey("BbFontText"));
        foreach (string key in shared.Keys.OfType<string>().Where(k => k.EndsWith("TextStyle", StringComparison.Ordinal)).Order(StringComparer.Ordinal))
            column.Children.Add(Text(key[2..^9] + " · Aa Lezione 12", key));
        return column;
    }
}
#endif
