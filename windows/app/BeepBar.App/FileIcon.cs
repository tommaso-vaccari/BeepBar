using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>A sheet of paper with the kind of the file on it: the Mac's ComponentFileIcon.</summary>
internal static class FileIcon
{
    public static Grid Of(Look look, string fileName)
    {
        var (label, color) = Path.GetExtension(fileName).ToLowerInvariant() switch
        {
            ".pdf" => ("PDF", "Pdf"),
            ".ipynb" => ("NB", "Notebook"),
            ".zip" => ("ZIP", "Zip"),
            ".md" => ("MD", "Other"),
            _ => ("DOC", "Other"),
        };
        return Sheet(look, label, Resource<Brush>($"{color}Brush"), Resource<CornerRadius>("SheetRadius"));
    }

    /// <summary>A lesson, in the colour of its course.</summary>
    public static Grid Recording(Look look, long hue) => Sheet(look, "REC", look.CourseFill(hue), Resource<CornerRadius>("RecordingRadius"));

    private static T Resource<T>(string name) => (T)Application.Current.Resources[$"BbFile{name}"];

    private static Grid Sheet(Look look, string label, Brush color, CornerRadius corners)
    {
        var text = new TextBlock
        {
            Text = label, FontSize = Resource<double>("LabelSize"), FontWeight = FontWeights.Bold, Foreground = look.OnFill,
            IsTextScaleFactorEnabled = false, // it is part of a picture of fixed size
            LineHeight = 11, LineStackingStrategy = LineStackingStrategy.BlockLineHeight, HorizontalAlignment = HorizontalAlignment.Center,
        };
        var sheet = new Grid
        {
            Width = 24, Height = 30, Background = look.Brush("Surface2"), BorderBrush = look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = corners,
            Children =
            {
                new Border { Child = text, Background = color, CornerRadius = Resource<CornerRadius>("LabelRadius"), Padding = new Thickness(2, 0, 2, 0), Margin = new Thickness(0, 0, 0, 3), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom },
            },
        };
        AutomationProperties.SetAccessibilityView(sheet, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(text, AccessibilityView.Raw); // the name says it already
        return sheet;
    }
}
