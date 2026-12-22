using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace BeepBar.App;

/// <summary>Stand-in for the panel of #479: it opens BeepBar and quits.</summary>
internal static class TrayPanel
{
    public static FrameworkElement Build(TrayHost tray, Func<string, string> text)
    {
        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(4, 0, 0, 4) };
        header.Children.Add(new Image { Width = 24, Height = 24, Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")) });
        header.Children.Add(new TextBlock { Text = "BeepBar", Style = (Style)Application.Current.Resources["BbBodyStrongTextStyle"], VerticalAlignment = VerticalAlignment.Center });
        var open = new Button { Content = text("open_beepbar_769d77"), HorizontalAlignment = HorizontalAlignment.Stretch };
        open.Click += (_, _) => tray.OpenMain();
        var quit = new Button { Content = text("quit_beepbar_337fc3"), HorizontalAlignment = HorizontalAlignment.Stretch };
        quit.Click += (_, _) => tray.Quit();
        var panel = new StackPanel { Spacing = 8, Padding = new Thickness(16) };
        panel.Children.Add(header);
        panel.Children.Add(open);
        panel.Children.Add(quit);
        return panel;
    }
}
