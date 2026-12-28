using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>The box of a lesson in a list, as large as the rows need it.</summary>
internal static class LessonCheck
{
    public static CheckBox Of(string title, bool isDone, bool isVisible, bool isEnabled, string id, Func<string, string> text, Action tick)
    {
        var check = new CheckBox { IsChecked = isDone, IsEnabled = isEnabled, Opacity = isVisible ? 1 : 0, MinWidth = 0, MinHeight = 32, Width = 32, Padding = new Thickness(0), Margin = new Thickness(6, 0, -8, 0) };
        // Its ground is as large as the room for the pointer, and would cover the edge of a card (#850).
        if (Contrast.IsOn)
            foreach (string state in (string[])["Unchecked", "Checked"])
                foreach (string pointer in (string[])["", "PointerOver", "Pressed", "Disabled"]) check.Resources[$"CheckBoxBackground{state}{pointer}"] = Look.Clear;
        AutomationProperties.SetName(check, isDone ? $"{text("mark_as_to_do_220f3d")}: {title}" : string.Format(System.Globalization.CultureInfo.CurrentCulture, text("mark_as_done_aa72a0"), title));
        AutomationProperties.SetAutomationId(check, id);
        ToolTipService.SetToolTip(check, text(isDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"));
        check.Click += (_, _) =>
        {
            check.IsChecked = isDone; // the engine decides, and may refuse
            tick();
        };
        return check;
    }
}
