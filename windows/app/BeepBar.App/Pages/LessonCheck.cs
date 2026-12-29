using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>The box of a lesson in a list, as large as the rows need it.</summary>
internal static class LessonCheck
{
    public static CheckBox Of(string title, bool isDone, bool isVisible, bool isEnabled, string id, Func<string, string> text, Action<PointerSpot?> tick)
    {
        var check = new CheckBox { IsChecked = isDone, IsEnabled = isEnabled, Opacity = isVisible ? 1 : 0, MinWidth = 0, MinHeight = 32, Width = 32, Padding = new Thickness(0), Margin = new Thickness(6, 0, -8, 0) };
        // Its ground is as large as the room for the pointer, and would cover the edge of a card (#850).
        if (Contrast.IsOn)
            foreach (string state in (string[])["Unchecked", "Checked"])
                foreach (string pointer in (string[])["", "PointerOver", "Pressed", "Disabled"]) check.Resources[$"CheckBoxBackground{state}{pointer}"] = Look.Clear;
        AutomationProperties.SetName(check, isDone ? $"{text("mark_as_to_do_220f3d")}: {title}" : string.Format(System.Globalization.CultureInfo.CurrentCulture, text("mark_as_done_aa72a0"), title));
        AutomationProperties.SetAutomationId(check, id);
        ToolTipService.SetToolTip(check, text(isDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"));
        var pressed = PointerPresses.Of(check);
        check.Click += (_, _) =>
        {
            check.IsChecked = isDone; // the engine decides, and may refuse
            tick(pressed());
        };
        return check;
    }
}

/// <summary>Tells a click of the pointer from one of the keys, which a button does not.</summary>
internal static partial class PointerPresses
{
    /// <summary>Asked by the click: where the pointer pressed the control for it, or null.</summary>
    public static Func<PointerSpot?> Of(UIElement control)
    {
        PointerSpot? at = null;
        // Handled ones too: a button takes both the press and Space for itself.
        control.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            var point = e.GetCurrentPoint(null).Position;
            // A finger lands further from itself than a mouse, whose reach is Windows' double click rectangle (4 by default).
            double reach = e.Pointer.PointerDeviceType == PointerDeviceType.Mouse ? Math.Max(GetSystemMetrics(36), GetSystemMetrics(37)) : 24;
            at = new(point.X, point.Y, reach);
        }), true);
        // A press dragged away from the control makes no click, and must not speak for the key that comes after.
        control.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, _) => at = null), true);
        return () =>
        {
            var pressed = at;
            at = null;
            return pressed;
        };
    }

    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetrics(int index);
}
