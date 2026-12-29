using System.Diagnostics;
using System.Globalization;
using System.Numerics;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Box = System.Drawing.RectangleF;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BeepBar.App;

/// <summary>
/// The guided tour over the window (#480): a veil with a cut-out, the card, the labels and a drawn cursor. It exists only
/// while the tour is open, and everything that moves in it ends by itself.
/// </summary>
internal sealed partial class TourOverlay : Grid
{
    private const double CardWidth = 340, WideCard = 440, Ring = 3, Thread = 20;
    private static readonly TimeSpan Slide = TimeSpan.FromMilliseconds(600), Fade = TimeSpan.FromMilliseconds(200);

    /// <summary>The card as the screen reader sees it: a dialog with a name.</summary>
    private sealed partial class Dialog : ContentControl
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

        private sealed partial class Peer(Dialog owner) : FrameworkElementAutomationPeer(owner)
        {
            protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Pane;
            protected override bool IsDialogCore() => true;
        }
    }

    private readonly TourState _tour;
    private readonly int _steps;
    private readonly Func<string, string> _text;
    private readonly Func<Func<string, FrameworkElement?>> _scan;
    private readonly Action _openTaskbar;
    private readonly Canvas _canvas = new();
    private readonly Path _veil = new(), _ring = new() { StrokeThickness = Ring, IsHitTestVisible = false };
    // Two: WinUI does not let the compositor move an element that has a transition of its own.
    private readonly Canvas _cursor = new() { IsHitTestVisible = false }, _pointer = new() { Opacity = 0, OpacityTransition = new ScalarTransition { Duration = Fade } };
    private readonly Ellipse _ripple = new() { Width = 30, Height = 30, StrokeThickness = 2 };
    private readonly Border _frame = new() { BorderThickness = new Thickness(1), CornerRadius = Look.Radius, Shadow = new ThemeShadow(), Translation = new Vector3(0, 0, 32) };
    /// <summary>In a scroller, for a window lower than the card. It stays there: what is put in it can take the keyboard at once.</summary>
    private readonly Border _body = new();
    private readonly Dialog _card = new() { IsTabStop = false, TabFocusNavigation = KeyboardNavigationMode.Cycle, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private readonly List<(TourStepsItemTagsItem Tag, FrameworkElement View, Path[] Threads)> _labels = [];
    private Border? _toast;
    private Grid? _foot;
    private Look _look;
    private TourFrame? _shown;

    // What the last placing was made from.
    private Size _size;
    private Box? _hole;
    private Dictionary<string, Box> _bounds = [];

    private Box? _from, _drawn;
    private long _slides;
    private bool _isSliding, _isMeasuring;

    /// <param name="steps">How many have a number.</param>
    /// <param name="scan">Looks at the window as it is now, and finds the elements that the steps name in it.</param>
    /// <param name="openTaskbar">Opens the page of Windows where the user keeps the icon in sight.</param>
    public TourOverlay(TourState tour, int steps, Func<string, string> text, Look look, Func<Func<string, FrameworkElement?>> scan, Action openTaskbar)
    {
        (_tour, _steps, _text, _look, _scan, _openTaskbar) = (tour, steps, text, look, scan, openTaskbar);
        AutomationProperties.SetAutomationId(this, "tour");
        AutomationProperties.SetAutomationId(_card, "tour.card");
        AutomationProperties.SetName(_card, text("beepbar_tour_b06d31"));
        _card.Content = _frame;
        _frame.Child = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false, Content = _body };
        _cursor.Children.Add(_pointer);
        _pointer.Children.Add(_ripple);
        Canvas.SetLeft(_ripple, -_ripple.Width / 2);
        Canvas.SetTop(_ripple, -_ripple.Height / 2);
        foreach (var part in new UIElement[] { _veil, _ring, _cursor, _card }) _canvas.Children.Add(part);
        Children.Add(_canvas);
        ElementCompositionPreview.SetIsTranslationEnabled(_cursor, true);
        ElementCompositionPreview.GetElementVisual(_ripple).Opacity = 0;

        // It takes the clicks. The cut-out lets them through only where the user may try something: see `Background` in `Draw`.
        Tapped += (_, e) => e.Handled = true;
        SizeChanged += (_, _) => Measure(always: true);
        Look.Follow(this, () =>
        {
            _look = Look.Of(this);
            if (_shown is { } frame) Draw(frame, hadFocus: HasFocus);
        });
        Loaded += (_, _) => LayoutUpdated += OnLayout;
        Unloaded += (_, _) => Stop();
    }

    /// <summary>Where the keyboard goes when it may go nowhere else.</summary>
    public Button? NextButton { get; private set; }
    public FrameworkElement Card => _card;

    /// <summary>What the step names and is no longer where the tour shows it. For the check: null when all of it is in place.</summary>
    public string? Adrift()
    {
        if (_shown is not { Step: var step } frame) return null;
        var find = _scan();
        var phase = step.Phases[Math.Min(frame.Phase, step.Phases.Length - 1)];
        if (phase.HasCutOut && Bounds(find(phase.Target), isWhole: false) != _hole) return phase.Target;
        return step.Tags.Select(tag => tag.Target).FirstOrDefault(id => Bounds(find(id), isWhole: true) != (_bounds.TryGetValue(id, out var had) ? had : (Box?)null));
    }

    /// <summary>The cut-out on screen.</summary>
    public Box? Hole => _drawn;
    /// <summary>The element that can be used through the cut-out, only in a step that asks to try it.</summary>
    public FrameworkElement? Open => _shown is { Step.Interactive: true } shown ? _scan()(shown.Step.Phases[shown.Phase].Target) : null;

    private bool HasFocus => XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is DependencyObject at && Look.Below(_card).Contains(at);

    /// <summary>Lets go of the window and of the frames it draws.</summary>
    public void Stop()
    {
        LayoutUpdated -= OnLayout;
        StopSliding();
        _shown = null; // a measure that is already queued finds nothing to measure
    }

    public void Show(TourFrame frame)
    {
        var before = _shown;
        _shown = frame;
        if (before?.Step != frame.Step)
        {
            // The first card gets the keyboard when it is in the window.
            Draw(frame, hadFocus: before is not null);
            if (before is null) _card.Loaded += (_, _) => { NextButton?.Focus(FocusState.Programmatic); Announce(); };
            else Announce();
            return;
        }
        foreach (var (tag, view, _) in _labels) view.Opacity = Has(tag, frame) ? 1 : 0;
        if (_toast is not null) Reveal(_toast, frame.Notification);
        if (before.Phase != frame.Phase) Measure(always: true);
        if (before.Cursor != frame.Cursor) MoveCursor(frame.CursorTime);
        if (before.Ripple != frame.Ripple) Click();
        if (before.IsFinal != frame.IsFinal) MoveCursor(default);
    }

    /// <summary>The keys of the tour. Those of a page that the user may try stay with it, except for Esc.</summary>
    /// <param name="isInside">The keyboard is on the card.</param>
    public void Press(KeyRoutedEventArgs e, bool isInside)
    {
        Action? act = (e.Key, isInside) switch
        {
            (VirtualKey.Escape, _) => _tour.End,
            (VirtualKey.Right, true) => _tour.Next,
            (VirtualKey.Left, true) => _tour.Back,
            _ => null,
        };
        if (act is null) return;
        e.Handled = true;
        if (!e.KeyStatus.WasKeyDown) act(); // held down, it would run through the steps
    }

    private void Announce()
    {
        if (_shown is not { Step: var step }) return;
        string says = string.Join(". ", new[] { step.Kicker, step.Title, step.Body }.Concat(step.Tags.Select(tag => tag.Title)).Where(part => !string.IsNullOrEmpty(part)));
        FrameworkElementAutomationPeer.CreatePeerForElement(_card).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.ImportantMostRecent, says, "tour.step");
    }

    private static bool Has(TourStepsItemTagsItem tag, TourFrame frame) => tag.Order <= frame.Tag;

    // ----- The parts -----

    private void Draw(TourFrame frame, bool hadFocus)
    {
        var step = frame.Step;
        foreach (var (_, view, _) in _labels) _canvas.Children.Remove(view);
        _labels.Clear();
        if (_toast is not null) _canvas.Children.Remove(_toast);
        _toast = null;

        _foot = null;
        var dark = _look.Brush("Scrim").Color;
        dark.A = 255;
        Background = step.Interactive ? null : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        (_veil.Fill, _ring.Stroke) = (new SolidColorBrush(dark) { Opacity = step.Dim }, _look.Brush("Accent"));
        DrawCursor(dark);

        var glass = _look.Brush("Acrylic").Color;
        glass.A = 255;
        (_frame.Background, _frame.BorderBrush) = (_look.IsContrast ? _look.Brush("Acrylic") : new AcrylicBrush { TintColor = glass, TintOpacity = .8, FallbackColor = glass }, _look.Brush("AcrylicBorder"));
        _body.Child = step.Kicker is null ? step.Tags.Length == 0 ? Welcome(step) : Finale(step) : Numbered(step);
        _card.TabFocusNavigation = step.Interactive ? KeyboardNavigationMode.Local : KeyboardNavigationMode.Cycle;
        if (hadFocus) NextButton!.Focus(FocusState.Programmatic);

        foreach (var tag in step.Tags)
        {
            var (view, threads) = Label(tag);
            view.Opacity = Has(tag, frame) ? 1 : 0;
            view.OpacityTransition = new ScalarTransition { Duration = Fade };
            _labels.Add((tag, view, threads));
            _canvas.Children.Insert(_canvas.Children.IndexOf(_cursor), view);
        }
        if (step.Notification)
        {
            _toast = Notification();
            (_toast.OpacityTransition, _toast.TranslationTransition) = (new ScalarTransition { Duration = Fade }, frame.IsFinal ? null : new Vector3Transition { Duration = Slide });
            Reveal(_toast, frame.Notification);
            _canvas.Children.Insert(_canvas.Children.IndexOf(_cursor), _toast);
        }
        Measure(always: true);
        MoveCursor(default);
    }

    private TextBlock Wrapped(string text, string style, string ink = "Label")
    {
        var block = _look.Text(text, style, ink);
        (block.TextWrapping, block.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        return block;
    }

    private TextBlock Title(TourStepsItem step, string style)
    {
        var title = Wrapped(step.Title, style);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        AutomationProperties.SetAutomationId(title, "tour.title");
        return title;
    }

    private Button Next(string label)
    {
        var button = new Button { Content = label, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        AutomationProperties.SetAutomationId(button, "tour.next");
        button.Click += (_, _) => _tour.Next();
        return NextButton = button;
    }

    private Button Quiet(string key, string id, Action click)
    {
        var button = _look.Plain(_look.Text(_text(key), "Body", "Secondary"), _text(key), id, click);
        button.Padding = new Thickness(10, 5, 10, 6);
        return button;
    }

    private StackPanel Welcome(TourStepsItem step)
    {
        var body = Wrapped(step.Body, "Body", "Secondary");
        var picture = new Image { Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")), Width = 48, Height = 48 };
        var buttons = Look.Line(8, Quiet("skip_48b3ff", "tour.skip", _tour.End), Next(step.NextLabel));
        var keys = Look.Line(6, _look.KeyCap("←"), _look.KeyCap("→"), _look.Text(_text("to_move_89fdde").Trim(), "Caption", "Secondary"), _look.KeyCap("Esc"), _look.Text(_text("to_leave_5ee1f6"), "Caption", "Secondary"));
        var title = Title(step, "DialogTitle");
        body.TextAlignment = title.TextAlignment = TextAlignment.Center;
        buttons.Margin = new Thickness(0, 8, 0, 4);
        foreach (var part in new FrameworkElement[] { picture, buttons, keys }) part.HorizontalAlignment = HorizontalAlignment.Center;
        return new StackPanel { Spacing = 10, Padding = new Thickness(28, 24, 28, 20), Children = { picture, title, body, buttons, keys } };
    }

    private StackPanel Numbered(TourStepsItem step)
    {
        var dots = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        for (int i = 1; i <= _steps; i++)
        {
            var dot = Look.Dot(6, _look.Brush(i == step.Index ? "Accent" : "Label"));
            if (i == step.Index) dot.Width = 18;
            dot.Opacity = i == step.Index ? 1 : i < step.Index ? .5 : .16;
            dots.Children.Add(dot);
        }
        var buttons = Look.Line(8, step.Index > 1 ? Quiet("back_bb3730", "tour.back", _tour.Back) : null, Next(step.NextLabel));
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        _foot = new Grid { Margin = new Thickness(0, 6, 0, 0), RowSpacing = 8, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } }, Children = { dots, buttons } };
        dots.HorizontalAlignment = HorizontalAlignment.Left;
        return new StackPanel
        {
            Spacing = 8, Padding = new Thickness(18, 12, 18, 16),
            Children = { Look.Row(8, null, _look.Text(step.Kicker!, "CaptionStrong", "Secondary"), Quiet("skip_48b3ff", "tour.skip", _tour.End)), Title(step, "Heading"), Wrapped(step.Body, "Body", "Secondary"), _foot },
        };
    }

    private StackPanel Finale(TourStepsItem step)
    {
        var rows = new StackPanel { Spacing = 8 };
        foreach (var (keys, does) in new[]
        {
            (new[] { "Ctrl", "R" }, "sync_now_dabead"), (["Ctrl", "/"], "all_shortcuts_c5e124"), ([_text("settings_456822"), _text("general_f38b54")], "watch_this_tour_again_96d3d1"),
        })
        {
            var caps = Look.Line(4, [.. keys.Select(_look.KeyCap)]);
            caps.MinWidth = 160;
            rows.Children.Add(Look.Row(12, caps, Wrapped(_text(does), "Body"), null));
        }
        var head = Look.Line(10, Look.Dot(32, _look.Brush("OkBackground"), Look.Check(16, _look.Brush("OkInk"))), Title(step, "DialogTitle"));
        var body = Wrapped(step.Body, "Body", "Secondary");
        body.TextAlignment = TextAlignment.Center;
        var next = Next(_text("let_s_go_b94cfc"));
        next.HorizontalAlignment = head.HorizontalAlignment = HorizontalAlignment.Center;
        next.Margin = new Thickness(0, 8, 0, 0);
        return new StackPanel
        {
            Spacing = 10, Padding = new Thickness(28, 24, 28, 20),
            Children = { head, body, Block(rows), Block(KeepInSight()), next },
        };
    }

    private Border Block(UIElement child) => new() { Child = child, Background = _look.Brush("Fill"), CornerRadius = Look.Radius, Padding = new Thickness(12, 10, 12, 10) };

    /// <summary>Windows puts a new icon behind the arrow by the clock, and only the user can take it out: no app may do it by itself.</summary>
    private StackPanel KeepInSight()
    {
        var open = new Button { Content = _text("SettingsOpenWindows"), Margin = new Thickness(0, 6, 0, 0) };
        AutomationProperties.SetAutomationId(open, "tour.taskbar");
        AutomationProperties.SetHelpText(open, _text("TourKeepInSightDetail"));
        open.Click += (_, _) => _openTaskbar();
        return new StackPanel { Spacing = 2, Children = { Wrapped(_text("TourKeepInSight"), "BodyStrong"), Wrapped(_text("TourKeepInSightDetail"), "Caption", "Secondary"), open } };
    }

    /// <summary>A label with a line to its element on each side; the placing shows the one it needs.</summary>
    private (FrameworkElement View, Path[] Threads) Label(TourStepsItemTagsItem tag)
    {
        var pill = new Border
        {
            Child = _look.Text(tag.Title, "CaptionStrong"), Background = _look.Brush("LayerSolid"), BorderBrush = _look.Brush("AcrylicBorder"), BorderThickness = new Thickness(1),
            CornerRadius = Look.Radius, Padding = new Thickness(11, 5, 11, 5),
        };
        var threads = new[] { Line(isLeft: true), Line(isLeft: false) };
        var view = new StackPanel { Orientation = Orientation.Horizontal, IsHitTestVisible = false, Children = { threads[0], pill, threads[1] } };
        AutomationProperties.SetAutomationId(view, $"tour.tag[{tag.Order}]");
        // The card says them all at once: these are for the eyes.
        AutomationProperties.SetAccessibilityView(pill.Child, AccessibilityView.Raw);
        return (view, threads);

        Path Line(bool isLeft)
        {
            const double dot = 2.5, middle = 4;
            var line = new RectangleGeometry { Rect = new(isLeft ? dot : 0, middle - .75, Thread - dot, 1.5) };
            var end = new EllipseGeometry { Center = new(isLeft ? dot : Thread - dot, middle), RadiusX = dot, RadiusY = dot };
            // The colour that is seen on the veil in both themes.
            return new Path { Data = new GeometryGroup { FillRule = FillRule.Nonzero, Children = { line, end } }, Fill = OnVeil, Width = Thread, Height = 2 * middle, VerticalAlignment = VerticalAlignment.Center };
        }
    }

    /// <summary>What a notification of Windows looks like, without naming a file or a course that is not there.</summary>
    private Border Notification()
    {
        var picture = new Image { Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")), Width = 36, Height = 36 };
        var words = new StackPanel { Children = { _look.Text("BeepBar", "BodyStrong"), Wrapped(_text("new_material_available_bd616d"), "Body") } };
        var toast = new Border
        {
            Child = Look.Row(12, picture, words, _look.Text(_text("now_bd2a3f"), "Caption", "Secondary")), Width = CardWidth, Padding = new Thickness(16, 12, 16, 12), IsHitTestVisible = false,
            Background = _look.Brush("LayerSolid"), BorderBrush = _look.Brush("AcrylicBorder"), BorderThickness = new Thickness(1), CornerRadius = Look.Radius, Shadow = new ThemeShadow(),
        };
        AutomationProperties.SetAutomationId(toast, "tour.notification");
        return toast;
    }

    /// <summary>From the right, as Windows does it.</summary>
    private static void Reveal(Border toast, bool isThere) => (toast.Opacity, toast.Translation) = (isThere ? 1 : 0, new Vector3(isThere || toast.TranslationTransition is null ? 0 : (float)CardWidth, 0, 32));

    // ----- Places -----

    /// <summary>A page that is still filling, or another size of the window: once, after the layout is over.</summary>
    private void OnLayout(object? sender, object e)
    {
        if (_isMeasuring || _isSliding) return;
        _isMeasuring = DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            _isMeasuring = false;
            Measure(always: false);
        });
    }

    private void Measure(bool always)
    {
        if (_shown is not { Step: var step } frame || XamlRoot is null || ActualWidth <= 0) return;
        var find = _scan();
        var bounds = new Dictionary<string, Box>();
        foreach (string id in step.Tags.Select(tag => tag.Target).Concat(step.Script.Select(cue => cue.Target).OfType<string>()))
            if (!bounds.ContainsKey(id) && Bounds(find(id), isWhole: true) is { } place) bounds.Add(id, place);
        var phase = step.Phases[Math.Min(frame.Phase, step.Phases.Length - 1)];
        var hole = phase.HasCutOut ? Bounds(find(phase.Target), isWhole: false) : null;
        var size = new Size(ActualWidth, ActualHeight);
        if (!always && size == _size && hole == _hole && bounds.Count == _bounds.Count && bounds.All(entry => _bounds.TryGetValue(entry.Key, out var had) && had == entry.Value)) return;
        bool isMoved = always && (_hole != hole);
        (_size, _hole, _bounds) = (size, hole, bounds);

        var labels = new List<TourLabel>();
        var there = new List<(FrameworkElement View, Path[] Threads)>();
        foreach (var (tag, view, threads) in _labels)
        {
            bool isThere = bounds.TryGetValue(tag.Target, out var target);
            view.Visibility = isThere ? Visibility.Visible : Visibility.Collapsed;
            if (!isThere) continue;
            foreach (var thread in threads) thread.Visibility = Visibility.Visible;
            threads[tag.Side == TourStepsItemTagsItemSide.Left ? 1 : 0].Visibility = Visibility.Collapsed;
            if (tag.Side == TourStepsItemTagsItemSide.Neutral) threads[1].Visibility = Visibility.Collapsed;
            view.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            labels.Add(new(target, new((float)view.DesiredSize.Width, (float)view.DesiredSize.Height), tag.Side, IsUnder: step.Scene is TourStepsItemScene.News or TourStepsItemScene.HelpMenu));
            there.Add((view, threads));
        }
        _card.MaxHeight = Math.Max(1, size.Height - TourLayout.Top - TourLayout.Margin);
        var places = TourLayout.Place(new((float)size.Width, (float)size.Height), hole, (float)(step.Kicker is null ? WideCard : CardWidth), Height, step.Anchor, labels);
        _card.Width = places.Card.Width;
        Put(_card, places.Card.X, places.Card.Y);
        for (int i = 0; i < there.Count; i++)
        {
            var (place, side) = places.Labels[i];
            Put(there[i].View, place.X, place.Y);
            if (side == TourStepsItemTagsItemSide.Neutral) foreach (var thread in there[i].Threads) thread.Visibility = Visibility.Collapsed;
        }
        if (_toast is { } toast)
        {
            toast.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            Put(toast, size.Width - toast.DesiredSize.Width - TourLayout.Margin, size.Height - toast.DesiredSize.Height - TourLayout.Margin);
        }
        if (isMoved && !frame.IsFinal && _drawn is not null && hole is not null) StartSliding();
        else if (!_isSliding) DrawVeil(hole);
        if (!always) MoveCursor(default);

        float Height(float width)
        {
            _card.Width = width;
            if (_foot is not null) SetRow((FrameworkElement)_foot.Children[1], width < 300 ? 1 : 0); // under the dots where they do not fit on one line
            _card.Measure(new Size(width, double.PositiveInfinity));
            return (float)_card.DesiredSize.Height;
        }

        static void Put(UIElement part, double x, double y)
        {
            Canvas.SetLeft(part, Math.Round(x));
            Canvas.SetTop(part, Math.Round(y));
        }
    }

    /// <summary>What can be seen of an element. Null when that is nothing, or too little to speak of.</summary>
    private Box? Bounds(FrameworkElement? element, bool isWhole)
    {
        if (element is not { IsLoaded: true, Visibility: Visibility.Visible, ActualWidth: > 0, ActualHeight: > 0 }) return null;
        var whole = Of(element);
        var seen = Intersect(whole, new Rect(0, 0, ActualWidth, ActualHeight));
        for (var parent = VisualTreeHelper.GetParent(element); parent is not null; parent = VisualTreeHelper.GetParent(parent))
            if (parent is ScrollViewer { ActualWidth: > 0 } view) seen = Intersect(seen, Of(view));
        if (seen.IsEmpty || seen.Width < 1 || seen.Height < (isWhole ? whole.Height * .6 : 1)) return null;
        // Whole numbers: what moves by less than a pixel has not moved.
        return new Box((float)Math.Round(seen.X), (float)Math.Round(seen.Y), (float)Math.Round(seen.Width), (float)Math.Round(seen.Height));

        Rect Of(FrameworkElement part) => part.TransformToVisual(this).TransformBounds(new Rect(0, 0, part.ActualWidth, part.ActualHeight));
        static Rect Intersect(Rect one, Rect other)
        {
            if (!one.IsEmpty) one.Intersect(other);
            return one;
        }
    }

    // ----- The cut-out -----

    private void StartSliding()
    {
        (_from, _slides) = (_drawn, Stopwatch.GetTimestamp());
        if (_isSliding) return;
        _isSliding = true;
        CompositionTarget.Rendering += OnFrame;
    }

    private void StopSliding()
    {
        if (!_isSliding) return;
        _isSliding = false;
        CompositionTarget.Rendering -= OnFrame;
    }

    private void OnFrame(object? sender, object e)
    {
        double part = Math.Min(1, Stopwatch.GetElapsedTime(_slides) / Slide);
        if (_from is not { } from || _hole is not { } to || part >= 1)
        {
            StopSliding();
            DrawVeil(_hole);
            Measure(always: false); // the page may have filled in the meantime
            return;
        }
        float eased = (float)(1 - Math.Pow(1 - part, 3));
        float Between(float a, float b) => a + (b - a) * eased;
        DrawVeil(new Box(Between(from.X, to.X), Between(from.Y, to.Y), Between(from.Width, to.Width), Between(from.Height, to.Height)));
    }

    private void DrawVeil(Box? hole)
    {
        _drawn = hole;
        double radius = Look.Radius.TopLeft;
        var veil = new PathGeometry { FillRule = FillRule.EvenOdd, Figures = { Round(new(0, 0, (float)ActualWidth, (float)ActualHeight), 0) } };
        _ring.Visibility = hole is null ? Visibility.Collapsed : Visibility.Visible;
        if (hole is { } open)
        {
            veil.Figures.Add(Round(open, radius));
            open.Inflate((float)-Ring / 2, (float)-Ring / 2); // inside: a cut-out often ends with the window
            _ring.Data = new PathGeometry { Figures = { Round(open, radius) } };
        }
        _veil.Data = veil;
    }

    private static PathFigure Round(Box box, double radius)
    {
        var figure = new PathFigure { StartPoint = new(box.X + radius, box.Y), IsClosed = true };
        Side(box.Right - radius, box.Y, box.Right, box.Y + radius);
        Side(box.Right, box.Bottom - radius, box.Right - radius, box.Bottom);
        Side(box.X + radius, box.Bottom, box.X, box.Bottom - radius);
        Side(box.X, box.Y + radius, box.X + radius, box.Y);
        return figure;

        void Side(double x, double y, double cornerX, double cornerY)
        {
            figure.Segments.Add(new LineSegment { Point = new(x, y) });
            if (radius > 0) figure.Segments.Add(new ArcSegment { Point = new(cornerX, cornerY), Size = new(radius, radius), SweepDirection = SweepDirection.Clockwise });
        }
    }

    // ----- The cursor -----

    private Vector3? _at;

    /// <summary>In a contrast theme the veil has the colour of the windows, not a dark one.</summary>
    private Brush OnVeil => _look.IsContrast ? _look.Brush("Label") : _look.OnFill;

    private void DrawCursor(Windows.UI.Color edge)
    {
        _ripple.Stroke = OnVeil;
        while (_pointer.Children.Count > 1) _pointer.Children.RemoveAt(1);
        // The arrow of the mockup, 16 by 22.
        var arrow = new PathFigure { StartPoint = new(0, 0), IsClosed = true };
        foreach (var (x, y) in new[] { (0, 17.2), (4.2, 13.3), (7.1, 19.9), (9.7, 18.8), (6.9, 12.4), (12.5, 12.2) }) arrow.Segments.Add(new LineSegment { Point = new(x * 1.3, y * 1.3) });
        _pointer.Children.Add(new Path { Data = new PathGeometry { Figures = { arrow } }, Fill = OnVeil, Stroke = new SolidColorBrush(edge), StrokeThickness = 1.5, StrokeLineJoin = PenLineJoin.Round });
    }

    /// <summary>To the element of the script, or away when it is not on screen. An animation with an end, on the compositor.</summary>
    private void MoveCursor(TimeSpan time)
    {
        if (_shown is not { Cursor: { } id, IsFinal: false } || !_bounds.TryGetValue(id, out var target)) { _pointer.Opacity = 0; return; }
        var to = new Vector3(target.X + target.Width / 2, target.Y + target.Height / 2, 0);
        // The first time it comes from the middle of the window.
        var from = _at ?? new Vector3((float)ActualWidth / 2, (float)ActualHeight / 2, 0);
        _at = to;
        _pointer.Opacity = 1;
        var visual = ElementCompositionPreview.GetElementVisual(_cursor);
        if (time <= TimeSpan.Zero) { visual.StopAnimation("Translation"); visual.Properties.InsertVector3("Translation", to); return; }
        var way = visual.Compositor.CreateVector3KeyFrameAnimation();
        way.InsertKeyFrame(0, from);
        way.InsertKeyFrame(1, to, visual.Compositor.CreateCubicBezierEasingFunction(new(.3f, 0), new(.2f, 1)));
        way.Duration = time;
        visual.StartAnimation("Translation", way);
    }

    private void Click()
    {
        if (_pointer.Opacity == 0) return;
        var visual = ElementCompositionPreview.GetElementVisual(_ripple);
        visual.CenterPoint = new((float)_ripple.Width / 2, (float)_ripple.Height / 2, 0);
        var grow = visual.Compositor.CreateVector3KeyFrameAnimation();
        grow.InsertKeyFrame(0, new(.3f, .3f, 1));
        grow.InsertKeyFrame(1, new(1.5f, 1.5f, 1));
        var fade = visual.Compositor.CreateScalarKeyFrameAnimation();
        fade.InsertKeyFrame(0, .9f);
        fade.InsertKeyFrame(1, 0);
        grow.Duration = fade.Duration = Slide;
        visual.StartAnimation("Scale", grow);
        visual.StartAnimation("Opacity", fade);
    }
}
