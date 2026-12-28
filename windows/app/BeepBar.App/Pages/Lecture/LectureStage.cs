using BeepBar.Core.Interop;
using System.Globalization;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace BeepBar.App;

/// <summary>Where the video is: in its page, over the whole screen, or in a small window over the others.</summary>
internal enum LectureSize { Page, Full, Mini }

/// <summary>The video and the controls over it, always dark. It is one thing that moves: a second picture would start the stream again.</summary>
internal sealed partial class LectureStage : UserControl
{
    internal static readonly Color Matte = Color.FromArgb(255, 6, 6, 10), Glass = Color.FromArgb(255, 24, 26, 32); // win.css .pfull and .vctl, the same in all palettes
    /// <summary>The controls go this long after the last movement, while the lecture plays.</summary>
    private static readonly TimeSpan Rest = TimeSpan.FromSeconds(3);
    private const double MostZoom = 4, ZoomStep = .5, Narrow = 600;

    private readonly LectureSession _session;
    private readonly Func<string, string> _text;
    private readonly Action<LectureSize> _resize;
    private readonly Action _shortcuts;
    private readonly Look _look;
    private readonly Grid _root = new() { Background = new SolidColorBrush(Matte) };
    private readonly ScrollViewer _zoom;
    private readonly Border _picture = new();
    private readonly ProgressRing _ring = new() { Width = 40, Height = 40, IsActive = false, IsHitTestVisible = false };
    private readonly Border _message;
    private readonly Grid _top = new() { Height = 56, VerticalAlignment = VerticalAlignment.Top, Padding = new Thickness(20, 0, 20, 0), ColumnSpacing = 12 };
    private readonly Border _next = new() { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 64, 20, 0), Width = 230 };
    private readonly Border _bar;
    private readonly Grid _controls = new() { ColumnSpacing = 4, RowSpacing = 4, ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } }, RowDefinitions = { new(), new() { Height = GridLength.Auto } } };
    private readonly Grid _timeline;
    private readonly StackPanel _options = new() { Orientation = Orientation.Horizontal, Spacing = 4 };
    private readonly Button _play, _back, _forward, _speed, _audio, _mute;
    private readonly TextBlock _elapsed, _total;
    private readonly Slider _slider = new() { Minimum = 0, StepFrequency = 1, SmallChange = PlayerPreferences.SkipSeconds, LargeChange = 60, MinWidth = 28, VerticalAlignment = VerticalAlignment.Center, IsThumbToolTipEnabled = true };
    private readonly DispatcherQueueTimer _rest;
    private LecturePage? _page;
    private LectureClock? _clock;
    private bool _sets, _drags, _isWatched;
    private Windows.Foundation.Point? _grabbed;
    private long _hue = -1;

    public LectureSize Size { get; private set; }

    /// <summary>What moves the small window: the video itself, above its controls.</summary>
    public FrameworkElement Handle { get; } = new Border { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), VerticalAlignment = VerticalAlignment.Top, Height = 0 };

    /// <param name="video">The picture of the player.</param>
    /// <param name="resize">Asks the window for another size: it may refuse.</param>
    public LectureStage(LectureSession session, Func<string, string> text, FrameworkElement video, Action<LectureSize> resize, Action shortcuts)
    {
        (_session, _text, _resize, _shortcuts) = (session, text, resize, shortcuts);
        (RequestedTheme, IsTabStop, UseSystemFocusVisuals, CornerRadius) = (ElementTheme.Dark, true, false, Look.Radius);
        _look = Look.Dark;
        // One look for as long as the lesson is open: making its controls again would touch the video. When a contrast theme comes or goes
        // meanwhile (#850), its inks and grounds are still a pair, and the next lesson has the new ones.
        if (_look.IsContrast) _root.Background = _look.Brush("LayerSolid");
        AutomationProperties.SetName(this, text("LectureVideo"));
        AutomationProperties.SetAutomationId(this, "lecture.video");

        _picture.Child = video;
        _zoom = new ScrollViewer
        {
            Content = _picture, ZoomMode = ZoomMode.Enabled, MinZoomFactor = 1, MaxZoomFactor = (float)MostZoom, IsTabStop = false,
            HorizontalScrollMode = ScrollMode.Enabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
        };
        _zoom.SizeChanged += (_, e) => (_picture.Width, _picture.Height) = (e.NewSize.Width, e.NewSize.Height);
        // At its own size there is nothing to scroll here: the wheel is for the page.
        _zoom.ViewChanged += (_, _) => _zoom.VerticalScrollMode = _zoom.ZoomFactor > 1 ? ScrollMode.Enabled : ScrollMode.Disabled;
        _zoom.VerticalScrollMode = ScrollMode.Disabled;
        Pan();

        _message = new Border { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 480, Margin = new Thickness(24, 24, 24, 72) };
        _top.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        _top.ColumnDefinitions.Add(new());
        _top.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        // It has to be read over a white slide too.
        _top.Background = _look.IsContrast ? _look.Brush("LayerSolid") : Look.Gradient(new(0, 0), new(0, 1), (0, Alpha(Matte, .85)), (1, Alpha(Matte, 0)));
        AutomationProperties.SetAutomationId(_top, "player.top");
        AutomationProperties.SetAutomationId(_next, "player.next");

        _play = Button("", text("play_or_pause_3fc5bd"), "lecture.play", session.PlayOrPause);
        _back = Skip(-PlayerPreferences.SkipSeconds, "back_10_seconds_2b021a", "lecture.back");
        _forward = Skip(PlayerPreferences.SkipSeconds, "forward_10_seconds_6ffb48", "lecture.forward");
        (_elapsed, _total) = (Digits(), Digits());
        AutomationProperties.SetName(_slider, text("position_312a16"));
        AutomationProperties.SetAutomationId(_slider, "lecture.position");
        _slider.ThumbToolTipValueConverter = new Seconds();
        _slider.ValueChanged += (_, e) =>
        {
            if (_sets) return;
            _elapsed.Text = LectureClock.Time(e.NewValue);
            if (!_drags) Seek(); // a key; the pointer asks for one place when it is let go
        };
        _slider.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => _drags = true), handledEventsToo: true);
        _slider.AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) =>
        {
            if (!_drags) return;
            _drags = false;
            Seek();
        }), handledEventsToo: true);
        _slider.GotFocus += (_, _) => SayPosition();
        _timeline = Look.Row(8, _elapsed, _slider, _total);
        _timeline.Margin = new Thickness(6, 0, 6, 0);

        _speed = Chip(null, text("playback_speed_b21437"), "lecture.speed");
        var speeds = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        speeds.Opening += (_, _) => FillSpeeds(speeds);
        _speed.Flyout = speeds;
        _audio = Chip(null, text("enhanced_audio_36889d"), "lecture.audio");
        var kinds = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        kinds.Opening += (_, _) => FillAudio(kinds);
        _audio.Flyout = kinds;
        _mute = Button("", "", "lecture.mute", session.ToggleMute);

        var transport = Look.Line(4, _play, _back, _forward);
        _controls.Children.Add(transport);
        _controls.Children.Add(_timeline);
        _controls.Children.Add(_options);
        Grid.SetColumn(_options, 2);
        _controls.SizeChanged += (_, e) => Arrange(e.NewSize.Width);
        _bar = new Border
        {
            Child = _controls, CornerRadius = Look.Radius, Padding = new Thickness(8), Margin = new Thickness(12), MinHeight = 48, MaxWidth = 896, VerticalAlignment = VerticalAlignment.Bottom,
            Background = Pane(.86), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(_bar, "lecture.controls");
        foreach (var part in new UIElement[] { _zoom, _ring, _message, Handle, _top, _next, _bar }) _root.Children.Add(part);
        Content = _root;

        _rest = DispatcherQueue.CreateTimer();
        (_rest.Interval, _rest.IsRepeating) = (Rest, false);
        AddHandler(PointerMovedEvent, new PointerEventHandler((_, _) => Wake()), handledEventsToo: true);
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => Wake()), handledEventsToo: true);
        PointerExited += (_, _) => { if (Size != LectureSize.Page) Hide(); };
        GettingFocus += (_, _) => Wake(); // never a keyboard on something that cannot be seen
        // As in Toast: with its handler on the timer the stage would never be freed. An Unloaded can come after the next Loaded.
        Unloaded += (_, _) =>
        {
            if (IsLoaded) return;
            _rest.Stop();
            _rest.Tick -= Rested;
        };
        Loaded += (_, _) =>
        {
            _rest.Tick -= Rested;
            _rest.Tick += Rested;
            Wake();
        };
        Show(LectureSize.Page);
    }

    // ----- What it shows -----

    public void Draw(LecturePage page)
    {
        var before = _page;
        _page = page;
        if (page.Hue != _hue)
        {
            _hue = page.Hue;
            // Look.Course is the light one of the dark theme, which is seen on the dark bar.
            foreach (string part in new[] { "SliderTrackValueFill", "SliderTrackValueFillPointerOver", "SliderTrackValueFillPressed" }) _slider.Resources[part] = _look.IsContrast ? _look.Brush("Accent") : _look.Course(page.Hue);
            foreach (string part in new[] { "SliderThumbBackground", "SliderThumbBackgroundPointerOver", "SliderThumbBackgroundPressed" }) _slider.Resources[part] = _look.Brush("Label");
        }
        if (before?.Notice != page.Notice) DrawNotice(page.Notice);
        if (before is null || before.Audio != page.Audio)
        {
            string name = _text("enhanced_audio_36889d"), kind = _text(LectureAudio.Key(page.Audio?.Choice ?? AudioKind.Off));
            bool isOn = page.Audio is { Choice: not AudioKind.Off };
            _audio.Content = Look.Line(6, Look.Icon("\uE9D9", 14, _look.Brush("Label")), _look.Text(isOn ? kind : name, "CaptionStrong"));
            AutomationProperties.SetName(_audio, $"{name}: {kind}");
            ToolTipService.SetToolTip(_audio, $"{name}: {kind}");
            ShowAudio();
        }
        if (Size == LectureSize.Full && (before is null || before.IsDone != page.IsDone || before.InWatchlist != page.InWatchlist || before.Name != page.Name || before.Next != page.Next
            || before.CanCheck != page.CanCheck || before.CanWatch != page.CanWatch)) DrawFull(page);
    }

    public void Draw(LectureClock clock)
    {
        var before = _clock;
        _clock = clock;
        if (before is null || before.IsPlaying != clock.IsPlaying)
        {
            _play.Content = Look.Icon(clock.IsPlaying ? "\uE769" : "\uE768", 16, _look.Brush("Label"));
            Named(_play, _text(clock.IsPlaying ? "pause_400251" : "play_15ccab"), _text("space_4492b2"));
            Wake();
        }
        if (before?.IsLoading != clock.IsLoading) _ring.IsActive = clock.IsLoading;
        if (before?.CanSeek != clock.CanSeek) foreach (var control in new Control[] { _back, _forward, _slider }) control.IsEnabled = clock.CanSeek;
        if (before?.Speed != clock.Speed) _speed.Content = _look.Text(PlayerPreferences.Label(clock.Speed, CultureInfo.CurrentCulture), "CaptionStrong");
        if (before?.IsMuted != clock.IsMuted)
        {
            _mute.Content = Look.Icon(clock.IsMuted ? "\uE74F" : "\uE767", 16, _look.Brush("Label"));
            Named(_mute, _text(clock.IsMuted ? "LectureUnmute" : "mute_a7f912"), "M");
        }
        if (_drags) return;
        _sets = true;
        (_slider.Maximum, _slider.Value) = (Math.Max(1, clock.Duration), clock.Position);
        _sets = false;
        (_elapsed.Text, _total.Text) = (LectureClock.Time(clock.Position), clock.Duration > 0 ? LectureClock.Time(clock.Duration) : "");
    }

    private void DrawNotice(LectureNotice? notice)
    {
        _message.Child = null;
        if (notice is null) return;
        var words = _look.Text(notice.Text, "Body");
        (words.TextWrapping, words.TextTrimming, words.TextAlignment, words.MaxLines) = (TextWrapping.Wrap, TextTrimming.CharacterEllipsis, TextAlignment.Center, 4);
        AutomationProperties.SetAutomationId(words, "lecture.notice");
        var column = new StackPanel { Spacing = 12, Padding = new Thickness(20, 16, 20, 16), Children = { words } };
        if (notice.IsBusy) column.Children.Add(new ProgressBar { IsIndeterminate = true });
        if (notice.Button is { } label)
        {
            var button = new Button { Content = label, HorizontalAlignment = HorizontalAlignment.Center, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
            AutomationProperties.SetAutomationId(button, "lecture.notice.action");
            button.Click += (_, _) => _session.Act();
            column.Children.Add(button);
        }
        _message.Child = new Border { Child = column, CornerRadius = Look.Radius, Background = Pane(.94), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1) };
        if (FrameworkElementAutomationPeer.CreatePeerForElement(this) is { } peer)
            peer.RaiseNotificationEvent(AutomationNotificationKind.ActionAborted, AutomationNotificationProcessing.ImportantMostRecent, notice.Text, "lecture.notice");
    }

    /// <summary>Another size has other controls.</summary>
    public void Show(LectureSize size)
    {
        Size = size;
        (_top.Visibility, _next.Visibility) = size == LectureSize.Full ? (Visibility.Visible, Visibility.Visible) : (Visibility.Collapsed, Visibility.Collapsed);
        CornerRadius = _root.CornerRadius = size == LectureSize.Page ? Look.Radius : default;
        _bar.Margin = new Thickness(size == LectureSize.Mini ? 8 : 12, 0, size == LectureSize.Mini ? 8 : 12, size == LectureSize.Full ? 24 : size == LectureSize.Mini ? 8 : 12);
        Handle.Height = size == LectureSize.Mini ? 40 : 0;
        _speed.Visibility = _mute.Visibility = size == LectureSize.Mini ? Visibility.Collapsed : Visibility.Visible;
        _options.Children.Clear();
        _options.Children.Add(_mute);
        _options.Children.Add(_speed);
        _options.Children.Add(_audio);
        ShowAudio();
        switch (size)
        {
            case LectureSize.Page:
                _options.Children.Add(SmallWindow());
                _options.Children.Add(Button("\uE740", _text("full_screen_aa85dd"), "lecture.full", () => _resize(LectureSize.Full), "F"));
                break;
            case LectureSize.Mini:
                _options.Children.Add(Button("\uE73F", _text("LectureBackToPage"), "lecture.restore", () => _resize(LectureSize.Page), "Esc"));
                break;
            case LectureSize.Full:
                if (_page is not null) DrawFull(_page);
                break;
        }
        SetZoom(1);
        Arrange(_controls.ActualWidth);
        Wake();
    }

    private void DrawFull(LecturePage page)
    {
        _top.Children.Clear();
        var leave = Chip(Look.Line(6, Look.Icon("\uE76B", 12, _look.Brush("Label")), _look.Text(_text("exit_full_screen_62c7eb"), "CaptionStrong")), _text("exit_full_screen_62c7eb"), "player.exit");
        leave.Click += (_, _) => _resize(LectureSize.Page);
        var title = _look.Text(page.Name, "BodyStrong");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        var words = Look.Row(12, null, title, null);
        words.HorizontalAlignment = HorizontalAlignment.Left;
        var day = _look.Text(EngineText.Join(page.Course, page.Day), "Caption", "Secondary");
        words.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        Grid.SetColumn(day, 1);
        words.Children.Add(day);
        var ink = page.InWatchlist || !_look.IsContrast ? _look.OnFill : _look.Brush("Label"); // without the colour of the course the chip is a plain one
        var watch = Chip(Look.Line(6, ShellIcons.Bookmark(16, ink, page.InWatchlist), Ink(_text(page.InWatchlist ? "in_watchlist_7f5322" : "watchlist_c24fbf"))),
            _text(page.InWatchlist ? "remove_from_watchlist_5cc2b2" : "add_to_watchlist_d43743"), "player.watchlist", page.InWatchlist ? _look.CourseFill(page.Hue) : null);
        watch.IsEnabled = page.CanWatch;
        watch.Click += (_, _) => _session.Watch();
        Grid.SetColumn(words, 1);
        Grid.SetColumn(watch, 2);
        foreach (var part in new FrameworkElement[] { leave, words, watch })
        {
            part.VerticalAlignment = VerticalAlignment.Center;
            _top.Children.Add(part);
        }

        var lines = new StackPanel { Spacing = 2, Children = { _look.Text(_text("next_d1f7d1"), "Caption", "Secondary") } };
        var name = _look.Text(page.Next?.Name ?? _text("end_of_course_d0869a"), "CaptionStrong");
        (name.TextWrapping, name.MaxLines) = (TextWrapping.Wrap, 2);
        lines.Children.Add(name);
        if (page.Next is { Amount.Length: > 0 } next) lines.Children.Add(_look.Text(next.Amount, "Caption", "Secondary"));
        if (page.Next is null) lines.Children.RemoveAt(0);
        var card = Look.Row(10, page.Next is null ? null : new Border { Width = 44, Height = 44, CornerRadius = Look.Radius, Background = _look.CourseFill(page.Hue) }, lines, null);
        card.Padding = new Thickness(10);
        var glass = Pane(.86);
        FrameworkElement shown = card;
        if (page.Next is not null)
        {
            var button = Look.Filled(card, $"{_text("next_lesson_d64477")}: {page.Next.Name}", "player.next.play", glass, _session.Next, new SolidColorBrush(Look.Mix(Glass, _look.OnFill.Color, .12)), new SolidColorBrush(Look.Mix(Glass, _look.OnFill.Color, .06)));
            (button.HorizontalContentAlignment, button.HorizontalAlignment, button.CornerRadius) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, Look.Radius);
            shown = button;
        }
        _next.Child = shown;
        (_next.CornerRadius, _next.Background) = (Look.Radius, page.Next is null ? glass : null);

        // What <see cref="Show"/> put in for every size stays; only the buttons of the full screen are made again.
        foreach (var old in _options.Children.Where(child => child != _mute && child != _audio && child != _speed).ToArray()) _options.Children.Remove(old);
        var zoom = Button("\uE8A3", _text("zoom_d8db85"), "player.zoom", () => { });
        var zooms = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        Add("zoom_in_fe9746", "Ctrl++", () => Zoom(1));
        Add("zoom_out_c1a3ed", "Ctrl+−", () => Zoom(-1));
        Add("fit_to_window_4ca0b3", "", () => SetZoom(1));
        zoom.Flyout = zooms;
        _options.Children.Add(zoom);
        var done = Chip(Look.Line(6, Look.Check(12, _look.Brush("Label")), _look.Text(_text(page.IsDone ? "done_e41fd4" : "mark_as_done_fa58b8"), "CaptionStrong")),
            _text(page.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"), "player.done", page.IsDone && !_look.IsContrast ? new SolidColorBrush(_look.Brush("Ok").Color) { Opacity = .34 } : null);
        done.IsEnabled = page.CanCheck;
        done.Click += (_, _) => _session.MarkDone();
        _options.Children.Add(done);
        _options.Children.Add(Button("\uE765", _text("keyboard_shortcuts_e627a0"), "player.shortcuts", _shortcuts, "Ctrl+/"));

        void Add(string key, string keys, Action act)
        {
            var item = new MenuFlyoutItem { Text = _text(key), KeyboardAcceleratorTextOverride = keys };
            item.Click += (_, _) => act();
            zooms.Items.Add(item);
        }
        TextBlock Ink(string text)
        {
            var block = _look.Text(text, "CaptionStrong");
            block.Foreground = ink;
            return block;
        }
    }

    /// <summary>A narrow bar has the line of the time above its buttons.</summary>
    private void Arrange(double width)
    {
        bool narrow = width > 0 && width < (Size == LectureSize.Full ? 720 : Size == LectureSize.Mini ? 340 : Narrow - 80);
        Grid.SetColumn(_timeline, narrow ? 0 : 1);
        Grid.SetColumnSpan(_timeline, narrow ? 3 : 1);
        Grid.SetRow((FrameworkElement)_controls.Children[0], narrow ? 1 : 0);
        Grid.SetRow(_options, narrow ? 1 : 0);
    }

    private void ShowAudio() => _audio.Visibility = Size == LectureSize.Mini || _page?.Audio is null ? Visibility.Collapsed : Visibility.Visible;

    private void FillAudio(MenuFlyout menu)
    {
        menu.Items.Clear();
        foreach (var item in AudioItems()) menu.Items.Add(item);
    }

    /// <summary>Off and the kinds this PC has, for the button here and for the menu of the page.</summary>
    internal IEnumerable<RadioMenuFlyoutItem> AudioItems()
    {
        if (_page?.Audio is not { } audio) yield break;
        foreach (var kind in audio.Kinds.Prepend(AudioKind.Off))
        {
            var item = new ChoiceItem { Text = _text(LectureAudio.Key(kind)), GroupName = "Audio", IsChecked = kind == audio.Choice };
            AutomationProperties.SetName(item, $"{_text("enhanced_audio_36889d")}: {item.Text}");
            item.Click += (_, _) => _session.SetAudio(kind);
            yield return item;
        }
    }

    private void FillSpeeds(MenuFlyout menu)
    {
        menu.Items.Clear();
        foreach (double speed in _session.Speeds)
        {
            var item = new ChoiceItem { Text = PlayerPreferences.Label(speed, CultureInfo.CurrentCulture), GroupName = "Speed", IsChecked = speed == _clock?.Speed };
            item.Click += (_, _) => _session.SetSpeed(speed);
            menu.Items.Add(item);
        }
    }

    // ----- Coming and going -----

    private void Wake()
    {
        _rest.Stop();
        if (_isWatched)
        {
            _isWatched = false;
            Fade(1);
        }
        if (_clock?.IsPlaying == true) _rest.Start();
    }

    private void Rested(DispatcherQueueTimer timer, object args) => Hide();

    private void Hide()
    {
        // Under an open menu, or with the keyboard on one of them, they stay.
        if (_clock?.IsPlaying != true || _drags || XamlRoot is null || VisualTreeHelper.GetOpenPopupsForXamlRoot(XamlRoot).Count > 0) return;
        if (FocusManager.GetFocusedElement(XamlRoot) is Control { FocusState: FocusState.Keyboard } focused && focused != this && Look.Below(this).Contains(focused)) return;
        _isWatched = true;
        Fade(0);
    }

    private void Fade(double to)
    {
        foreach (var part in new UIElement[] { _bar, _top, _next })
        {
            part.OpacityTransition ??= new ScalarTransition { Duration = TimeSpan.FromMilliseconds(200) };
            (part.Opacity, part.IsHitTestVisible) = (to, to > 0);
        }
    }

    // ----- Zoom -----

    public void Zoom(int by) => SetZoom(_zoom.ZoomFactor + by * ZoomStep);

    private void SetZoom(double factor)
    {
        factor = Math.Clamp(factor, 1, MostZoom);
        double grown = factor / _zoom.ZoomFactor;
        // The middle stays in the middle.
        double Keep(double offset, double seen) => (offset + seen / 2) * grown - seen / 2;
        _zoom.ChangeView(Keep(_zoom.HorizontalOffset, _zoom.ViewportWidth), Keep(_zoom.VerticalOffset, _zoom.ViewportHeight), (float)factor);
    }

    /// <summary>The mouse holds a large picture and moves it; a click on it plays or pauses, two change the size.</summary>
    private void Pan()
    {
        bool moved = false;
        _picture.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _picture.PointerPressed += (_, e) =>
        {
            Focus(FocusState.Programmatic);
            moved = false;
            if (_zoom.ZoomFactor > 1 && e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Mouse && _picture.CapturePointer(e.Pointer)) _grabbed = e.GetCurrentPoint(this).Position;
        };
        _picture.PointerMoved += (_, e) =>
        {
            if (_grabbed is not { } from) return;
            var to = e.GetCurrentPoint(this).Position;
            if (!moved && Math.Abs(to.X - from.X) + Math.Abs(to.Y - from.Y) < 4) return;
            (moved, _grabbed) = (true, to);
            _zoom.ChangeView(_zoom.HorizontalOffset + from.X - to.X, _zoom.VerticalOffset + from.Y - to.Y, null, disableAnimation: true);
        };
        _picture.PointerReleased += (_, e) => _picture.ReleasePointerCapture(e.Pointer);
        _picture.PointerCaptureLost += (_, _) => _grabbed = null;
        _picture.Tapped += (_, _) => { if (!moved) _session.PlayOrPause(); };
        _picture.DoubleTapped += (_, _) =>
        {
            if (!moved) _session.PlayOrPause(); // takes back what the first click did
            _resize(Size == LectureSize.Page ? LectureSize.Full : LectureSize.Page);
        };
    }

    // ----- Parts -----

    private void Seek()
    {
        _session.Seek(_slider.Value);
        SayPosition();
    }

    /// <summary>A slider says its number: here that is a count of seconds.</summary>
    private void SayPosition() => AutomationProperties.SetItemStatus(_slider, $"{LectureClock.Time(_slider.Value)} / {_total.Text}");

    private Button Button(string glyph, string name, string id, Action click, string keys = "")
    {
        var button = _look.IconButton(glyph, name, id, 32, click);
        Named(button, name, keys);
        return button;
    }

    private static void Named(Button button, string name, string keys)
    {
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, keys.Length > 0 ? $"{name} ({keys})" : name);
    }

    private Button Skip(double seconds, string key, string id)
    {
        var button = Button("", _text(key), id, () => _session.Skip(seconds));
        var arrow = Look.Icon("\uE72C", 20, _look.Brush("Label"));
        if (seconds < 0) (arrow.RenderTransformOrigin, arrow.RenderTransform) = (new(.5, .5), new ScaleTransform { ScaleX = -1 });
        var ten = _look.Text($"{PlayerPreferences.SkipSeconds:0}", "CaptionStrong");
        button.Content = new Grid { Width = 20, Height = 20, Children = { arrow, new Viewbox { Child = ten, Height = 9, Margin = new Thickness(0, 1, 0, 0) } } };
        return button;
    }

    private Button SmallWindow()
    {
        var button = Button("", _text("picture_in_picture_09c17f"), "lecture.pip", () => _resize(LectureSize.Mini));
        // The font has none.
        button.Content = new PathIcon { Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), "F0 M0,0 H18 V14 H0 Z M1.4,1.4 V12.6 H16.6 V1.4 Z M8.5,7 H15 V11.2 H8.5 Z"), Foreground = _look.Brush("Label") };
        return button;
    }

    private Button Chip(object? content, string name, string id, Brush? fill = null)
    {
        var white = _look.OnFill.Color;
        var chip = Look.Filled(content ?? "", name, id, fill ?? (_look.IsContrast ? _look.Brush("Control") : new SolidColorBrush(Alpha(white, .12))), () => { }, fill is null ? new SolidColorBrush(Alpha(white, .22)) : null, fill is null ? new SolidColorBrush(Alpha(white, .08)) : null);
        (chip.Height, chip.Padding) = (32, new Thickness(10, 0, 10, 0));
        ToolTipService.SetToolTip(chip, name);
        return chip;
    }

    private TextBlock Digits()
    {
        var block = _look.Text("", "Caption");
        Microsoft.UI.Xaml.Documents.Typography.SetNumeralAlignment(block, FontNumeralAlignment.Tabular); // it would move every second
        AutomationProperties.SetAccessibilityView(block, AccessibilityView.Raw);
        return block;
    }

    /// <summary>What the controls lie on, over the video.</summary>
    private SolidColorBrush Pane(double opacity) => _look.IsContrast ? _look.Brush("LayerSolid") : new(Glass) { Opacity = opacity };

    private static Color Alpha(Color color, double share)
    {
        color.A = (byte)Math.Round(255 * share);
        return color;
    }

    private sealed partial class Seconds : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, string language) => LectureClock.Time(System.Convert.ToDouble(value, CultureInfo.InvariantCulture));
        public object ConvertBack(object value, Type targetType, object parameter, string language) => throw new NotSupportedException();
    }
}
