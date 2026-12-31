using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;

namespace BeepBar.App;

/// <summary>
/// The control of the study timer (#951), the same in the tray panel and in the flyout of Home: the choice of a session
/// while there is none, else the time and what can be done with it. Made again only when what it says changed; a tick
/// writes the time and the bar.
/// </summary>
internal sealed class TimerView : UserControl
{
    private readonly TimerSession _session;
    private readonly Func<string, string> _text;
    /// <summary>In the panel the choice starts as one row, which opens it.</summary>
    private readonly bool _folds;
    private bool _open, _editsLengths, _isDrawing;
    /// <summary>The choice is open under a session, to start another one.</summary>
    private bool _another;
    private StudyTimerMode _chosen;
    private bool _hasChosen;
    private TextBlock? _time, _rhythm;
    private ProgressBar? _bar;
    private Look _look;
    private object? _drawn;

    public TimerView(TimerSession session, Func<string, string> text, bool folds)
    {
        (_session, _text, _folds, _look) = (session, text, folds, Look.Of(this));
        IsTabStop = false;
        AutomationProperties.SetAutomationId(this, "timer");
        AutomationProperties.SetName(this, text("study_timer_35deec"));
        Loaded += (_, _) =>
        {
            session.Changed -= Draw; // Loaded can come twice
            session.Ticked -= Tick;
            session.Changed += Draw;
            session.Ticked += Tick;
            _drawn = null;
            Draw();
        };
        Unloaded += (_, _) =>
        {
            session.Changed -= Draw;
            session.Ticked -= Tick;
        };
        Look.Follow(this, () => { _drawn = null; Draw(); });
    }

    /// <summary>The panel opens: the choice is folded again.</summary>
    public void Fold()
    {
        if (!(_folds && _open) && !_another) return;
        (_open, _another, _editsLengths) = (false, false, false);
        Draw();
    }

    /// <summary>Opens the choice, for a capture.</summary>
    internal void Unfold(StudyTimerMode mode, bool lengths = false)
    {
        (_open, _chosen, _hasChosen, _editsLengths) = (true, mode, true, lengths);
        Draw();
    }

    private void Draw()
    {
        var model = _session.Model;
        var content = _session.Content;
        // Nothing to show before the engine has answered.
        Visibility = model is null ? Visibility.Collapsed : Visibility.Visible;
        if (model is null) return;
        if (content is null || content.Session == StudyTimerState.Finished) _another = false;
        object key = content is not null ? (content, _another, model.CountdownMinutes, _chosen, _editsLengths) : (model.CountdownMinutes, _open, _chosen, _editsLengths, _text("start_421474"));
        // The boxes of the lengths stay while they are changed, or the focus would go: only the line above them is written.
        if (_rhythm is not null) _rhythm.Text = Rhythm(model.Pomodoro);
        if (key.Equals(_drawn)) { Tick(); return; }
        _drawn = key;
        _look = Look.Of(this);
        _isDrawing = true;
        (_time, _bar, _rhythm) = (null, null, null);
        Content = content is not null ? Active(content, model) : _folds && !_open ? Folded() : Choice(model);
        _isDrawing = false;
        Tick();
    }

    private void Tick()
    {
        if (_session.Model is not { } model || _time is null) return;
        var now = _session.Now;
        string time = TimerModel.Clock(TimerModel.Seconds(model, now));
        if (_time.Text != time) _time.Text = time;
        AutomationProperties.SetName(_time, TimerModel.Spoken(model, now, _text));
        if (_bar is not null && TimerModel.Progress(model, now) is { } progress) _bar.Value = progress;
    }

    private Button Folded()
    {
        var row = Look.Row(10, Look.Icon("\uE916", 14, _look.Brush("Label")), _look.Text(_text("study_timer_35deec"), "BodyStrong"), Look.Icon("\uE76C", 10, _look.Brush("Secondary")));
        var button = _look.Raised(row, _text("study_timer_35deec"), "timer.open", () => { _open = true; Draw(); });
        (button.MinHeight, button.Padding) = (40, new Thickness(12, 0, 12, 0));
        (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        return button;
    }

    // ----- No session: what to start -----

    private StackPanel Choice(StudyTimerModel model)
    {
        if (!_hasChosen) _chosen = model.Mode ?? StudyTimerMode.Countdown;
        var panel = new StackPanel { Spacing = 10 };
        var segments = Look.Segments();
        foreach (var mode in new[] { StudyTimerMode.Countdown, StudyTimerMode.Stopwatch, StudyTimerMode.Pomodoro })
            segments.Items.Add(Look.Segment(TimerModel.ModeName(mode, _text), mode));
        segments.SelectedItem = segments.Items.First(item => (StudyTimerMode)item.Tag == _chosen);
        _look.Color(segments);
        AutomationProperties.SetName(segments, _text("mode_41c8b2"));
        AutomationProperties.SetAutomationId(segments, "timer.mode");
        segments.SelectionChanged += (_, _) =>
        {
            if (_isDrawing || segments.SelectedItem?.Tag is not StudyTimerMode mode || mode == _chosen) return;
            (_chosen, _hasChosen, _editsLengths) = (mode, true, false);
            DispatcherQueue.TryEnqueue(Draw); // not inside the event of a control that goes away
        };
        panel.Children.Add(segments);
        switch (_chosen)
        {
            case StudyTimerMode.Countdown:
                var presets = new Grid { ColumnSpacing = 6 };
                for (int i = 0; i < model.PresetMinutes.Length; i++)
                {
                    int minutes = (int)model.PresetMinutes[i];
                    string name = string.Format(_text("min_b05282"), minutes);
                    var preset = _look.Raised(_look.Text(name, "Body"), $"{_text("start_421474")}: {name}", $"timer.preset[{i}]", () => Start(TimerMode.Countdown, minutes));
                    (preset.MinHeight, preset.HorizontalAlignment) = (32, HorizontalAlignment.Stretch);
                    presets.ColumnDefinitions.Add(new ColumnDefinition());
                    Grid.SetColumn(preset, i);
                    presets.Children.Add(preset);
                }
                panel.Children.Add(presets);
                // Not clamped, unlike the lengths below: a number out of range is shown and does not start, as on the Mac.
                var range = model.Limits.CountdownMinutes;
                var custom = Number(_text("custom_669437"), model.CountdownMinutes, null, "timer.custom");
                custom.SmallChange = 5;
                void StartCustom() { if (TimerModel.CustomMinutes(custom.Value, range) is { } minutes) Start(TimerMode.Countdown, minutes); }
                var go = Primary(_text("start_421474"), "timer.start", StartCustom);
                go.VerticalAlignment = VerticalAlignment.Bottom;
                custom.ValueChanged += (_, _) => go.IsEnabled = TimerModel.CustomMinutes(custom.Value, range) is not null;
                // The box commits its value on Enter and on leaving it: while typing, the button follows the text,
                // or a disabled one could never be reached to commit it. The box marks Enter as handled.
                custom.AddHandler(UIElement.KeyUpEvent, new KeyEventHandler((_, e) =>
                {
                    if (e.Key == Windows.System.VirtualKey.Enter) StartCustom();
                    else if (e.OriginalSource is TextBox box) go.IsEnabled = TimerModel.CustomMinutes(box.Text, range) is not null;
                }), true);
                panel.Children.Add(Look.Row(8, null, custom, go));
                break;
            case StudyTimerMode.Stopwatch:
                panel.Children.Add(Primary(_text("start_421474"), "timer.start", () => Start(TimerMode.Stopwatch, 0)));
                break;
            default:
                panel.Children.Add(_rhythm = Wrapped(Rhythm(model.Pomodoro)));
                var edit = new HyperlinkButton { Content = _text("edit_lengths_d4a5ea"), Padding = new Thickness(0) };
                AutomationProperties.SetAutomationId(edit, "timer.editLengths");
                edit.Click += (_, _) => { _editsLengths = !_editsLengths; Draw(); };
                panel.Children.Add(edit);
                if (_editsLengths) panel.Children.Add(Lengths(model));
                panel.Children.Add(Primary(_text("start_421474"), "timer.start", () => Start(TimerMode.Pomodoro, 0)));
                break;
        }
        return panel;
    }

    private string Rhythm(StudyTimerPomodoro rhythm) =>
        string.Format(_text("study_min_break_min_min_long_break_every_b949f7"), rhythm.StudyMinutes, rhythm.ShortBreakMinutes, rhythm.LongBreakMinutes, rhythm.LongBreakEvery);

    private Grid Lengths(StudyTimerModel model)
    {
        var rhythm = model.Pomodoro;
        var limits = model.Limits;
        var study = Number(_text("study_ec2e3e"), rhythm.StudyMinutes, limits.StudyMinutes, "timer.length.study");
        var shortBreak = Number(_text("short_break_e197a5"), rhythm.ShortBreakMinutes, limits.ShortBreakMinutes, "timer.length.shortBreak");
        var longBreak = Number(_text("long_break_5416ae"), rhythm.LongBreakMinutes, limits.LongBreakMinutes, "timer.length.longBreak");
        var every = Number(_text("long_break_every_ad671b"), rhythm.LongBreakEvery, limits.LongBreakEvery, "timer.length.every");
        var boxes = new[] { study, shortBreak, longBreak, every };
        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8, ColumnDefinitions = { new(), new() }, RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
        for (int i = 0; i < boxes.Length; i++)
        {
            Grid.SetRow(boxes[i], i / 2);
            Grid.SetColumn(boxes[i], i % 2);
            grid.Children.Add(boxes[i]);
            boxes[i].ValueChanged += (_, _) => { if (!_isDrawing) _session.SetPomodoro(Value(study), Value(shortBreak), Value(longBreak), Value(every)); };
        }
        return grid;
    }

    /// <summary>A whole number within the engine's limits: an emptied box goes back to what it had.</summary>
    private static NumberBox Number(string header, long value, StudyTimerRange? range, string id)
    {
        var box = new NumberBox
        {
            Header = header, Value = value, SmallChange = 1, LargeChange = 5,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, ValidationMode = NumberBoxValidationMode.InvalidInputOverwritten,
        };
        if (range is not null) (box.Minimum, box.Maximum) = (range.Min, range.Max);
        double last = value;
        box.ValueChanged += (_, _) =>
        {
            if (double.IsNaN(box.Value)) box.Value = last;
            else if (box.Value != Math.Round(box.Value)) box.Value = Math.Round(box.Value);
            else last = box.Value;
        };
        AutomationProperties.SetAutomationId(box, id);
        return box;
    }

    private static int Value(NumberBox box) => (int)Math.Clamp(double.IsNaN(box.Value) ? box.Minimum : Math.Round(box.Value), box.Minimum, box.Maximum);

    private async void Start(TimerMode mode, int minutes)
    {
        bool another = _another;
        _another = false;
        if (_session.Start(mode, minutes))
        {
            // What started comes back as an event; the choice folds now, also if it is the same session again.
            if (another) DispatcherQueue.TryEnqueue(Draw);
            return;
        }
        if (another) DispatcherQueue.TryEnqueue(Draw);
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme, Title = _text("replace_the_current_session_681e39"),
            Content = new TextBlock { Text = string.Format(_text("this_will_stop_20a89f"), _session.Current), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = _text("replace_3287e3"), CloseButtonText = _text("cancel_60cfce"), DefaultButton = ContentDialogButton.Close,
        };
        ReplaceAsked?.Invoke(dialog);
        // The session the question names can end while it is open: the question goes, as on the Mac.
        void Moot() { if (!TimerModel.IsReplaceable(_session.Model)) dialog.Hide(); }
        _session.Changed += Moot;
        try { if (await dialog.ShowAsync() == ContentDialogResult.Primary) _session.Replace(mode, minutes); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog is up
        finally { _session.Changed -= Moot; }
    }

    /// <summary>The question is about to show.</summary>
    internal Action<ContentDialog>? ReplaceAsked { get; set; }

    // ----- A session -----

    private StackPanel Active(TimerContent content, StudyTimerModel model)
    {
        var panel = Running(content);
        if (_another) panel.Children.Add(Choice(model));
        return panel;
    }

    private StackPanel Running(TimerContent content)
    {
        var panel = new StackPanel { Spacing = 8 };
        var head = _look.Text(content.Head, "BodyStrong");
        var side = _look.Text(content.State.Length > 0 ? content.State : content.Position, "Caption", "Secondary");
        panel.Children.Add(Look.Row(8, Look.Icon("\uE916", 14, _look.Brush("Label")), head, side));
        if (content.Session is not (StudyTimerState.Finished or StudyTimerState.AwaitingStart)) Time(panel);
        // With a state the position has no room beside the title.
        if (content.State.Length > 0 && content.Position.Length > 0) panel.Children.Add(Wrapped(content.Position));
        if (content.Next.Length > 0)
        {
            var next = Wrapped(content.Next);
            AutomationProperties.SetAutomationId(next, "timer.next");
            panel.Children.Add(next);
        }
        Buttons(panel, content);
        return panel;
    }

    private void Time(StackPanel panel)
    {
        _time = _look.Text("", "Display");
        _time.TextAlignment = TextAlignment.Center;
        _time.HorizontalAlignment = HorizontalAlignment.Center;
        Typography.SetNumeralAlignment(_time, FontNumeralAlignment.Tabular);
        AutomationProperties.SetAutomationId(_time, "timer.time");
        panel.Children.Add(_time);
        if (_session.Model is { } model && TimerModel.Progress(model, _session.Now) is not null)
        {
            _bar = new ProgressBar { Minimum = 0, Maximum = 1 };
            AutomationProperties.SetName(_bar, _text("progress_bd7c8a"));
            panel.Children.Add(_bar);
        }
    }

    private void Buttons(StackPanel panel, TimerContent content)
    {
        var buttons = new Grid { ColumnSpacing = 6 };
        for (int i = 0; i < content.Buttons.Count; i++)
        {
            var kind = content.Buttons[i];
            string name = TimerModel.ButtonText(kind, _text), id = $"timer.button[{i}]";
            Button button = i == 0 && kind is TimerButton.StartStudying or TimerButton.Resume or TimerButton.StartAgain
                ? Primary(name, id, () => _session.Press(kind))
                : _look.Raised(_look.Text(name, "Body"), name, id, () => _session.Press(kind));
            (button.MinHeight, button.HorizontalAlignment) = (32, HorizontalAlignment.Stretch);
            // «Start studying» is what there is to do: it takes the room.
            buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(kind == TimerButton.StartStudying ? 2 : 1, GridUnitType.Star) });
            Grid.SetColumn(button, i);
            buttons.Children.Add(button);
        }
        if (content.Session != StudyTimerState.Finished)
        {
            // In place, not in a menu, as on the Mac: it opens the choice under the session.
            var other = _look.Raised(Look.Icon(_another ? "\uE70E" : "\uE710", 12, _look.Brush("Label")), _text("new_session_1be8ee"), "timer.new",
                () => { (_another, _editsLengths) = (!_another, false); Draw(); });
            (other.MinHeight, other.MinWidth) = (32, 32);
            ToolTipService.SetToolTip(other, _text("new_session_1be8ee"));
            buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(other, content.Buttons.Count);
            buttons.Children.Add(other);
        }
        panel.Children.Add(buttons);
    }

    private TextBlock Wrapped(string words)
    {
        var block = _look.Text(words, "Caption", "Secondary");
        (block.TextWrapping, block.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        return block;
    }

    private static Button Primary(string name, string id, Action click)
    {
        var button = new Button { Content = name, Style = (Style)Application.Current.Resources["AccentButtonStyle"], HorizontalAlignment = HorizontalAlignment.Stretch, MinHeight = 32 };
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => click();
        return button;
    }
}
