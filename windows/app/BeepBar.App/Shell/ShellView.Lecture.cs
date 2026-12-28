using System.Globalization;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>What a lecture needs from the window: its name, its keys, and the whole screen (#490).</summary>
internal sealed partial class ShellView
{
    private readonly LectureSession _lecture;
    private readonly Func<FrameworkElement> _video;
    private Window? _window;
    private LectureView? _lectureView;
    private LectureSize _lectureSize;
    /// <summary>How the window was before the lecture took it.</summary>
    private AppWindowPresenter? _presenter;

    private LectureView LecturePageOf(ShellPage page)
    {
        var stage = new LectureStage(_lecture, _text, _video(), ResizeLecture, ShowShortcuts);
        return _lectureView = new LectureView(_lecture, page.LessonId!, page.CourseId, _text, stage, named =>
        {
            if (_page?.Kind == ShellPageKind.Lesson) ShowTitle(named.Title, named.Day);
        }, on => BrowserButton.IsEnabled = LinkButton.IsEnabled = on);
    }

    /// <summary>The next lesson keeps the whole screen.</summary>
    private void LeaveLecture(ShellPage next)
    {
        _lecture.Close();
        PlaybackMenu.Hide(); // its items act on the lecture on screen, which an agent may have just changed
        if (_lectureView is { } view && _lectureSize != LectureSize.Page)
        {
            Layers.Children.Remove(view.Stage);
            if (next.Kind != ShellPageKind.Lesson) RestoreWindow();
        }
        _lectureView = null;
    }

    /// <summary>After the page of the next lesson is there.</summary>
    private void EnterLecture()
    {
        if (_lectureView is null || _lectureSize == LectureSize.Page) return;
        Mount(_lectureView, _lectureSize);
        _window?.SetTitleBar(_lectureView.Stage.Handle);
        _lectureView.Open();
        _lectureView.Stage.UpdateLayout();
        _lectureView.Stage.Focus(FocusState.Programmatic);
    }

    internal void ResizeLecture(LectureSize size)
    {
        if (_lectureView is not { } view || size == _lectureSize) return;
        if (size == LectureSize.Page)
        {
            Layers.Children.Remove(view.Stage);
            RestoreWindow();
            view.Stage.Show(size);
            view.Lend(false);
        }
        else
        {
            if (_lectureSize == LectureSize.Page)
            {
                view.Lend(true);
                Mount(view, size);
                _presenter = _window?.AppWindow.Presenter;
            }
            else view.Stage.Show(size);
            _lectureSize = size;
            if (_window is not null)
            {
                var small = CompactOverlayPresenter.Create();
                small.InitialSize = CompactOverlaySize.Large;
                if (size == LectureSize.Mini) _window.AppWindow.SetPresenter(small);
                else _window.AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
                // The title bar is under the video, and its place would still move the window instead of taking the clicks.
                _window.SetTitleBar(view.Stage.Handle);
            }
        }
        view.Stage.UpdateLayout();
        view.Stage.Focus(FocusState.Programmatic);
    }

    private void Mount(LectureView view, LectureSize size)
    {
        view.Lend(true);
        view.Stage.Show(size);
        Grid.SetRowSpan(view.Stage, 2);
        Layers.Children.Add(view.Stage);
        Bar.Visibility = PageHeader.Visibility = Navigation.Visibility = Visibility.Collapsed; // nothing under it takes the keyboard or is drawn
    }

    private void RestoreWindow()
    {
        _lectureSize = LectureSize.Page;
        Bar.Visibility = PageHeader.Visibility = Navigation.Visibility = Visibility.Visible;
        FitBar();
        if (_presenter is { } before) _window!.AppWindow.SetPresenter(before);
        _presenter = null;
        _window?.SetTitleBar(Bar);
    }

    // ----- Commands -----

    private void OnLectureInBrowser(object sender, RoutedEventArgs e) => LinkLecture(copies: false);
    private void OnCopyLectureLink(object sender, RoutedEventArgs e) => LinkLecture(copies: true);

    private void LinkLecture(bool copies)
    {
        if (!IsDialogOpen) _lecture.Link(copies);
    }

    private DispatcherTimer? _copied;

    /// <summary>The button says for a while that the link is copied.</summary>
    private void DrawLinkButton(bool copied)
    {
        string label = _text(copied ? "link_copied_8c6167" : "copy_link_eab3c5");
        (LinkIcon.Glyph, LinkButton.Label) = (copied ? "\uE73E" : "\uE71B", label);
        ToolTipService.SetToolTip(LinkButton, $"{label} (Ctrl+{_text("KeyShift")}+C)");
        if (!copied) return;
        FrameworkElementAutomationPeer.CreatePeerForElement(LinkButton).RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, label, "lecture.link");
        if (_copied is null)
        {
            _copied = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
            _copied.Tick += (_, _) =>
            {
                _copied.Stop();
                DrawLinkButton(copied: false);
            };
        }
        _copied.Stop();
        _copied.Start();
    }

    /// <summary>For the board.</summary>
    internal MenuFlyout LectureMenu => PlaybackMenu;

    /// <summary>What can be done with the lecture now (board WinMenuLesson).</summary>
    internal void FillPlaybackMenu()
    {
        PlaybackMenu.Items.Clear();
        if (_lecture.Shown is not { } page || _lectureView is not { } view) return;
        var clock = _lecture.Clock;
        string shift = _text("KeyShift");
        var look = Look.Of(this);
        var title = look.MenuTitle(EngineText.Join(page.Name, page.Course));
        title.MaxWidth = 440;
        PlaybackMenu.Items.Add(title);
        Add(_text(clock.IsPlaying ? "pause_400251" : "play_15ccab"), _text("space_4492b2"), _lecture.PlayOrPause);
        Add(_text("back_10_seconds_c8b727"), "←", () => _lecture.Skip(-PlayerPreferences.SkipSeconds), clock.CanSeek);
        Add(_text("forward_10_seconds_af4783"), "→", () => _lecture.Skip(PlayerPreferences.SkipSeconds), clock.CanSeek);
        Add(Named("LectureFaster", PlayerPreferences.Label(clock.Speed, CultureInfo.CurrentCulture)), ">", () => _lecture.Step(1), clock.Speed < _lecture.Speeds.Last());
        Add(_text("slower_4d32b3"), "<", () => _lecture.Step(-1), clock.Speed > _lecture.Speeds.First());
        Line();
        if (page.Audio is not null)
        {
            PlaybackMenu.Items.Add(look.MenuTitle(_text("enhanced_audio_36889d")));
            foreach (var item in view.Stage.AudioItems()) PlaybackMenu.Items.Add(item);
            Line();
        }
        Add(_text(page.IsDone ? "mark_as_to_do_220f3d" : "mark_as_done_fa58b8"), $"{shift}+F", _lecture.MarkDone, page.CanCheck);
        Add(_text(page.InWatchlist ? "remove_from_watchlist_5cc2b2" : "add_to_watchlist_d43743"), "Ctrl+D", _lecture.Watch, page.CanWatch);
        Add(EngineText.Join(_text("next_lesson_d64477"), page.Next?.Number is { } number ? $"L{number}" : null), "Ctrl+Alt+→", _lecture.Next, page.Next is not null);
        Line();
        Add(_text("full_screen_aa85dd"), "F", () => ResizeLecture(LectureSize.Full));
        Add(_text("zoom_in_on_slide_da1561"), "Ctrl++", () => view.Stage.Zoom(1));
        Add(_text("zoom_out_of_slide_ba5c9a"), "Ctrl+−", () => view.Stage.Zoom(-1));
        Line();
        Add(_text("open_on_webex_98c164"), "", () => _lecture.Link(copies: false), page.CanLink);
        Add(_text("copy_lesson_link_999d02"), $"Ctrl+{shift}+C", () => _lecture.Link(copies: true), page.CanLink);

        void Line() => PlaybackMenu.Items.Add(new MenuFlyoutSeparator());
        void Add(string label, string keys, Action act, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = label, KeyboardAcceleratorTextOverride = keys, IsEnabled = enabled };
            item.Click += (_, _) => { if (!IsDialogOpen) act(); };
            PlaybackMenu.Items.Add(item);
        }
    }

    // ----- Keys -----

    private void AddLectureKeys(Action<VirtualKey, VirtualKeyModifiers, Action> on)
    {
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control;
        Add(VirtualKey.D, ctrl, _lecture.Watch);
        Add(VirtualKey.C, ctrl | VirtualKeyModifiers.Shift, () => _lecture.Link(copies: true));
        Add(VirtualKey.Right, ctrl | VirtualKeyModifiers.Menu, _lecture.Next);
        foreach (var plus in new[] { VirtualKey.Add, (VirtualKey)0xBB }) Add(plus, ctrl, () => _lectureView?.Stage.Zoom(1));
        foreach (var minus in new[] { VirtualKey.Subtract, (VirtualKey)0xBD }) Add(minus, ctrl, () => _lectureView?.Stage.Zoom(-1));
        KeyDown += (_, e) =>
        {
            if (_lectureView is null || IsDialogOpen || e.OriginalSource is TextBox || e.KeyStatus.IsMenuKeyDown || IsDown(VirtualKey.Control)) return;
            bool shift = IsDown(VirtualKey.Shift);
            Action? act = (e.Key, shift) switch
            {
                (VirtualKey.Space, false) => _lecture.PlayOrPause,
                (VirtualKey.Left, false) => () => _lecture.Skip(-PlayerPreferences.SkipSeconds),
                (VirtualKey.Right, false) => () => _lecture.Skip(PlayerPreferences.SkipSeconds),
                (VirtualKey.F, false) => () => ResizeLecture(_lectureSize == LectureSize.Full ? LectureSize.Page : LectureSize.Full),
                (VirtualKey.F, true) => _lecture.MarkDone,
                (VirtualKey.M, false) => _lecture.ToggleMute,
                (VirtualKey.Escape, false) when _lectureSize != LectureSize.Page => () => ResizeLecture(LectureSize.Page),
                _ => null,
            };
            if (act is null) return;
            e.Handled = true;
            // Held down, only the arrows go on.
            if (!e.KeyStatus.WasKeyDown || e.Key is VirtualKey.Left or VirtualKey.Right) act();
        };
        // The characters, wherever the keyboard has them.
        CharacterReceived += (_, e) =>
        {
            if (_lectureView is null || IsDialogOpen || e.OriginalSource is TextBox || e.Character is not ('<' or '>')) return;
            e.Handled = true;
            _lecture.Step(e.Character == '>' ? 1 : -1);
        };

        void Add(VirtualKey key, VirtualKeyModifiers modifiers, Action act) => on(key, modifiers, () => { if (_lectureView is not null) act(); });
        static bool IsDown(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
    }
}
