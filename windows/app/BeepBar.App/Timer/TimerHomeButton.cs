using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;

namespace BeepBar.App;

/// <summary>
/// The button of the timer in Home's header (#951): an icon, or the time that runs, which opens the same control as the
/// tray panel in a flyout. It is on the left of what was there, so a longer time takes room from the note and moves nothing.
/// </summary>
internal sealed class TimerHomeButton : UserControl
{
    private readonly TimerSession _session;
    private readonly Func<string, string> _text;
    private readonly Button _button;
    private readonly TextBlock _time = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Flyout _flyout = new();

    public TimerHomeButton(TimerSession session, Func<string, string> text)
    {
        (_session, _text) = (session, text);
        IsTabStop = false;
        _time.Style = (Style)Application.Current.Resources["BbBodyTextStyle"];
        Typography.SetNumeralAlignment(_time, FontNumeralAlignment.Tabular);
        _button = new Button { MinWidth = 32, MinHeight = 32, Padding = new Thickness(8, 0, 8, 0), Flyout = _flyout };
        AutomationProperties.SetAutomationId(_button, "home.timer");
        _flyout.Opening += (_, _) => _flyout.Content = new TimerView(session, text, folds: false) { Width = 300, ReplaceAsked = _ => _flyout.Hide() };
        _flyout.Closed += (_, _) => _flyout.Content = null;
        Content = _button;
        Look.Follow(this, () => { _shape = null; Draw(); });
        Loaded += (_, _) =>
        {
            session.Changed -= Draw; // Loaded can come twice
            session.Ticked -= Draw;
            session.Changed += Draw;
            session.Ticked += Draw;
            session.SetHomeShown(this, true);
            Draw();
        };
        Unloaded += (_, _) =>
        {
            session.Changed -= Draw;
            session.Ticked -= Draw;
            session.SetHomeShown(this, false);
        };
    }

    private Grid? _face;
    private (bool Time, bool Due)? _shape;

    private void Draw()
    {
        var model = _session.Model;
        bool counts = model is { State: StudyTimerState.Running or StudyTimerState.Paused };
        bool due = model is { State: StudyTimerState.AwaitingStart };
        string said = model is null ? _text("study_timer_35deec") : TimerModel.Spoken(model, _session.Now, _text);
        // The same marks as the Mac's menu bar: paused, and a study that waits to be started.
        bool waits = model is { State: StudyTimerState.AwaitingStart };
        if (counts) _time.Text = (model!.State == StudyTimerState.Paused ? "\u23F8\uFE0E " : "") + TimerModel.Clock(TimerModel.Seconds(model, _session.Now));
        else if (waits) _time.Text = "\u25B6\uFE0E";
        AutomationProperties.SetName(_button, said);
        if (_shape == (counts, due)) return;
        _shape = (counts, due);
        var look = Look.Of(this);
        // Something waits for the student: the icon takes the accent.
        var icon = Look.Icon("\uE916", 14, look.Brush(due ? "Accent" : "Label"));
        if (_face is not null) _face.Children.Clear();
        _face = new Grid { ColumnSpacing = 6, ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } }, Children = { icon } };
        if (counts || due) { Grid.SetColumn(_time, 1); _face.Children.Add(_time); }
        _button.Content = _face;
        ToolTipService.SetToolTip(_button, _text("study_timer_35deec"));
    }
}
