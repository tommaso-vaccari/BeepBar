using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BeepBar.App;

/// <summary>
/// The four layouts of the courses. At rest only the one in use has a width; the others keep their place and their name for
/// a screen reader, and open under the pointer, with the keyboard or with a tap on the one in use.
/// </summary>
internal sealed partial class HomeLayoutSwitch : UserControl
{
    private const double Side = 24;

    private static readonly (HomeLayout Layout, string Name, string Glyph)[] All =
    [
        (HomeLayout.Column, "one_card_per_course_1f62c4", "M5 4.5h14a1 1 0 0 1 1 1v5H4v-5a1 1 0 0 1 1-1zM4 14h16v4.5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1z"),
        (HomeLayout.Week, "week_a74686", "M5 6h14a1.5 1.5 0 0 1 1.5 1.5v11A1.5 1.5 0 0 1 19 20H5a1.5 1.5 0 0 1-1.5-1.5v-11A1.5 1.5 0 0 1 5 6zM8 3.5V8M16 3.5V8M4 10.5h16M9.5 10.5V20M14.5 10.5V20"),
        (HomeLayout.Mosaic, "mosaic_7abedd", "M5 4h7a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1zM16 4h3a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1h-3zM16 14h3a1 1 0 0 1 1 1v4a1 1 0 0 1-1 1h-3z"),
        (HomeLayout.Semester, "the_semester_39ce9f", "M4 20h16M6 17v-6h3v6zM11 17V4h3v13zM16 17V8h3v9z"),
    ];

    /// <summary>What the menu «Visualizza» lists too.</summary>
    public static IEnumerable<(HomeLayout Value, string Key)> Names => All.Select(item => (item.Layout, item.Name));

    private readonly ToggleButton[] _buttons;
    private readonly StackPanel _row;
    private readonly Border _track;
    private HomeLayout _shown;
    private bool _hover, _keyboard, _held;

    public HomeLayoutSwitch(Func<string, string> text, Action<HomeLayout> choose)
    {
        _buttons = Array.ConvertAll(All, item =>
        {
            var glyph = new Path
            {
                Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), item.Glyph), StrokeThickness = 1.7,
                StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round,
            };
            var button = new ToggleButton
            {
                Content = new Viewbox { Width = 16, Height = 16, Child = new Canvas { Width = Side, Height = Side, Children = { glyph } } },
                Height = Side, MinWidth = 0, MinHeight = 0, Padding = new Thickness(0), BorderThickness = new Thickness(0), CornerRadius = Look.SmallRadius,
            };
            AutomationProperties.SetName(button, text(item.Name));
            AutomationProperties.SetAutomationId(button, $"home.layout[{(int)item.Layout}]");
            ToolTipService.SetToolTip(button, text(item.Name));
            button.Click += (_, _) =>
            {
                button.IsChecked = item.Layout == _shown; // one is always on; another comes with the next drawing
                _held = item.Layout == _shown && !_held;
                Spread();
                if (item.Layout != _shown) choose(item.Layout);
            };
            return button;
        });
        _row = Look.Line(0, _buttons);
        _track = new Border { Child = _row, CornerRadius = Look.SmallRadius, Padding = new Thickness(2) };
        Content = _track;
        IsTabStop = false;
        AutomationProperties.SetName(this, text("course_layout_f86746"));
        AutomationProperties.SetAutomationId(this, "home.layout");
        PointerEntered += (_, _) => { _hover = true; Spread(); };
        PointerExited += (_, _) => { _hover = false; Spread(); };
        PointerCanceled += (_, _) => { _hover = false; Spread(); };
        GotFocus += (_, e) =>
        {
            _keyboard = e.OriginalSource is Control { FocusState: not FocusState.Pointer }; // a screen reader moves it from the program
            Spread();
        };
        LostFocus += (_, _) =>
        {
            if (XamlRoot is { } root && FocusManager.GetFocusedElement(root) is ToggleButton next && _buttons.Contains(next)) return;
            (_keyboard, _held) = (false, false);
            Spread();
        };
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Group(this);

    public void Show(Look look, HomeLayout layout)
    {
        _shown = layout;
        _track.Background = look.Brush("Fill2");
        for (int i = 0; i < All.Length; i++)
        {
            bool isOn = All[i].Layout == layout;
            var button = _buttons[i];
            button.IsChecked = isOn;
            if (look.IsContrast) button.BorderThickness = new Thickness(1); // the edge of the chosen one: see CONTRAST_STATES in gen-tokens.py
            button.Background = isOn ? look.Brush("ControlHover") : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            foreach (string state in new[] { "", "PointerOver", "Pressed" }) button.Resources[$"ToggleButtonBackgroundChecked{state}"] = look.Brush("ControlHover");
            ((Path)((Canvas)((Viewbox)button.Content).Child).Children[0]).Stroke = look.Brush(isOn ? "Label" : "Secondary");
        }
        Spread();
    }

    private void Spread()
    {
        bool open = _hover || _keyboard || _held;
        for (int i = 0; i < All.Length; i++)
        {
            bool isSeen = open || All[i].Layout == _shown;
            (_buttons[i].Width, _buttons[i].Opacity) = (isSeen ? Side : 0, isSeen ? 1 : 0);
            _buttons[i].Margin = new Thickness(open && i > 0 ? 2 : 0, 0, 0, 0);
        }
    }

    private sealed partial class Group(HomeLayoutSwitch owner) : FrameworkElementAutomationPeer(owner)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
    }
}
