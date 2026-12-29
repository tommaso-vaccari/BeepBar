using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

/// <summary>What the guided tour asks the app for.</summary>
internal sealed class TourHost
{
    /// <summary>Null until the engine runs.</summary>
    public required Func<TourModel?> Read { get; init; }
    /// <summary>It is on screen: it does not open by itself any more.</summary>
    public required Action Opened { get; init; }
    /// <summary>Shows another palette without choosing it, or the chosen one again.</summary>
    public required Action<bool> Demo { get; init; }
    /// <summary>The step about AI agents is on screen: the notice about them has nothing left to say.</summary>
    public Action? AgentsShown { get; init; }
    /// <summary>Opens the taskbar page of Windows' settings.</summary>
    public required Action OpenTaskbar { get; init; }
    public required IUiDispatcher Ui { get; init; }
    public TimeProvider Time { get; init; } = TimeProvider.System;
    /// <summary>Null asks Windows whether it shows animations.</summary>
    public Func<bool>? IsCalm { get; init; }
}

/// <summary>The guided tour in the window: its pages, the elements it points at, and the way back (#480).</summary>
internal sealed partial class ShellView
{
    internal TourHost? TourHost { get; init; }

    private TourState? _tour;
    private TourOverlay? _tourOverlay;
    private (ShellPage Page, SettingsTab Tab, string Focus) _beforeTour;
    private ShellPage _tourPage;
    /// <summary>The tab of the settings that the step opened: two steps in a row are on that page.</summary>
    private SettingsTab? _tourTab;

    private void StartTour() => TryStartTour();

    /// <summary>Never over a question, a lecture on the whole screen, or in a window that is not there. False when it did not open.</summary>
    internal bool TryStartTour()
    {
        if (XamlRoot is null || IsDialogOpen || _lectureSize != LectureSize.Page || _window?.AppWindow is { IsVisible: false } or { Presenter: OverlappedPresenter { State: OverlappedPresenterState.Minimized } }) return false;
        if (TourHost is not { } host || host.Read() is not { Steps.Length: > 0 } tour) return false;
        // A lecture plays when its page opens: the tour comes back to its course.
        var page = _session.Page is { Kind: ShellPageKind.Lesson } lesson ? lesson.CourseId == 0 ? ShellPage.Home : ShellPage.Course(lesson.CourseId) : _session.Page;
        _beforeTour = (page, _settings.Tab, FocusManager.GetFocusedElement(XamlRoot) is DependencyObject at ? AutomationProperties.GetAutomationId(at) : "");
        CloseSearch(focus: false);
        var windows = new UISettings();
        _tour = new TourState(tour, host.Time, host.Ui, () => host.IsCalm?.Invoke() ?? !windows.AnimationsEnabled);
        _tourOverlay = new TourOverlay(_tour, (int)tour.FinaleIndex - 1, _text, Look.Of(this), TourTargets, host.OpenTaskbar);
        _tour.Changed += frame =>
        {
            if (_tourOverlay is not { } overlay) return;
            bool wasOpen = overlay.Open is not null;
            ShowScene(frame.Step.Scene);
            if (frame.Step.Scene == TourStepsItemScene.SettingsAgents) host.AgentsShown?.Invoke();
            overlay.Show(frame);
            if (wasOpen != frame.Step.Interactive) TourChildrenChanged();
        };
        _tour.Demo += host.Demo;
        _tour.Ended += CloseTour;
        Grid.SetRowSpan(_tourOverlay, 2);
        Layers.Children.Add(_tourOverlay);
        GettingFocus += KeepFocus;
        KeyDown += OnTourKey;
        ProcessKeyboardAccelerators += HoldShortcuts;
        _tour.Start();
        TourChildrenChanged();
        host.Opened();
        return true;
    }

    /// <param name="back">Whether to go back to where the user was, or stay on the page that has just been asked for.</param>
    internal void EndTour(bool back)
    {
        if (!back) _beforeTour.Page = _session.Page;
        _tour?.End();
    }

    /// <summary>The user chose a palette or a theme while the tour was showing one.</summary>
    internal void SettleTour() => _tour?.Settle();

    /// <summary>The window goes away: nothing is left running, and nothing is drawn again.</summary>
    internal void AbandonTour()
    {
        if (_tourOverlay is not { } overlay || _tour is not { } tour) return;
        (_tour, _tourOverlay) = (null, null);
        overlay.Stop();
        tour.End();
    }

    private void CloseTour()
    {
        if (_tourOverlay is not { } overlay) return;
        (_tour, _tourOverlay) = (null, null);
        GettingFocus -= KeepFocus;
        KeyDown -= OnTourKey;
        ProcessKeyboardAccelerators -= HoldShortcuts;
        overlay.Stop();
        if (_settings.Tab != _beforeTour.Tab) _settings.Show(_beforeTour.Tab);
        _session.Replace(_beforeTour.Page);
        UpdateLayout();
        // The page is a new one: the same control, or the settings, which lead here again.
        var last = Look.Below(this).OfType<Control>().FirstOrDefault(control => _beforeTour.Focus.Length > 0 && AutomationProperties.GetAutomationId(control) == _beforeTour.Focus);
        if (last?.Focus(FocusState.Programmatic) != true) SettingsButton.Focus(FocusState.Programmatic);
        Layers.Children.Remove(overlay); // after the keyboard has left it, or WinUI looks for a place of its own
        TourChildrenChanged();
        DispatcherQueue.TryEnqueue(DrawSheets); // one may be waiting
    }

    /// <summary>Another page was asked for, such as from the panel or in the step that lets the settings be used.</summary>
    private void LeaveTour(ShellPage page)
    {
        if (_tour?.Shown is not null && page != _tourPage) EndTour(back: false);
    }

    private void ShowScene(TourStepsItemScene scene)
    {
        var page = scene switch
        {
            // The page of a lecture would play it: as on the Mac, that step stays with the course.
            TourStepsItemScene.Course or TourStepsItemScene.Lecture when _content?.Model.Courses is [var first, ..] => ShellPage.Course(first.Id),
            TourStepsItemScene.News => new(ShellPageKind.News),
            TourStepsItemScene.SettingsLook or TourStepsItemScene.SettingsAgents => new(ShellPageKind.Settings),
            _ => ShellPage.Home,
        };
        SettingsTab? tab = scene switch { TourStepsItemScene.SettingsLook => SettingsTab.Look, TourStepsItemScene.SettingsAgents => SettingsTab.Agents, _ => null };
        if (page == _tourPage && page == _session.Page && tab == _tourTab) return;
        (_tourPage, _tourTab) = (page, tab);
        if (tab is { } shown) _settings.Show(shown);
        _session.Replace(page);
    }

    /// <summary>
    /// The elements that the steps name, in the window as it is now. Those of the notification area are in another window,
    /// and no step opens a lecture: like a list that is empty, they have no element, and the card stays alone.
    /// </summary>
    private Func<string, FrameworkElement?> TourTargets()
    {
        var page = Look.Below(PageHost).OfType<FrameworkElement>().ToLookup(AutomationProperties.GetAutomationId);
        FrameworkElement? On(string id, int index = 0) => page[id].Where(element => element.ActualHeight > 0).ElementAtOrDefault(index);
        return target => target switch
        {
            "sidebar" => Look.Below(Navigation).OfType<FrameworkElement>().FirstOrDefault(element => element.Name == "PaneContentGrid"),
            "sidebar.home" => _home,
            "sidebar.watchlist" => _watchlist,
            "sidebar.news" => _newsItem,
            "sidebar.courses" => _courses is [var first, ..] ? _items.GetValueOrDefault(ShellPage.Course(first.Id)) : null,
            "sidebar.unsynced" => Navigation.MenuItems.Contains(_unsyncedTitle) ? _unsyncedTitle : null,
            "course.lessons" => On("course.lessons"),
            "course.progressBar" => On("course.lessons.progress"),
            "course.filters" => On("course.lessons.filter"),
            "course.doneCircle" => On("course.lessons.check"),
            "course.materials" => On("course.materials"),
            "materials.preview" => On("course.materials.file"),
            "materials.contextMenu" => On("course.materials.file", 1) ?? On("course.materials.file"),
            "materials.dragTarget" => On("course.materials.folder"),
            "news.toolbar" => BarCommands,
            "news.syncButton" => SyncButton,
            "settings.appearance" => PageHost, // also while the palette editor is open in it
            "settings.agents" => PageHost,
            "settings.agents.setup" => On("settings.agents.setup"), // gone once agents are allowed, and its label with it
            "settings.agents.copy" => On("settings.agents.copy"),
            "settings.themeAuto" => On("settings.theme[0]"),
            "settings.palettes" => On($"settings.palette[{(int)Palette.Carta}]"),
            "settings.courseColors" => On("settings.colours"),
            "help.menu" or "help.tour" => SettingsButton, // the tour is in the settings: the title bar has no help menu
            _ => null,
        };
    }

    // ----- What is behind it -----

    private static bool IsIn(DependencyObject? element, DependencyObject? parent)
    {
        for (; element is not null; element = VisualTreeHelper.GetParent(element)) if (element == parent) return true;
        return false;
    }

    /// <summary>The keyboard stays on the card, and in what the step lets the user try.</summary>
    private void KeepFocus(UIElement sender, GettingFocusEventArgs e)
    {
        if (_tourOverlay is not { } overlay || e.NewFocusedElement is not { } next || IsIn(next, overlay)) return;
        var open = overlay.Open;
        if (open is not null && IsIn(next, open)) return;
        var place = open is not null && IsIn(e.OldFocusedElement, overlay) ? FocusManager.FindFirstFocusableElement(open) : overlay.NextButton;
        if (place is null || !e.TrySetNewFocusedElement(place)) e.TryCancel();
    }

    private void OnTourKey(object sender, KeyRoutedEventArgs e) => _tourOverlay?.Press(e, IsIn(e.OriginalSource as DependencyObject, _tourOverlay.Card));

    /// <summary>The shortcuts of the pages, such as Ctrl+Z. Those of this window know of the tour.</summary>
    private void HoldShortcuts(UIElement sender, ProcessKeyboardAcceleratorEventArgs e) => e.Handled |= e.Modifiers.HasFlag(VirtualKeyModifiers.Control);

    // The screen reader does not find what is behind the card either.

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private void TourChildrenChanged() => (FrameworkElementAutomationPeer.FromElement(this) as Peer)?.RaiseStructureChangedEvent(AutomationStructureChangeType.ChildrenInvalidated, null);

    private sealed partial class Peer(ShellView view) : FrameworkElementAutomationPeer(view)
    {
        protected override bool IsControlElementCore() => false;
        protected override bool IsContentElementCore() => false;

        protected override IList<AutomationPeer> GetChildrenCore() =>
            view._tour?.Shown is { Step.Interactive: false } && view._tourOverlay is { } overlay ? [CreatePeerForElement(overlay.Card)] : base.GetChildrenCore();
    }
}
