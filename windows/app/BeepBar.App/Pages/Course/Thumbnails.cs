using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Data.Pdf;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Windows.Storage.Streams;
using FileAttributes = System.IO.FileAttributes;

namespace BeepBar.App;

/// <summary>
/// The pictures of the files of one course (#810): the first page of a PDF, and what Windows shows of any other file. A file
/// keeps its glyph until there is one, and for ever when there is none. UI thread only; the reading is done elsewhere.
/// </summary>
/// <param name="settle">Waits before a file is read: a list that scrolls fast reads nothing of what it passes.</param>
/// <param name="draw">Makes the picture of a file, that many pixels wide.</param>
/// <param name="limit">How long a file can take. Windows and the programs that draw for it can stay on a damaged file for ever.</param>
internal sealed class Thumbnails(Func<CancellationToken, Task>? settle = null, Func<string, uint, Task<BitmapImage?>>? draw = null, TimeSpan? limit = null)
{
    /// <summary>A file, one state of it and how many pixels wide. A file that changed never shows its old picture.</summary>
    private readonly record struct Key(string Path, DateTimeOffset Modified, long Bytes, int Pixels);

    /// <summary>Files of OneDrive that are not on this computer: reading one would download it.</summary>
    private const FileAttributes Away = FileAttributes.Offline | (FileAttributes)0x40000 /* recall on open */ | (FileAttributes)0x400000 /* recall on data access */;

    private readonly Func<CancellationToken, Task> _settle = settle ?? (stop => Task.Delay(120, stop));
    private readonly Func<string, uint, Task<BitmapImage?>> _draw = draw ?? DrawAsync;
    private readonly TimeSpan _limit = limit ?? TimeSpan.FromSeconds(10);
    /// <summary>Null for a file without a picture: it is not asked again.</summary>
    private readonly BoundedCache<Key, BitmapImage?> _made = new(600, 48 * 1024 * 1024);
    private readonly SemaphoreSlim _atOnce = new(2);

    private readonly List<Task> _making = [];

    /// <summary>How many files were read, for the checks.</summary>
    internal int Read { get; private set; }
    /// <summary>Every picture that is wanted now is there, for the checks.</summary>
    internal Task Settled => Task.WhenAll([.. _making]);

    /// <summary>The page was left: it can be some time until its memory is collected.</summary>
    public void Clear() => _made.Clear();

    /// <param name="path">Where the file is, null when it is not here.</param>
    /// <param name="side">Of the square the picture is in.</param>
    /// <param name="scale">Pixels in a point.</param>
    /// <param name="fills">As large as the picture is, up to that square.</param>
    public Grid Of(CourseFileRow file, string? path, FrameworkElement glyph, double side, double scale, Brush line, bool fills = false)
    {
        var place = new Grid { Width = fills ? double.NaN : side, Height = fills ? double.NaN : side, IsHitTestVisible = false, Children = { glyph } };
        AutomationProperties.SetAccessibilityView(place, AccessibilityView.Raw);
        if (path is null || !CourseFiles.Opens(path)) return place;
        var key = new Key(path, file.Version.Modified, file.Version.Bytes, (int)Math.Ceiling(side * scale));
        if (_made.TryGet(key, out var known))
        {
            if (known is not null) Show(known);
            return place;
        }
        CancellationTokenSource? wanted = null;
        place.Loaded += async (_, _) =>
        {
            if (wanted is not null) return;
            var mine = wanted = new CancellationTokenSource();
            var made = MakeAsync(key, mine.Token);
            _making.Add(made);
            var picture = await made;
            _making.Remove(made);
            if (picture is not null && !mine.IsCancellationRequested) Show(picture);
        };
        // An Unloaded can come after the next Loaded.
        place.Unloaded += (_, _) =>
        {
            if (place.IsLoaded) return;
            wanted?.Cancel();
            wanted = null;
        };
        return place;

        void Show(BitmapImage picture)
        {
            double fit = Math.Min(side / Math.Max(picture.PixelWidth, picture.PixelHeight), 1 / scale); // a small one is not blown up
            place.Children.Clear();
            place.Children.Add(new Border
            {
                Width = picture.PixelWidth * fit, Height = picture.PixelHeight * fit, CornerRadius = Look.SmallRadius, BorderBrush = line, BorderThickness = new Thickness(1),
                Background = new ImageBrush { ImageSource = picture, Stretch = Stretch.Fill }, BackgroundSizing = BackgroundSizing.OuterBorderEdge,
            });
        }
    }

    /// <summary>Null without a picture, or when nobody waits for it any more.</summary>
    private async Task<BitmapImage?> MakeAsync(Key key, CancellationToken stop)
    {
        try
        {
            await _settle(stop);
            await _atOnce.WaitAsync(stop);
        }
        catch (OperationCanceledException) { return null; }
        try
        {
            if (_made.TryGet(key, out var known)) return known; // another tile of the same file
            var drawing = _draw(key.Path, (uint)key.Pixels);
            try { return Keep(key, await drawing.WaitAsync(_limit)); }
            catch (TimeoutException)
            {
                _ = KeepLateAsync(key, drawing);
                throw; // the others get its turn
            }
        }
        // It is away, or another program has it now: the next time it can be there.
        catch (IOException) { return null; }
        // A file that is damaged, protected or takes too long: whatever it is, its glyph stays.
        catch (Exception error)
        {
            Debug.WriteLine(error);
            _made.Add(key, null, 0);
            return null;
        }
        finally { _atOnce.Release(); }
    }

    private BitmapImage? Keep(Key key, BitmapImage? picture)
    {
        Read++;
        _made.Add(key, picture, picture is null ? 0 : 4L * picture.PixelWidth * picture.PixelHeight);
        return picture;
    }

    /// <summary>A disk that was asleep: its picture is there the next time the file is drawn.</summary>
    private async Task KeepLateAsync(Key key, Task<BitmapImage?> drawing)
    {
        try { Keep(key, await drawing); }
        catch (Exception error) { Debug.WriteLine(error); } // its glyph stays
    }

    private static async Task<BitmapImage?> DrawAsync(string path, uint pixels)
    {
        using var drawn = FilePreview.KindOf(path) == PreviewKind.Pdf ? await PageAsync(path, pixels) : await OfWindowsAsync(path, pixels);
        if (drawn is null) return null;
        var picture = new BitmapImage();
        await picture.SetSourceAsync(drawn);
        return picture.PixelWidth > 0 && picture.PixelHeight > 0 ? picture : null;
    }

    private static async Task<IRandomAccessStream?> PageAsync(string path, uint pixels)
    {
        using var file = await Task.Run(() =>
        {
            ThrowIfAway(path);
            return FilePreview.Hold(path);
        });
        // To the end, even when nobody waits any more: Windows draws from the file on threads of its own.
        var pdf = await PdfDocument.LoadFromStreamAsync(file.AsRandomAccessStream());
        if (pdf.PageCount == 0) return null;
        using var page = pdf.GetPage(0);
        double scale = pixels / Math.Max(page.Size.Width, page.Size.Height);
        var drawn = new InMemoryRandomAccessStream();
        await page.RenderToStreamAsync(drawn, new PdfPageRenderOptions
        {
            DestinationWidth = (uint)Math.Max(1, page.Size.Width * scale), DestinationHeight = (uint)Math.Max(1, page.Size.Height * scale), BitmapEncoderId = BitmapEncoder.BmpEncoderId, // nothing to compress: it is read at once
        });
        drawn.Seek(0);
        return drawn;
    }

    /// <summary>The picture that Explorer shows, which it keeps too. The icon of a kind of file is none.</summary>
    private static async Task<IRandomAccessStream?> OfWindowsAsync(string path, uint pixels)
    {
        await Task.Run(() => ThrowIfAway(path));
        var file = await StorageFile.GetFileFromPathAsync(path);
        var picture = await file.GetThumbnailAsync(ThumbnailMode.SingleItem, pixels, ThumbnailOptions.ResizeThumbnail);
        if (picture is { Type: ThumbnailType.Image, Size: > 0 }) return picture;
        picture?.Dispose();
        return null;
    }

    private static void ThrowIfAway(string path)
    {
        if ((File.GetAttributes(path) & Away) != 0) throw new IOException("The file is not on this computer.");
    }
}
