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
            else if (part.Name == "SubItemChevronPanel") part.MaxWidth = 0; // no arrow beside a button that opens a menu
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
        var tab = new SelectorBarItem { Text = text, Tag = tag };
        Space(tab, isNarrow: false);
        tab.Loaded += (_, _) => Fit(tab);
        tab.SizeChanged += (_, _) => Fit(tab); // the words are wider when it is the one on screen
        return tab;
    }

    /// <summary>
    /// The seven tabs (#985) need about 645 of width with the spaces of the boards: a narrower page has them closer together,
    /// or the last would be cut, since a SelectorBar neither wraps nor scrolls.
    /// </summary>
    internal static void Fit(SelectorBar bar, double width)
    {
        bool isNarrow = width < 680;
        // The first word stays where it is, over the cards.
        bar.Margin = new Thickness(isNarrow ? 12 : 6, 8, Look.PageInset, 4);
        foreach (var tab in bar.Items) Space(tab, isNarrow);
    }

    private static void Space(SelectorBarItem tab, bool isNarrow)
        => (tab.Padding, tab.Margin) = isNarrow ? (new Thickness(8, 8, 8, 5), new Thickness(0)) : (new Thickness(14, 8, 14, 5), new Thickness(0, 0, 4, 0));

    // The control draws a short line four times as wide, with an animation that needs its transform: without it the app closes.
    private static void Fit(SelectorBarItem tab)
    {
        const double scale = 4, radius = 1.5;
        foreach (var line in Look.Below(tab).OfType<Rectangle>().Where(part => part.Name == "PART_SelectionVisual"))
            (line.Width, line.HorizontalAlignment, line.RadiusX, line.RadiusY) = (Math.Max(0, tab.ActualWidth - tab.Padding.Left - tab.Padding.Right) / scale, HorizontalAlignment.Center, radius / scale, radius);
    }
}
