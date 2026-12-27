using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace BeepBar.App;

/// <summary>Gives the course 101 a Moodle picture on a page that is on screen, and takes it away again (#810).</summary>
internal sealed class PictureCheck(FrameworkElement view, ParityContext context, Action<bool, string> expect)
{
    private const long Course = 101;
    private const int Wide = 320, High = 180;
    private static readonly (int, long) List = (Model.Courses, 0);

    /// <param name="isShown">Whether the page shows the picture.</param>
    /// <param name="snapshot">Where the page with the picture is saved, beside the capture of the board.</param>
    public async Task RunAsync(Func<bool> isShown, string snapshot)
    {
        var photos = CourseArtwork.Photos!;
        string before = context.Documents[List];
        expect(!isShown(), "a course without a picture has its colour");

        var came = new TaskCompletionSource();
        photos.Changed += Seen;
        var list = JsonNode.Parse(before)!;
        list["courses"]!.AsArray().First(course => (long)course!["id"]! == Course)!["imageUrl"] = "https://example.invalid/picture.png";
        context.Documents[List] = list.ToJsonString();
        context.Images[Course] = await PictureAsync();
        photos.Published(EngineEventKind.Courses);
        photos.Published(EngineEventKind.CourseImages);
        await came.Task.WaitAsync(TimeSpan.FromSeconds(10));
        await DrawnAsync();
        expect(isShown(), "the picture of the course takes the place of its colour");
        string[] arguments = Environment.GetCommandLineArgs();
        if (Array.IndexOf(arguments, "--snapshot") is >= 0 and var at) await PreviewCapture.Save((FrameworkElement)view, Path.Combine(Path.GetDirectoryName(Path.GetFullPath(arguments[at + 1]))!, snapshot), false);

        context.Documents[List] = before;
        photos.Published(EngineEventKind.Courses);
        await DrawnAsync();
        expect(!isShown(), "a course that has no picture any more has its colour again");
        photos.Changed -= Seen;

        void Seen(long course, CoursePicture? picture)
        {
            if (course == Course && picture is not null) came.TrySetResult();
        }
    }

    /// <summary>The middle of the picture is in the middle of the tile.</summary>
    public static bool Shows(Image tile) => tile.Source is WriteableBitmap bitmap && Shows(bitmap);

    public static bool Shows(WriteableBitmap bitmap)
    {
        byte[] pixels = bitmap.PixelBuffer.ToArray();
        int middle = (bitmap.PixelHeight / 2 * bitmap.PixelWidth + bitmap.PixelWidth / 2) * 4;
        return Math.Abs(pixels[middle] - 180) < 8 && Math.Abs(pixels[middle + 1] - 128) < 8 && Math.Abs(pixels[middle + 2] - 128) < 8;
    }

    private async Task DrawnAsync()
    {
        await CourseArtwork.ReadyForCapture();
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, done.SetResult);
        await done.Task;
        view.UpdateLayout();
    }

    private static async Task<byte[]> PictureAsync()
    {
        var pixels = new byte[Wide * High * 4];
        for (int y = 0, p = 0; y < High; y++)
        for (int x = 0; x < Wide; x++, p += 4)
            (pixels[p], pixels[p + 1], pixels[p + 2], pixels[p + 3]) = (180, (byte)(y * 255 / High), (byte)(x * 255 / Wide), 255);
        using var file = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, file);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, Wide, High, 96, 96, pixels);
        await encoder.FlushAsync();
        file.Seek(0);
        using var bytes = file.AsStreamForRead();
        using var copy = new MemoryStream();
        await bytes.CopyToAsync(copy);
        return copy.ToArray();
    }
}
