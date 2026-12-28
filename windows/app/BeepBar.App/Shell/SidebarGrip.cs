using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>The edge of the sidebar: drag it, or use the arrows when it has the keyboard. A double click gives the usual width back.</summary>
internal sealed partial class SidebarGrip : UserControl
{
    private const double Step = 16;
    private readonly Border _line = new() { Width = 2, HorizontalAlignment = HorizontalAlignment.Left, Opacity = 0 };
    private (double Pointer, double Width)? _drag;

    public Func<double> Read { get; set; } = () => SidebarWidth.Least;
    public Action<double> Resize { get; set; } = _ => { };
    /// <summary>The user let go: the width is the one to remember.</summary>
    public Action Done { get; set; } = () => { };

    public SidebarGrip()
    {
        Content = new Grid { Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), Children = { _line } };
        (IsTabStop, UseSystemFocusVisuals) = (true, true);
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        PointerEntered += (_, _) => Light(true);
        PointerExited += (_, _) => Light(_drag is not null);
        PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(null).Properties.IsLeftButtonPressed || !CapturePointer(e.Pointer)) return;
            _drag = (e.GetCurrentPoint(null).Position.X, Read());
            e.Handled = true;
        };
        PointerMoved += (_, e) => { if (_drag is { } from) Resize(from.Width + e.GetCurrentPoint(null).Position.X - from.Pointer); };
        PointerReleased += (_, e) => ReleasePointerCapture(e.Pointer);
        PointerCaptureLost += (_, _) =>
        {
            if (_drag is null) return;
            _drag = null;
            Light(false);
            Done();
        };
        DoubleTapped += (_, _) => { Resize(SidebarWidth.Least); Done(); };
        KeyDown += (_, e) =>
        {
            if (e.Key is not (VirtualKey.Left or VirtualKey.Right)) return;
            e.Handled = true;
            Resize(Read() + (e.Key == VirtualKey.Right ? Step : -Step));
            Done();
        };
    }

    private void Light(bool on)
    {
        _line.Background = Look.Of(this).Brush("Accent");
        _line.Opacity = on ? 1 : 0;
    }
}
