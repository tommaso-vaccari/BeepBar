using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Shapes;

namespace BeepBar.App;

// The controls of Windows with the measures of the boards. Their templates fix these numbers, with no resource to change them.

/// <summary>The buttons of the page's bar, with words of 14 (.tbb in win.css). The control's own are 12.</summary>
internal static class BarButtons
{
    internal static void Fit(CommandBar bar)
    {
        foreach (var button in bar.PrimaryCommands.OfType<AppBarButton>()) 
        {
            button.Loaded += (_, _) => Fit(button);
            button.SizeChanged += (_, _) => Fit(button); // one that was hidden gets its parts when it is first seen
        }
    }

    private static void Fit(AppBarButton button)
    {
        foreach (var part in Look.Below(button).OfType<FrameworkElement>())
        {
            if (part is TextBlock { Name: "TextLabel" } label) (label.FontSize, label.Translation) = (button.FontSize, new(0, -1.5f, 0)); // the larger line is lower than the icon by this much
            else if (part.Name == "SubItemChevronPanel" && button.Flyout is not null)
            {
                if (button.LabelPosition == CommandBarLabelPosition.Collapsed) part.MaxWidth = 0; // no arrow beside an icon alone
                else part.Visibility = Visibility.Visible;
            }
        }
    }
}

/// <summary>One choice of several in a menu, with the check of the boards and not a dot.</summary>
internal sealed partial class ChoiceItem : RadioMenuFlyoutItem
{
    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        if (GetTemplateChild("CheckGlyph") is FontIcon mark) mark.Glyph = "\uE73E";
    }
}

/// <summary>The tabs of the settings: a line as wide as the words under the one on screen (.tab in win.css).</summary>
internal static class Tabs
{
    // Not a class of its own: WinUI finds the style of a SelectorBarItem only for the type itself.
    internal static SelectorBarItem Tab(string text, object tag)
    {
        var tab = new SelectorBarItem { Text = text, Tag = tag, Padding = new Thickness(14, 8, 14, 5), Margin = new Thickness(0, 0, 4, 0) };
        tab.Loaded += (_, _) =>
        {
            foreach (var line in Look.Below(tab).OfType<Rectangle>().Where(part => part.Name == "PART_SelectionVisual"))
            {
                (line.Width, line.HorizontalAlignment, line.Margin, line.RadiusX, line.RadiusY) = (double.NaN, HorizontalAlignment.Stretch, new Thickness(14, 0, 14, 0), 1.5, 1.5);
                line.RenderTransform = null; // it makes the short line of the control four times as wide
            }
        };
        return tab;
    }
}
