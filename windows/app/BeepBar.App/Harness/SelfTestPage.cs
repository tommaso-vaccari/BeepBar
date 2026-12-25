using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BeepBar.App;

/// <summary>
/// The page the harness is checked with: parity.py knows each colour and position (SELF_TEST). Two widths go through
/// what every page uses, the fixture engine and the clock. Colours are literal: this page tests the capture, not the theme.
/// </summary>
internal static class SelfTestPage
{
    public static FrameworkElement Build(ParityContext context)
    {
        if (context.Engine.Read<TrayModel>(0, out var tray) != Status.Ok) throw new InvalidOperationException("The fixture engine has no TRAY.");
        var page = new Canvas { Background = new SolidColorBrush(ColorHelper.FromArgb(255, 32, 64, 96)) };
        AutomationProperties.SetAutomationId(page, "window");
        Add("selftest.block[0]", 20, 40, 100, 60, Colors.Red);
        Add("selftest.block[1]", 200, 120, 60, 40, Colors.Lime);
        Add("selftest.progress", 20, 240, 360 * tray!.Progress!.Value, 20, Colors.Blue);
        Add("selftest.clock", 20, 200, 20 * context.Time.GetLocalNow().Hour, 20, Colors.Yellow);
        return page;

        void Add(string name, double x, double y, double width, double height, Color color)
        {
            var block = new Border { Width = width, Height = height, Background = new SolidColorBrush(color) };
            AutomationProperties.SetAutomationId(block, name);
            Canvas.SetLeft(block, x);
            Canvas.SetTop(block, y);
            page.Children.Add(block);
        }
    }
}
