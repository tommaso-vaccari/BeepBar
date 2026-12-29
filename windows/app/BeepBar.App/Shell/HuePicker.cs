using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.System;

namespace BeepBar.App;

/// <summary>The ten colours of a course in one row of a menu, as on the board WinCourseMenu. Left and Right choose, Enter or a click takes it.</summary>
internal sealed partial class HuePicker : MenuFlyoutItem
{
    public const int Count = 10;
    private const double Cell = 28;
    private readonly Look _look;
    private readonly int _current;
    private readonly Func<int, string> _name;
    private static int Index(long hue) => (int)((hue % Count + Count) % Count);
    /// <summary>«Colore di NAML: verde».</summary>
    public static string Says(Func<string, string> text, string course, long hue) => string.Format(System.Globalization.CultureInfo.CurrentCulture, text("colour_of_b0e36f"), course, text($"CourseHue{Index(hue)}"));
    private StackPanel? _dots;

    /// <summary>What a click takes.</summary>
    public int Hue { get; private set; }

    /// <param name="course">Its short name, for the screen reader.</param>
    /// <param name="current">As the engine says it.</param>
    public HuePicker(Look look, Func<string, string> text, string course, long current)
    {
        (_look, _current, _name, Hue) = (look, Index(current), hue => Says(text, course, hue), Index(current));
        Template = (ControlTemplate)XamlReader.Load("""
            <ControlTemplate TargetType="MenuFlyoutItem" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
                <Grid Background="Transparent" Padding="6,2,6,6"><StackPanel x:Name="Dots" Orientation="Horizontal" HorizontalAlignment="Left" /></Grid>
            </ControlTemplate>
            """);
        AutomationProperties.SetName(this, _name(_current));
        GotFocus += (_, _) => Draw();
        LostFocus += (_, _) => Draw();
        IsEnabledChanged += (_, _) => Draw();
    }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        _dots = (StackPanel)GetTemplateChild("Dots");
        for (int hue = 0; hue < Count; hue++) _dots.Children.Add(Look.Dot(Cell, _look.Brush("Fill2"), Look.Dot(18, _look.Cover(hue))));
        Draw();
    }

    /// <summary>A ring round the colour it has, and a ground under the one that the keyboard is on.</summary>
    private void Draw()
    {
        if (_dots is null) return;
        _dots.Opacity = IsEnabled ? 1 : .4;
        for (int hue = 0; hue < Count; hue++)
        {
            var dot = (Border)_dots.Children[hue];
            (dot.BorderBrush, dot.BorderThickness) = (_look.Brush("Label"), new Thickness(hue == _current ? 2 : 0));
            // The ground has no colour of its own in a contrast theme (#850).
            dot.Background = hue == Hue && FocusState == FocusState.Keyboard ? _look.Brush(_look.IsContrast ? "Accent" : "RowSelected") : null;
        }
    }

    protected override void OnKeyDown(KeyRoutedEventArgs e)
    {
        int step = e.Key switch { VirtualKey.Left => Count - 1, VirtualKey.Right => 1, _ => 0 };
        if (step == 0) { base.OnKeyDown(e); return; }
        e.Handled = true;
        Move((Hue + step) % Count);
    }

    internal void Move(int hue)
    {
        Hue = hue;
        Draw();
        AutomationProperties.SetName(this, _name(hue));
        FrameworkElementAutomationPeer.CreatePeerForElement(this)
            .RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, _name(hue), "course.hue");
    }

    protected override void OnPointerPressed(PointerRoutedEventArgs e)
    {
        // Beside the dots there is no colour to choose.
        if (_dots is not null && e.GetCurrentPoint(_dots).Position.X / Cell is var at && at is >= 0 and < Count) Hue = (int)at;
        base.OnPointerPressed(e);
    }
}
