using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;
using Windows.UI;

namespace BeepBar.App;

/// <summary>
/// The icons of the navigation, from the boards: the system's font has other ones. They are 24 by 24, and the row makes them smaller.
/// A PathIcon only fills, so these are the outlines of the boards' lines (1.6 wide, round).
/// </summary>
internal static class ShellIcons
{
    public static PathIcon Home() => Icon("M12.5,3.38L20.5,9.88C20.69,10.03 20.8,10.26 20.8,10.5L20.8,19C20.8,19.99 19.99,20.8 19,20.8L14.5,20.8C14.06,20.8 13.7,20.44 13.7,20L13.7,15.3L10.3,15.3L10.3,20C10.3,20.44 9.94,20.8 9.5,20.8L5,20.8C4.01,20.8 3.2,19.99 3.2,19L3.2,10.5C3.2,10.26 3.31,10.03 3.5,9.88L11.5,3.38C11.79,3.14 12.21,3.14 12.5,3.38ZM4.8,10.88L4.8,19C4.8,19.11 4.89,19.2 5,19.2L8.7,19.2L8.7,14.5C8.7,14.06 9.06,13.7 9.5,13.7L14.5,13.7C14.94,13.7 15.3,14.06 15.3,14.5L15.3,19.2L19,19.2C19.11,19.2 19.2,19.11 19.2,19L19.2,10.88L12,5.03Z");
    public static PathIcon Bookmark() => Icon("M18.8,4.5L18.8,20.5C18.8,21.14 18.09,21.52 17.56,21.17L12,17.46L6.44,21.17C5.91,21.52 5.2,21.14 5.2,20.5L5.2,4.5C5.2,3.51 6.01,2.7 7,2.7L17,2.7C17.99,2.7 18.8,3.51 18.8,4.5ZM7,4.3C6.89,4.3 6.8,4.39 6.8,4.5L6.8,19.01L11.56,15.83C11.82,15.66 12.18,15.66 12.44,15.83L17.2,19.01L17.2,4.5C17.2,4.39 17.11,4.3 17,4.3Z");
    public static PathIcon Tray() => Icon("M18.56,4.76L21.26,13.26C21.26,13.26 21.27,13.27 21.27,13.27C21.27,13.29 21.28,13.31 21.28,13.33C21.28,13.34 21.28,13.34 21.28,13.34C21.29,13.37 21.29,13.39 21.3,13.41C21.3,13.42 21.3,13.42 21.3,13.42C21.3,13.45 21.3,13.47 21.3,13.5L21.3,19C21.3,19.99 20.49,20.8 19.5,20.8L4.5,20.8C3.51,20.8 2.7,19.99 2.7,19L2.7,13.5C2.7,13.47 2.7,13.45 2.7,13.42C2.7,13.42 2.7,13.42 2.7,13.41C2.71,13.39 2.71,13.37 2.72,13.34C2.72,13.34 2.72,13.34 2.72,13.33C2.72,13.31 2.73,13.29 2.73,13.27C2.73,13.27 2.74,13.26 2.74,13.26L5.44,4.76C5.54,4.43 5.85,4.2 6.2,4.2L17.8,4.2C18.15,4.2 18.46,4.43 18.56,4.76ZM15.99,14.3L15.22,15.86C15.08,16.13 14.8,16.3 14.5,16.3L9.5,16.3C9.2,16.3 8.92,16.13 8.78,15.86L8.01,14.3L4.3,14.3L4.3,19C4.3,19.11 4.39,19.2 4.5,19.2L19.5,19.2C19.61,19.2 19.7,19.11 19.7,19L19.7,14.3ZM6.79,5.8L4.59,12.7L8.5,12.7C8.8,12.7 9.08,12.87 9.22,13.14L9.99,14.7L14.01,14.7L14.78,13.14C14.92,12.87 15.2,12.7 15.5,12.7L19.41,12.7L17.21,5.8Z");

    /// <summary>The tile of a course that is not synced (.th.off). Every row can show the same picture.</summary>
    public static ImageSource OffTile(Look look)
    {
        string svg = $"""
            <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none">
            <rect width="24" height="24" rx="6" {Paint("fill", look.Brush("Fill2").Color)}/>
            <rect x=".5" y=".5" width="23" height="23" rx="5.5" {Paint("stroke", look.Brush("Hairline").Color)}/>
            <g transform="translate(6 6) scale(.5)" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" {Paint("stroke", look.Brush("Secondary").Color)}>
            <path d="M7 18h10a4 4 0 0 0 .7-7.9A6 6 0 0 0 6.6 9.3 4.3 4.3 0 0 0 7 18z"/><path d="m4 4 16 16"/></g></svg>
            """;
        var picture = new SvgImageSource();
        Load(picture, svg);
        return picture;
    }

    public static ImageIcon Tile(ImageSource picture)
    {
        var icon = new ImageIcon { Source = picture, Width = 24, Height = 24 };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        return icon;
    }

    private static string Paint(string what, Color color) =>
        FormattableString.Invariant($"{what}=\"#{color.R:x2}{color.G:x2}{color.B:x2}\" {what}-opacity=\"{color.A / 255.0:0.###}\"");

    private static async void Load(SvgImageSource picture, string svg)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(Encoding.UTF8.GetBytes(svg).AsBuffer());
            stream.Seek(0);
            await picture.SetSourceAsync(stream);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            // Only a decoration: the row has its name.
        }
    }

    private static PathIcon Icon(string data) => new() { Width = 24, Height = 24, Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data) };
}
