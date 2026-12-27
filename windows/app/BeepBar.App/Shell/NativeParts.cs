using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Shapes;

namespace BeepBar.App;

// The controls of Windows with the measures of the boards. Their templates fix these numbers, with no resource to change them.

/// <summary>A button of the page's bar, with words of 14 (.tbb in win.css). The control's own are 12.</summary>
public sealed partial class BarButton : AppBarButton
{
    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        if (GetTemplateChild("TextLabel") is not TextBlock label) return;
        label.FontSize = FontSize;
        label.Translation = new(0, -1.5f, 0); // the larger line is lower than the icon by this much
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

/// <summary>A tab of the settings: strong words and a line as wide as them for the one on screen (.tab in win.css).</summary>
internal sealed partial class TabItem : SelectorBarItem
{
    public TabItem() => Padding = new Thickness(14, 8, 14, 5);

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        if (GetTemplateChild("PART_SelectionVisual") is Rectangle line) (line.Width, line.Margin, line.RadiusX, line.RadiusY) = (double.NaN, new Thickness(14, 0, 14, 0), 1.5, 1.5);
    }
}
