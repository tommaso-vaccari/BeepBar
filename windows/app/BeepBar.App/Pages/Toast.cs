using System.Numerics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;

namespace BeepBar.App;

/// <summary>The message at the bottom of a page after something was done, with a button to take it back.</summary>
internal sealed partial class Toast : UserControl
{
    private const double Widest = 600, BarWidth = 4;
    /// <summary>As on the Mac. It stays while the pointer or the keyboard is on it.</summary>
    private static readonly TimeSpan Time = TimeSpan.FromSeconds(6);

    private readonly Border _root = new() { MinHeight = 52, BorderThickness = new Thickness(1), CornerRadius = Look.Radius, Shadow = new ThemeShadow(), Translation = new Vector3(0, 0, 32) };
    private readonly string _id;
    private readonly Control _speaker;
    private readonly DispatcherQueueTimer _end;
    private readonly Windows.Foundation.TypedEventHandler<DispatcherQueueTimer, object> _ended;
    private bool _held;

    /// <summary>The message is about to go, for the checks.</summary>
    internal bool IsRunning => _end.IsRunning;

    /// <param name="speaker">What the screen reader hears the message from: a control, because a panel has no peer and the app would end here.</param>
    /// <param name="ended">The time is over: the page takes the message away.</param>
    /// <param name="time">How long it stays; the checks give a short one.</param>
    public Toast(string id, Control speaker, Action ended, TimeSpan? time = null)
    {
        (_id, _speaker, Content, IsTabStop) = (id, speaker, _root, false);
        (Visibility, HorizontalAlignment, VerticalAlignment, Margin) = (Visibility.Collapsed, HorizontalAlignment.Center, VerticalAlignment.Bottom, new Thickness(20, 0, 20, 32));
        AutomationProperties.SetAutomationId(this, id);
        (_end = DispatcherQueue.CreateTimer()).Interval = time ?? Time;
        _end.IsRepeating = false;
        _ended = (_, _) =>
        {
            Stop();
            ended();
        };
        PointerEntered += (_, _) => Hold(true);
        PointerExited += (_, _) => Hold(false);
        GettingFocus += (_, _) => Hold(true);
        LostFocus += (_, _) => Hold(false);
        // It can come after the Loaded of a page that was moved: then the message is still there.
        Unloaded += (_, _) => { if (!IsLoaded) Stop(); };
    }

    // The timer is no part of the page, and with a handler left on it the garbage collector never frees the page it was on.
    private void Start()
    {
        Stop();
        _end.Tick += _ended;
        _end.Start();
    }

    private void Stop()
    {
        _end.Stop();
        _end.Tick -= _ended;
    }

    /// <param name="text">Null for no message.</param>
    /// <param name="isNew">It is said again and its time starts over.</param>
    public void Show(Look look, double scale, string? text, string glyph, (string Text, Action Click)? action, bool isNew)
    {
        Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
        if (text is null)
        {
            _root.Child = null;
            Stop();
            _held = false;
            return;
        }
        var says = look.Text(text, "Body");
        (says.TextWrapping, says.TextTrimming, says.MaxLines) = (TextWrapping.Wrap, TextTrimming.CharacterEllipsis, 3);
        Button? button = null;
        if (action is { } offered)
        {
            button = look.Raised(look.Text(offered.Text, "Body"), offered.Text, _id + ".button", offered.Click);
            (button.MinHeight, button.Padding) = (32, new Thickness(11, 4, 11, 4));
        }
        var row = Look.Row(12, Look.Icon(glyph, 16, look.Brush("Ok")), says, button);
        row.Padding = new Thickness(16, 9, 6, 9);
        var bar = new Border { Width = BarWidth, Background = look.Brush("Ok"), CornerRadius = new CornerRadius(BarWidth / 2), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 10, 0, 10) };
        _root.Child = new Grid { Children = { row, bar } };
        MaxWidth = Widest * scale;
        (_root.Background, _root.BorderBrush) = (look.Brush(look.IsDark ? "Surface2" : "LayerSolid"), look.Brush("Hairline"));
        if (!isNew) return;
        FrameworkElementAutomationPeer.CreatePeerForElement(_speaker).RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, text, _id);
        Stop();
        if (!_held) Start();
    }

    private void Hold(bool held)
    {
        _held = held;
        if (Visibility == Visibility.Collapsed) return;
        Stop();
        if (!held) Start();
    }
}
