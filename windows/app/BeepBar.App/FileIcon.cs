using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BeepBar.App;

/// <summary>A sheet of paper with the kind of the file on it: the Mac's ComponentFileIcon.</summary>
internal static partial class FileIcon
{
    public static Grid Of(Look look, string fileName, CourseMaterialIconKey? kind = null)
    {
        var (label, color) = Kind(kind ?? FromName(fileName));
        return Sheet(look, label, Resource<Brush>($"{color}Brush"), Resource<CornerRadius>("SheetRadius"));
    }

    internal static CourseMaterialIconKey FromName(string fileName) => Path.GetExtension(fileName).ToLowerInvariant() switch
    {
        ".pdf" => CourseMaterialIconKey.Pdf,
        ".ipynb" => CourseMaterialIconKey.Notebook,
        ".zip" => CourseMaterialIconKey.Zip,
        ".md" => CourseMaterialIconKey.Md,
        _ => CourseMaterialIconKey.Doc,
    };

    private static (string Label, string Color) Kind(CourseMaterialIconKey kind) => kind switch
    {
        CourseMaterialIconKey.Pdf => ("PDF", "Pdf"),
        CourseMaterialIconKey.Notebook => ("NB", "Notebook"),
        CourseMaterialIconKey.Zip => ("ZIP", "Zip"),
        CourseMaterialIconKey.Md => ("MD", "Other"),
        _ => ("DOC", "Other"),
    };

    /// <summary>The compact Mac folder silhouette, tinted with the current course palette.</summary>
    public static Grid Folder(Look look, long hue)
    {
        var course = look.Picture(hue).Color;
        var fill = new SolidColorBrush(look.IsDark ? Look.Mix(course, Resource<Color>("TintBlack"), .25)
            : Look.Mix(course, Resource<Color>("TintWhite"), .30));
        var folder = new Grid
        {
            Width = 22, Height = 21,
            Children =
            {
                new Border { Width = 9, Height = 5, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, CornerRadius = Resource<CornerRadius>("FolderTabRadius"), Background = fill },
                new Border { Height = 18, VerticalAlignment = VerticalAlignment.Bottom, CornerRadius = Resource<CornerRadius>("FolderBodyRadius"), Background = fill },
            },
        };
        AutomationProperties.SetAccessibilityView(folder, AccessibilityView.Raw);
        return folder;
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
                new Border { Child = text, Background = look.IsContrast ? look.Brush("Label") : color, CornerRadius = Resource<CornerRadius>("LabelRadius"), Padding = new Thickness(2, 0, 2, 0), Margin = new Thickness(0, 0, 0, 3), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom },
            },
        };
        AutomationProperties.SetAccessibilityView(sheet, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(text, AccessibilityView.Raw); // the name says it already
        return sheet;
    }
}
