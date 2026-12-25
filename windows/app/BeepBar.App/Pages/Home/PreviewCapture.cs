#if DEBUG
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.Streams;

namespace BeepBar.App;

internal static class PreviewCapture
{
    internal static async Task Save(FrameworkElement root, string path, bool includeBounds)
    {
        root.UpdateLayout();
        double scale = root.XamlRoot.RasterizationScale;
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(root);
        // Rendering can finish a pending NavigationView resize. Read the resulting layout
        // so the compact-pane transition does not leave the PNG and bounds on different layouts.
        var bounds = includeBounds ? ReadBounds(root, scale) : null;
        using var reader = DataReader.FromBuffer(await bitmap.GetPixelsAsync());
        var pixels = new byte[reader.UnconsumedBufferLength];
        reader.ReadBytes(pixels);

        string folderPath = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(folderPath);
        var folder = await StorageFolder.GetFolderFromPathAsync(folderPath);
        var file = await folder.CreateFileAsync(Path.GetFileName(path), CreationCollisionOption.ReplaceExisting);
        using (var stream = await file.OpenAsync(FileAccessMode.ReadWrite))
        {
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
            encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight,
                96 * scale, 96 * scale, pixels);
            await encoder.FlushAsync();
        }

        if (bounds is not null)
        {
            var json = JsonSerializer.Serialize(bounds, new JsonSerializerOptions(JsonSerializerDefaults.Web) { WriteIndented = true });
            await File.WriteAllTextAsync(Path.ChangeExtension(path, ".boxes.json"), json);
        }
    }

    private static CaptureBounds ReadBounds(FrameworkElement root, double scale)
    {
        // Use the automation names from parity-elements.json and the same XAML surface as the PNG.
        // The layout transform gives bounds in capture-relative DIPs without a screen-coordinate/DPI round trip.
        var surface = new Rect(0, 0, root.ActualWidth, root.ActualHeight);
        var elements = new List<ElementBounds>();
        var capturedNames = new HashSet<string>(StringComparer.Ordinal);

        void Visit(DependencyObject node)
        {
            if (node is FrameworkElement element)
            {
                if (element.Visibility != Visibility.Visible) return;
                string id = AutomationProperties.GetAutomationId(element);
                if (!string.IsNullOrEmpty(id) && element.ActualWidth > 0 && element.ActualHeight > 0)
                {
                    var rect = element.TransformToVisual(root).TransformBounds(new Rect(0, 0, element.ActualWidth, element.ActualHeight));
                    if (rect.Right > surface.X && rect.Bottom > surface.Y && rect.X < surface.Right && rect.Y < surface.Bottom && capturedNames.Add(id))
                        elements.Add(new ElementBounds(id, rect.X, rect.Y, rect.Width, rect.Height));
                }
            }

            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++) Visit(VisualTreeHelper.GetChild(node, i));
        }

        Visit(root);
        return new CaptureBounds(scale, elements);
    }

    private sealed record CaptureBounds(double Scale, List<ElementBounds> Elements);
    private sealed record ElementBounds(string Name, double X, double Y, double W, double H);
}
#endif
