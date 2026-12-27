using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>The icons of the boards that the system's icon font does not have, 16 by 16 with a line of 1.</summary>
internal static class ShellIcons
{
    public static PathIcon Bookmark() => Icon("F0 M4.5,1 H11.5 A1.5,1.5 0 0 1 13,2.5 V15 L8,11.4 L3,15 V2.5 A1.5,1.5 0 0 1 4.5,1 Z M4.5,2 A0.5,0.5 0 0 0 4,2.5 V13.05 L8,10.17 L12,13.05 V2.5 A0.5,0.5 0 0 0 11.5,2 Z");

    public static PathIcon Tray() => Icon("F0 M4,2 H12 A2,2 0 0 1 14,4 V12 A2,2 0 0 1 12,14 H4 A2,2 0 0 1 2,12 V4 A2,2 0 0 1 4,2 Z "
        + "M4,3 A1,1 0 0 0 3,4 V9 H5.5 A0.5,0.5 0 0 1 6,9.5 A2,2 0 0 0 10,9.5 A0.5,0.5 0 0 1 10.5,9 H13 V4 A1,1 0 0 0 12,3 Z M3,10 V12 A1,1 0 0 0 4,13 H12 A1,1 0 0 0 13,12 V10 H10.95 A3,3 0 0 1 5.05,10 Z");

    public static PathIcon CloudOff() => Icon("F0 M4.5,13 H11.5 A3.5,3.5 0 0 0 11.9,6.02 A4,4 0 0 0 4.1,6.02 A3.5,3.5 0 0 0 4.5,13 Z M4.5,12 H11.5 A2.5,2.5 0 0 0 11.5,7 H11 A3,3 0 0 0 5,7 H4.5 A2.5,2.5 0 0 0 4.5,12 Z "
        + "M2.35,1.65 L14.35,13.65 L13.65,14.35 L1.65,2.35 Z");

    private static PathIcon Icon(string data) => new() { Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data) };
}
