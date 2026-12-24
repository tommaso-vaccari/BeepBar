using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BeepBar.App;

/// <summary>A lecture that plays without a stream: it is where the engine left it, and does what it is told.</summary>
internal sealed class ParityPlayer : ILecturePlayer
{
    public event Action<LectureSignal>? Signalled;
    public event Action<PlaybackFailure>? Failed;
    public PlayerPreferences Chosen = new(1.5);
    public double Position { get; private set; }
    public double Duration => 5760;
    public bool IsMuted { get; set; }
    public bool Supports(double speed) => speed <= 2;

    public void Load(Uri stream, double startAt, double speed, bool plays, bool shows, string title, string course)
    {
        Position = startAt;
        Signalled?.Invoke(LectureSignal.Opened);
        if (plays) Play();
    }

    public void Play() => Signalled?.Invoke(LectureSignal.Playing);
    public void Pause() => Signalled?.Invoke(LectureSignal.Paused);
    public void Seek(double position) => Position = position;
    public void SetSpeed(double speed) { }
    public void Unload() { }
    public void Break(PlaybackFailure cause) => Failed?.Invoke(cause);
}

/// <summary>The slide of the boards, in the place of the video.</summary>
internal sealed partial class LectureSlide : UserControl
{
    public LectureSlide()
    {
        RequestedTheme = ElementTheme.Light;
        var look = Look.Of(this);
        var figure = new Canvas { Width = 214, Height = 118 };
        for (int i = 0; i < 3; i++)
        {
            var ring = new Ellipse { Width = 50 + i * 36, Height = 16 + i * 16, Stroke = look.Brush("Secondary"), Opacity = .3, RenderTransform = new RotateTransform { Angle = -22, CenterX = 25 + i * 18, CenterY = 8 + i * 8 } };
            Canvas.SetLeft(ring, 139 - ring.Width / 2);
            Canvas.SetTop(ring, 64 - ring.Height / 2);
            figure.Children.Add(ring);
        }
        figure.Children.Add(new Polyline { Stroke = look.Course(1), StrokeThickness = 2.5, Points = { new Point(25, 24), new Point(56, 79), new Point(86, 70), new Point(139, 64) } });
        var words = look.Text("Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle.", "Caption", "Secondary");
        (words.TextWrapping, words.MaxWidth) = (TextWrapping.Wrap, 270);
        var number = look.Text("NAML · Lezione 15", "CaptionStrong");
        number.Foreground = look.Course(1);
        var formula = look.Text("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)", "Heading");
        formula.FontFamily = new FontFamily("Cambria Math");
        var body = new StackPanel { Spacing = 10, Width = 640, Height = 360, Padding = new Thickness(50, 30, 50, 0), Children = { number, look.Text("Gradient descent and momentum", "PageTitle"), Look.Line(20, figure, words), formula } };
        Content = new Grid { Background = look.Brush("LayerSolid"), Children = { new Viewbox { Child = body } } };
    }
}
