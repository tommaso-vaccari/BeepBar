using BeepBar.Core.Interop;
using System.Globalization;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BeepBar.App;

/// <summary>The settings (#486): one tab at a time, each a list of cards.</summary>
internal sealed partial class SettingsView : UserControl
{
    private const double RowHeight = 68, Gap = 3, TileWidth = 236, PictureWidth = 224, PictureHeight = 126;

    private readonly SettingsSession _session;
    private readonly Func<string, string> _text;
    private readonly Action _tour;
    private readonly SelectorBar _tabs = new();
    private readonly StackPanel _body = new() { Spacing = Gap, Padding = new Thickness(Look.PageInset, 4, Look.PageInset, Look.PageInset) };
    private Look _look;
    private readonly Dictionary<Palette, Look.Swatches> _palettes = [];
    private SettingsPage? _shown;
    /// <summary>What makes the controls show a choice that was made elsewhere, such as in the panel.</summary>
    private Action<SettingsPage>? _follow;
    private int _rows;
    /// <summary>Has the keyboard after a change of language, when the window is new.</summary>
    public const string LanguageId = "settings.language";
    private Button? _choose;
    private readonly Grid _page;
    private PaletteEditor? _editor;
    private CustomPalette? _own;
    /// <summary>The question that is open, and the account it is about.</summary>
    private (ContentDialog Dialog, long? User)? _asked;
    /// <summary>A question is fully open: a button pressed earlier answers nothing.</summary>
    internal Action? QuestionOpened { get; set; }
    private bool _coloursOpen;

    /// <param name="tour">Opens the guided tour.</param>
    public SettingsView(SettingsSession session, Func<string, string> text, Action tour)
    {
        (_session, _text, _look, _tour) = (session, text, Look.Of(this), tour);
        foreach (var (tab, key) in new[] { (SettingsTab.General, "general_f38b54"), (SettingsTab.Look, "appearance_7c05a2"), (SettingsTab.Sync, "sync_1ea3b9"), (SettingsTab.Lessons, "lessons_fd7e5a"), (SettingsTab.Account, "account_ea4b7f"), (SettingsTab.Agents, "ai_agents_c45163"), (SettingsTab.Advanced, "advanced_f6d201") })
        {
            var item = Tabs.Tab(text(key), tab);
            AutomationProperties.SetAutomationId(item, $"settings.tab[{(int)tab}]");
            _tabs.Items.Add(item);
        }
        Tabs.Fit(_tabs, double.PositiveInfinity);
        SizeChanged += (_, change) => Tabs.Fit(_tabs, change.NewSize.Width);
        AutomationProperties.SetName(_tabs, text("settings_456822"));
        _tabs.SelectionChanged += (bar, _) => { if (bar.SelectedItem?.Tag is SettingsTab tab && tab != _shown?.Tab) _session.Show(tab); };
        AutomationProperties.SetAutomationId(_body, "settings.body");
        var scroll = new ScrollViewer { Content = _body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 1);
        Content = _page = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { _tabs, scroll } };

        Look.Follow(this, () => { if (_shown is { } page) Draw(page, redraw: true); if (_editor is { } editor) editor.Next = Edit(editor.Draft, XamlRoot is null ? null : (FocusManager.GetFocusedElement(XamlRoot) as DependencyObject) is { } at ? AutomationProperties.GetAutomationId(at) : null); });
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) => { if (_shown is null) session.Open(page => Draw(page, redraw: false)); };
    }

    /// <summary>The controls keep what the user does to them; only another tab, another text or other colours make them again.</summary>
    private void Draw(SettingsPage page, bool redraw)
    {
        var before = _shown;
        _shown = page;
        if (_asked is { } asked && asked.User != page.User) asked.Dialog.Hide();
        if (_editor is not null && page.Tab != SettingsTab.Look) Close();
        _tabs.SelectedItem = _tabs.Items[(int)page.Tab];
        _look = Look.Of(this); // first: every way through here colours the tabs
        foreach (var tab in _tabs.Items)
        {
            bool isShown = tab == _tabs.SelectedItem;
            (tab.FontWeight, tab.Foreground) = (isShown ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal, _look.Brush(isShown ? "Label" : "Secondary"));
        }
        // The Sync tab as well: only the row of the notifications has another control when Windows blocks them.
        var turned = before?.Sync is { } was && page.Sync is { } now ? now with { NotificationsBlocked = was.NotificationsBlocked } : null;
        // On the tab of the lessons only what the rows say changes, unless there are other kinds of audio to choose from.
        var lessons = page.Tab == SettingsTab.Lessons && before?.Lessons is not null && page.Lessons is not null && Equals(before.Lessons.Audio?.Kinds, page.Lessons.Audio?.Kinds) ? page.Lessons : before?.Lessons;
        // On the tab of the account the address and the study data are followed: what is being typed stays where it is.
        var polimi = before?.Polimi is { } old && page.Polimi?.HasEmail == old.HasEmail ? page.Polimi : before?.Polimi;
        // Another colour is painted on the row it has; other courses are other rows.
        var coloured = before?.Colours is { } had && page.Colours is { } has && had.Select(course => course with { Hue = 0 }).SequenceEqual(has.Select(course => course with { Hue = 0 })) ? has : before?.Colours;
        if (!redraw && before is not null && before with { Options = page.Options, Language = page.Language, Sync = turned, Updates = page.Updates, Agents = page.Agents, Downloads = page.Downloads, DownloadsPath = page.DownloadsPath, Colours = coloured, Lessons = lessons, Polimi = polimi } == page && before.Options with { Panel = page.Options.Panel, Theme = page.Options.Theme, Palette = page.Options.Palette, Player = page.Options.Player } == page.Options)
        {
            _follow?.Invoke(page);
            return;
        }
        // The control that made the change is made again too: the keyboard stays on it.
        var focused = _session.IsActive && XamlRoot is not null ? FocusManager.GetFocusedElement(XamlRoot) as Control : null;
        string? id = focused is not null && Look.Below(_body).Contains(focused) ? AutomationProperties.GetAutomationId(focused) : null;
        var state = focused?.FocusState ?? FocusState.Unfocused;
        _body.Children.Clear();
        (_rows, _follow) = (0, null);
        if (page.Tab == SettingsTab.General) General(page);
        else if (page.Sync is { } sync) Sync(sync);
        else if (page.Tab == SettingsTab.Lessons) Lessons(page);
        else if (page.Account is { } shown) Account(shown, page.Lessons);
        else if (page.Updates is { } updates) Advanced(updates);
        else if (page.Tab == SettingsTab.Agents) Agents(page);
        else Appearance(page);
        // Narrator says that the instructions are on the clipboard.
        if (page.Copied && before is { Copied: false } && Look.Below(_body).OfType<Button>().FirstOrDefault(button => AutomationProperties.GetAutomationId(button) == CopyId) is { } copy)
            FrameworkElementAutomationPeer.CreatePeerForElement(copy).RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, _text("copied_d62f51"), "settings.agents.copied");
        // And what became of the folder just picked.
        if (page.Tab == SettingsTab.General && before?.Tab == page.Tab && (before.Folder, before.FolderDetail) != (page.Folder, page.FolderDetail))
            FrameworkElementAutomationPeer.CreatePeerForElement(_choose!).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, $"{page.Folder}. {page.FolderDetail}", "settings.folder");
        // And how a check or a sign-in ended.
        if (page.Account is { IsBusy: false } account && before?.Account is { IsBusy: true })
            FrameworkElementAutomationPeer.CreatePeerForElement((Control)_tabs.SelectedItem).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, $"{account.Name}. {account.Detail}", "settings.account");
        if (string.IsNullOrEmpty(id)) return;
        UpdateLayout();
        var controls = Look.Below(_body).OfType<Control>().Where(control => control.IsEnabled || control.AllowFocusWhenDisabled).ToLookup(AutomationProperties.GetAutomationId);
        // Opening at login has two controls, and only one of them can be used.
        bool login = id is "settings.toggle[0]" or "settings.login.windows";
        var next = controls[id].Concat(login ? controls["settings.toggle[0]"].Concat(controls["settings.login.windows"]) : []).FirstOrDefault() ?? (Control)_tabs.SelectedItem;
        next.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);
    }

    // ----- General -----

    private void General(SettingsPage page)
    {
        Title("SettingsStartup");
        var login = Toggle("open_beepbar_at_login_4b4c8a", "settings.toggle[0]", page.LoginDetail, page => page.Options.Login == LoginItemStatus.Enabled, _session.SetLogin);
        login.IsEnabled = page.Options.CanChangeLogin && !page.LoginNeedsWindows;
        login.Toggled += (_, _) => login.IsOn = _shown!.Options.Login == LoginItemStatus.Enabled; // a refusal turns it back
        Card("open_beepbar_at_login_4b4c8a", page.LoginDetail, page.LoginNeedsWindows ? Look.Line(12, Button("SettingsOpenWindows", "settings.login.windows", _session.OpenWindowsStartup), login) : login);

        // Each language in its own name, for who cannot read this one.
        var language = new ComboBox { MinWidth = 120, ItemsSource = new[] { "Italiano", "English" }, SelectedIndex = (int?)page.Language ?? -1, IsEnabled = page.Language is not null };
        AutomationProperties.SetName(language, _text("language_ac3c6a"));
        AutomationProperties.SetAutomationId(language, LanguageId);
        language.SelectionChanged += (_, _) => { if (language.SelectedIndex >= 0 && language.SelectedIndex != (int?)_shown!.Language) _session.SetLanguage((SettingsLanguage)language.SelectedIndex); };
        _follow += page => language.SelectedIndex = (int?)page.Language ?? -1;
        Card("language_ac3c6a", null, language);

        Title("materials_folder_2802cb");
        var choose = Button(page.Folder is null ? "choose_folder_73a02e" : "change_1a6c2e", "settings.folder.choose", _session.ChooseFolder);
        AutomationProperties.SetHelpText(choose, page.FolderDetail);
        _choose = choose;
        var folder = Card(null, page.FolderDetail, page.Folder is null ? choose : Look.Line(8, Button("show_fe2dfe", "settings.folder.show", _session.ShowFolder), choose), page.Folder ?? _text("no_folder_chosen_2e61c6"), FileIcon.PlainFolder(_look, 26));
        ToolTipService.SetToolTip(folder, page.FolderPath);

        Title("SettingsPanel");
        Card("courses_e69edf", null, Choice("courses_e69edf", "settings.segment[0]", page => page.Options.Panel.Grid ? 1 : 0, index => _session.SetPanel(_shown!.Options.Panel with { Grid = index == 1 }), "list_ead496", "grid_a1b9db"));
        Card("progress_bd7c8a", _text("bars_and_pie_use_the_course_colour_the_state_is_3fc3df"), Choice("progress_bd7c8a", "settings.segment[1]", page => (int)page.Options.Panel.Progress,
            index => _session.SetPanel(_shown!.Options.Panel with { Progress = (PanelProgress)index }), "histogram_07b86a", "pie_23fe3d", "hidden_6b2a16"));

        Title("help_f89934");
        Card("beepbar_tour_b06d31", null, Button("watch_this_tour_again_96d3d1", "settings.tour", _tour));
    }

    // ----- Sync -----

    private static readonly (int Minutes, string Key)[] Intervals = [(30, "every_30_minutes_404da0"), (60, "every_hour_788674"), (120, "every_2_hours_5db0cc"), (240, "every_4_hours_779f9c"), (480, "3_times_a_day_d7824c"), (0, "manual_only_b5b534")];

    private void Sync(SettingsSync sync)
    {
        Title("when_c44b9c");
        var often = new ComboBox { MinWidth = 180, ItemsSource = Intervals.Select(choice => _text(choice.Key)).ToArray(), SelectedIndex = Chosen(_shown!) };
        AutomationProperties.SetName(often, _text("check_for_news_6ec3c3"));
        AutomationProperties.SetHelpText(often, sync.LastSync);
        AutomationProperties.SetAutomationId(often, "settings.sync.often");
        often.SelectionChanged += (_, _) => { if (often.SelectedIndex is >= 0 and var index && index != Chosen(_shown!)) _session.SetMinutes(Intervals[index].Minutes); };
        _follow += page => often.SelectedIndex = Chosen(page);
        _follow += page => AutomationProperties.SetHelpText(often, page.Sync!.LastSync);
        Card("check_for_news_6ec3c3", sync.LastSync, often, live: page => page.Sync!.LastSync);

        string saver = _text("on_a_hotspot_or_metered_network_i_wait_for_wi_fi_04e28a");
        Card("data_saver_4eb9c3", saver, Toggle("data_saver_4eb9c3", "settings.sync.saver", saver, page => page.Sync?.DataSaver == true, _session.SetDataSaver));

        string about = _text(sync.NotificationsBlocked ? "SettingsNotificationsBlocked" : "new_materials_choices_to_make_expired_sign_in_pl_e01ee8");
        var notify = Toggle("notifications_b12bb6", "settings.sync.notifications", about, page => page.Sync?.Notifications == true, _session.SetNotifications);
        Card("notifications_b12bb6", about, sync.NotificationsBlocked ? Look.Line(12, Button("SettingsOpenWindows", "settings.sync.windows", _session.OpenWindowsNotifications), notify) : notify);

        Title("courses_e69edf");
        var refresh = Button("refresh_courses_2d6859", "settings.sync.refresh", _session.RefreshCourses);
        refresh.AllowFocusWhenDisabled = true; // it waits for its own list: the keyboard stays on it
        bool asked = false;
        string said = sync.Courses;
        refresh.Click += (_, _) => asked = true;
        void Offer(SettingsSync sync)
        {
            refresh.IsEnabled = sync.CanRefresh;
            AutomationProperties.SetHelpText(refresh, sync.Courses);
            // Narrator says what became of the list the user asked for.
            if (asked && said != sync.Courses)
                FrameworkElementAutomationPeer.CreatePeerForElement(refresh).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, sync.Courses, "settings.sync.refresh");
            (asked, said) = (asked && !sync.CanRefresh, sync.Courses);
        }
        Offer(sync);
        _follow += page => Offer(page.Sync!);
        Card("course_list_12b9de", sync.Courses, refresh, live: page => page.Sync!.Courses);
        var excluded = OfCourses("excluded_files_88dc31", "show_8f0232", "settings.sync.excluded", page => page.Sync!.Synced.Count > 0, page => page.Sync!.Excluded, _session.ShowExcluded);
        Card("excluded_files_88dc31", sync.Excluded, excluded, live: page => page.Sync!.Excluded);
        var organize = OfCourses("folder_organization_3fda36", "organize_f7ee6b", "settings.sync.organize", page => page.Sync!.CanOrganize, page => page.Sync!.Organize, _session.Organize);
        Card("folder_organization_3fda36", sync.Organize, organize, live: page => page.Sync!.Organize);

        static int Chosen(SettingsPage page) => Array.FindIndex(Intervals, choice => choice.Minutes == page.Sync?.Minutes);
    }

    /// <summary>A button with the synced courses, as they are when it opens.</summary>
    private Button OfCourses(string row, string key, string id, Func<SettingsPage, bool> isOn, Func<SettingsPage, string> says, Action<long> choose)
    {
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            foreach (var course in _shown?.Sync?.Synced ?? new([]))
            {
                var item = new MenuFlyoutItem { Text = course.Name };
                item.Click += (_, _) => choose(course.Id);
                menu.Items.Add(item);
            }
        };
        var button = new DropDownButton { Content = _text(key), Flyout = menu };
        AutomationProperties.SetName(button, $"{_text(row)}, {_text(key)}");
        AutomationProperties.SetAutomationId(button, id);
        void Offer(SettingsPage page)
        {
            button.IsEnabled = isOn(page);
            AutomationProperties.SetHelpText(button, says(page));
        }
        Offer(_shown!);
        _follow += Offer;
        return button;
    }

    // ----- Account -----

    private void Account(SettingsAccount account, SettingsLessons? lessons)
    {
        Title(null, string.Format(_text("materials_b71c50"), account.Platform));
        if (account.State == AccountState.NotConnected)
        {
            var sites = new SitePicker(_text, _session.Universities, "settings.site", false, _session.ChooseSite) { Width = 340 };
            sites.Show(account.Site, !account.IsBusy);
            Card("university_733946", null, sites);
        }
        var signOut = account.CanSignOut ? Button("sign_out_362571", "settings.account.signOut", ConfirmSignOut) : null;
        Button? signIn = null;
        if (account.SignIn is { } label)
        {
            signIn = new Button { Content = label, Style = (Style)Application.Current.Resources["AccentButtonStyle"], IsEnabled = !account.IsBusy };
            AutomationProperties.SetAutomationId(signIn, "settings.account.signIn");
            signIn.Click += (_, _) => _session.SignIn();
        }
        // What can be signed out of can be checked.
        var verify = account.CanSignOut ? Button("verify_0b64a6", "settings.account.verify", _session.Verify) : null;
        if (verify is not null)
        {
            verify.AllowFocusWhenDisabled = true; // it waits for its own answer: the keyboard stays on it
            AutomationProperties.SetHelpText(verify, account.Detail);
        }
        foreach (var button in new[] { verify, signOut }) if (button is not null) button.IsEnabled = !account.IsBusy;
        var busy = account.IsBusy ? new ProgressRing { Width = 20, Height = 20, MinWidth = 0, MinHeight = 0 } : null;
        var dot = Look.Dot(8, _look.Brush(account.State switch { AccountState.Connected => "Ok", AccountState.Expired => "Warn", _ => "Tertiary" }));
        var picture = new PersonPicture { Width = 36, Height = 36, Initials = account.State == AccountState.NotConnected ? "" : ShellModelBuilder.Initials(account.Name) };
        AutomationProperties.SetAccessibilityView(picture, AccessibilityView.Raw);
        var ring = new Microsoft.UI.Xaml.Shapes.Ellipse();
        _look.Portrait(picture, ring);
        var buttons = Look.Line(12, busy, verify, signOut, signIn);
        foreach (var button in buttons.Children.OfType<Button>()) button.HorizontalAlignment = HorizontalAlignment.Stretch;
        var card = Card(null, account.Detail, buttons, account.Name, new Grid { Width = 40, Height = 40, Children = { ring, picture } }, dot);
        // One under the other when a small window or large text leaves too little room for the words. The ring is not counted: a check must not move them.
        card.SizeChanged += (_, size) => buttons.Orientation = buttons.Children.OfType<Button>().Sum(part => part.DesiredSize.Width + buttons.Spacing) > size.NewSize.Width / 2 ? Orientation.Vertical : Orientation.Horizontal;
        if (lessons is not null && _shown!.Polimi is { } polimi) Polimi(lessons, polimi);
        if (_shown!.Leftovers is { } leftovers) Leftovers(leftovers);
    }

    /// <summary>Only after a deletion that failed, as on the Mac.</summary>
    private void Leftovers(SettingsLeftovers left)
    {
        Title("to_resolve_64ceef");
        void Row(string says, Button retry)
        {
            AutomationProperties.SetHelpText(retry, _text(says));
            Card(says, null, retry, wraps: true);
        }
        if (left.History) Row("SettingsHistoryLeft", Button("retry_deleting_history_cf1424", "settings.study.retry", _session.RetryStudyDeletion));
        if (!left.Session) return;
        var session = Button("retry_deletion_135f97", "settings.polimi.retry", _session.RetrySessionDeletion);
        session.IsEnabled = left.CanRetrySession;
        Row("session_deletion_failed_cookies_and_email_may_st_e8dd00", session);
    }

    /// <summary>The sign-in of the recordings, which is not the one of the materials.</summary>
    private void Polimi(SettingsLessons lessons, SettingsPolimi polimi)
    {
        Title("polimi_lecture_recordings_9ecc54");
        FrameworkElement? control = null;
        if (lessons.Access == SettingsRecordingsAccess.SigningIn) control = new ProgressRing { Width = 20, Height = 20, MinWidth = 0, MinHeight = 0 };
        else if (lessons.Access != SettingsRecordingsAccess.Off)
        {
            bool isReady = lessons.Access == SettingsRecordingsAccess.Ready;
            var signIn = Button(isReady ? "sign_in_again_3f7896" : "sign_in_with_polimi_569c1c", "settings.polimi.signIn", _session.SignInToRecordings);
            if (!isReady || lessons.Expiring) signIn.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
            AutomationProperties.SetHelpText(signIn, lessons.AccessDetail);
            control = signIn;
        }
        Card("polimi_sign_in_6c0ca3", lessons.AccessDetail, control, dot: lessons.Access switch
        {
            SettingsRecordingsAccess.Ready => Look.Dot(8, _look.Brush(lessons.Expiring ? "Warn" : "Ok")),
            SettingsRecordingsAccess.NeedsSignIn => Look.Dot(8, _look.Brush("Warn")),
            _ => null,
        });
        if (polimi.HasEmail) Email(polimi);

        Title("study_data_c28b6d");
        var forget = Button("forget_6e47fa", "settings.study.forget", ConfirmForget);
        foreach (string state in new[] { "", "PointerOver", "Pressed" }) forget.Resources["ButtonForeground" + state] = _look.Brush("BadInk"); // deletes, as on the Mac
        void Offer(SettingsPolimi now)
        {
            forget.IsEnabled = now.CanForget;
            AutomationProperties.SetHelpText(forget, now.ForgetDetail);
        }
        Offer(polimi);
        _follow += page => Offer(page.Polimi!);
        Card("lessons_done_watchlist_and_positions_in_videos_32ad9e", polimi.ForgetDetail, forget, live: page => page.Polimi!.ForgetDetail);
    }

    /// <summary>The address is personal data: it goes from the field to the engine and nowhere else.</summary>
    private void Email(SettingsPolimi polimi)
    {
        var box = new TextBox { Width = 230, IsSpellCheckEnabled = false, InputScope = new() { Names = { new(InputScopeNameValue.EmailSmtpAddress) } } };
        AutomationProperties.SetName(box, _text("polimi_email_a290ba"));
        AutomationProperties.SetAutomationId(box, "settings.polimi.email");
        var confirm = new Button();
        AutomationProperties.SetAutomationId(confirm, "settings.polimi.email.confirm");
        confirm.Click += (_, _) => _session.ConfirmEmail();
        box.TextChanged += (_, _) => _session.TypeEmail(box.Text);
        box.KeyDown += (_, e) => { if (e.Key == Windows.System.VirtualKey.Enter) { e.Handled = true; _session.ConfirmEmail(); } };
        string said = polimi.Note;
        void Offer(SettingsPolimi now)
        {
            if (box.Text != now.Draft) (box.Text, box.SelectionStart) = (now.Draft, now.Draft.Length);
            box.IsEnabled = now.CanEdit;
            AutomationProperties.SetHelpText(box, now.Note);
            bool had = confirm.FocusState != FocusState.Unfocused;
            confirm.Visibility = now.Confirm is null ? Visibility.Collapsed : Visibility.Visible;
            confirm.Content = now.Confirm;
            if (had && now.Confirm is null) box.Focus(FocusState.Programmatic);
            // Narrator says why the address was not taken.
            if (said != now.Note)
                FrameworkElementAutomationPeer.CreatePeerForElement(box).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, now.Note, "settings.polimi.email");
            said = now.Note;
        }
        Offer(polimi);
        _follow += page => Offer(page.Polimi!);
        Card("polimi_email_a290ba", polimi.Note, Look.Line(8, box, confirm), live: page => page.Polimi!.Note);
    }

    // ----- Lessons -----

    private void Lessons(SettingsPage page)
    {
        Title("recordings_6dbaef");
        if (page.Lessons is not { } lessons)
        {
            Card("recorded_lectures_0d2661", _text("recorded_lectures_are_only_available_for_politec_04eec4"), null);
            return;
        }
        var show = Toggle("show_recorded_lectures_55bf2f", "settings.lessons.show", lessons.Detail, page => page.Lessons?.IsOn == true, _session.SetRecordings);
        show.IsEnabled = lessons.CanChange;
        _follow += page => { show.IsEnabled = page.Lessons!.CanChange; AutomationProperties.SetHelpText(show, page.Lessons.Detail); };
        Card("show_recorded_lectures_55bf2f", lessons.Detail, show, live: page => page.Lessons!.Detail);
        // Two fixed values, as on the Mac: the row says what BeepBar does.
        Card("mark_as_done_past_84cd39", _text("lessons_you_mark_in_class_always_count_as_done_8750c7"), Fixed("mark_as_done_past_84cd39", "settings.lessons.done", "90%"));

        Title("player_9350ad");
        var culture = CultureInfo.GetCultureInfo(_text("LanguageTag"));
        static PlayerPreferences Player(SettingsPage page) => page.Options.Player ?? new();
        static int Chosen(SettingsPage page) => Array.IndexOf(PlayerPreferences.Speeds, Player(page).Speed);
        var speed = new ComboBox { MinWidth = 120, ItemsSource = PlayerPreferences.Speeds.Select(each => PlayerPreferences.Label(each, culture)).ToArray(), SelectedIndex = Chosen(page) };
        AutomationProperties.SetName(speed, _text("default_speed_c50665"));
        AutomationProperties.SetAutomationId(speed, "settings.player.speed");
        speed.SelectionChanged += (_, _) => { if (speed.SelectedIndex is >= 0 and var index && index != Chosen(_shown!)) _session.SetPlayer(Player(_shown!) with { Speed = PlayerPreferences.Speeds[index] }); };
        _follow += page => speed.SelectedIndex = Chosen(page);
        Card("default_speed_c50665", null, speed);
        static AudioKind[] Kinds(SettingsPage page) => [AudioKind.Off, .. page.Lessons?.Audio?.Kinds ?? new([])];
        static int Heard(SettingsPage page) => Array.IndexOf(Kinds(page), page.Lessons?.Audio?.Choice ?? AudioKind.Off);
        string aboutAudio = _text(lessons.Audio is null ? "enhanced_audio_is_unavailable_reinstall_beepbar_bd6673" : "SettingsAudioDetail");
        var audio = new ComboBox { MinWidth = 180, ItemsSource = Kinds(page).Select(kind => _text(LectureAudio.Key(kind))).ToArray(), SelectedIndex = Heard(page), IsEnabled = lessons.Audio is not null };
        AutomationProperties.SetName(audio, _text("enhanced_audio_36889d"));
        AutomationProperties.SetHelpText(audio, aboutAudio);
        AutomationProperties.SetAutomationId(audio, "settings.player.audio");
        audio.SelectionChanged += (_, _) => { if (audio.SelectedIndex is >= 0 and var index && index != Heard(_shown!)) _session.SetAudio(Kinds(_shown!)[index]); };
        _follow += page => audio.SelectedIndex = Heard(page);
        Card("enhanced_audio_36889d", aboutAudio, audio);
        Card("skip_with_a1fc71", null, Fixed("skip_with_a1fc71", "settings.player.skip", string.Format(_text("seconds_dacd10"), PlayerPreferences.SkipSeconds)));
        string about = _text("SettingsMediaControlsDetail");
        Card("SettingsMediaControls", about, Toggle("SettingsMediaControls", "settings.player.controls", about, page => Player(page).MediaControls, on => _session.SetPlayer(Player(_shown!) with { MediaControls = on })));
    }

    /// <summary>A value that cannot be changed.</summary>
    private ComboBox Fixed(string name, string id, string value)
    {
        var box = new ComboBox { MinWidth = 120, ItemsSource = new[] { value }, SelectedIndex = 0, IsEnabled = false };
        AutomationProperties.SetName(box, _text(name));
        AutomationProperties.SetAutomationId(box, id);
        return box;
    }

    private void ConfirmSignOut()
    {
        if (_shown?.Account is { } account)
            Ask(string.Format(_text("sign_out_of_the_account_7ab7f0"), account.Platform), "SettingsSignOutDetail", "sign_out_a08d90", "settings.account.confirm", _session.SignOut);
    }

    private void ConfirmForget() => Ask(_text("forget_study_data_bb15df"), "you_lose_the_lessons_marked_as_done_the_watchlis_5542ef", "forget_486434", "settings.study.confirm", _session.ForgetStudyData);

    /// <summary>Cancel is the default button. A second dialog cannot open over the first.</summary>
    private async void Ask(string title, string detail, string primary, string id, Action yes)
    {
        if (_asked is not null) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme, Title = title,
            Content = new TextBlock { Text = _text(detail), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = _text(primary), CloseButtonText = _text("cancel_60cfce"), DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, id);
        dialog.Opened += (_, _) => QuestionOpened?.Invoke();
        var guarded = _session.Guarded(yes);
        _asked = (dialog, _shown?.User);
        try { if (await dialog.ShowAsync() == ContentDialogResult.Primary) guarded(); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog is open
        finally { _asked = null; }
    }

    // ----- Advanced -----

    private void Advanced(SettingsUpdates updates)
    {
        Title("updates_e1b48e");
        var check = Button("check_for_updates_190a52", "settings.updates.check", _session.CheckForUpdates);
        Card(null, updates.Detail, check, $"BeepBar {updates.Version}", live: page => page.Updates!.Detail);
        var automatic = Toggle("check_for_updates_automatically_6f92b5", "settings.updates.automatic", "", page => page.Updates?.IsAutomatic == true, _session.SetAutomaticUpdates);
        var installs = Toggle("install_updates_automatically_211197", "settings.updates.install", "", page => page.Updates?.Installs == true, _session.SetInstallsUpdates);
        check.IsEnabled = automatic.IsEnabled = installs.IsEnabled = updates.CanCheck;
        _follow += page => check.IsEnabled = automatic.IsEnabled = installs.IsEnabled = page.Updates!.CanCheck;
        Card("check_for_updates_automatically_6f92b5", null, automatic);
        Card("install_updates_automatically_211197", null, installs);

        // At the end of the tab and without a section of its own, as on the Mac.
        var privacy = new HyperlinkButton { Content = _text("privacy_notice_5c4e33"), Padding = new Thickness(0), Margin = new Thickness(4, 12, 0, 0) };
        AutomationProperties.SetAutomationId(privacy, "settings.privacy");
        privacy.Click += (_, _) => PrivacyNoticeDialog.Show(this, _text);
        _body.Children.Add(privacy);
    }

    // ----- AI agents -----

    private const string CopyId = "settings.agents.copy";

    /// <summary>
    /// The whole setup of an assistant (#985). On the Mac the button also installs the command; here it comes with BeepBar,
    /// so the button only allows, and is there while that is missing.
    /// </summary>
    private void Agents(SettingsPage page)
    {
        var intro = _look.Text(_text("an_ai_assistant_on_this_computer_can_search_your_d0e4be"), "Body", "Secondary");
        (intro.TextWrapping, intro.TextTrimming, intro.Margin) = (TextWrapping.Wrap, TextTrimming.None, new Thickness(4, 4, 4, 8));
        _body.Children.Add(intro);

        var setup = new Button { Content = _text("set_up_for_agents_36db3c"), Style = (Style)Application.Current.Resources["AccentButtonStyle"], Margin = new Thickness(0, 0, 0, 8) };
        AutomationProperties.SetAutomationId(setup, "settings.agents.setup");
        setup.Click += (_, _) => _session.SetAgents(true);
        _body.Children.Add(setup);

        var agents = Toggle("allow_agents_254638", "settings.agents", _text("SettingsAgentsDetail"), page => page.Agents == true, _session.SetAgents);
        Card("allow_agents_254638", _text("SettingsAgentsDetail"), agents);

        string command = page.Command is not { } found ? _text("AgentsCommandLooking")
            : found.Path is { } path ? string.Format(CultureInfo.CurrentCulture, _text("AgentsCommandReady"), path) : _text("AgentsCommandMissing");
        Card("SettingsCommandLine", command, null);

        var copy = Button(page.Copied ? "copied_d62f51" : "copy_instructions_for_your_assistant_8f14bf", CopyId, _session.CopyInstructions);
        (copy.IsEnabled, copy.Margin) = (page.Command?.Path is not null, new Thickness(0, 8, 0, 8));
        _body.Children.Add(copy);

        var choose = Button("change_1a6c2e", "settings.agents.folder.choose", _session.ChooseDownloads);
        var folder = Card("agent_download_folder_0e598f", page.Downloads ?? "", choose, live: page => page.Downloads ?? "");

        Offer(page);
        _follow += Offer;

        void Offer(SettingsPage page)
        {
            agents.IsEnabled = page.Agents is not null;
            // The keyboard does not stay on a button that goes away.
            if (page.Agents == true && setup.FocusState != FocusState.Unfocused) agents.Focus(setup.FocusState);
            setup.IsEnabled = page.Agents is not null;
            setup.Visibility = page.Agents == true ? Visibility.Collapsed : Visibility.Visible;
            choose.IsEnabled = page.Downloads is not null;
            AutomationProperties.SetHelpText(choose, $"{_text("agent_download_folder_0e598f")}. {page.DownloadsPath}");
            ToolTipService.SetToolTip(folder, page.DownloadsPath);
        }
    }

    // ----- Appearance -----

    /// <summary>Closed, as on the board: its rows are made the first time it opens.</summary>
    private Expander Colours()
    {
        var reset = Button("reset_to_the_palette_s_colours_29f373", "settings.colours.reset", _session.ResetColours);
        var detail = _look.Text(_text("SettingsColoursDetail"), "Caption", "Secondary");
        detail.TextWrapping = TextWrapping.Wrap;
        var expander = new Expander
        {
            Header = Look.Row(16, null, new StackPanel { Margin = new Thickness(3, 10, 0, 10), Children = { _look.Text(_text("course_colours_b538cd"), "BodyStrong"), detail } }, reset),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch, IsExpanded = _coloursOpen, Margin = new Thickness(0, 16, 0, 0),
        };
        AutomationProperties.SetName(expander, _text("course_colours_b538cd"));
        AutomationProperties.SetAutomationId(expander, "settings.colours");
        var dots = new Dictionary<long, (Button Button, Border Dot)>();
        if (_coloursOpen) Fill();
        expander.Expanding += (_, _) => { _coloursOpen = true; if (expander.Content is null) Fill(); };
        expander.Collapsed += (_, _) => _coloursOpen = false;
        Offer(_shown!);
        _follow += Offer;
        return expander;

        void Offer(SettingsPage page)
        {
            reset.IsEnabled = page.Colours is { Count: > 0 };
            foreach (var course in page.Colours ?? new([])) if (dots.TryGetValue(course.Id, out var shown)) Paint(course, shown.Button, shown.Dot);
        }

        void Paint(SettingsCourse course, Button button, Border dot)
        {
            dot.Background = _look.Cover(course.Hue);
            AutomationProperties.SetName(button, HuePicker.Says(_text, course.ShortName, course.Hue));
        }

        void Fill()
        {
            if (_shown?.Colours is not { Count: > 0 } courses)
            {
                expander.Content = _look.Text(_text("synced_courses_appear_here_bb5b91"), "Body", "Secondary");
                return;
            }
            var grid = new Grid { ColumnSpacing = 12, RowSpacing = 4, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition() } };
            for (int i = 0; i < courses.Count; i++)
            {
                var course = courses[i];
                var dot = Look.Dot(22, _look.Cover(course.Hue));
                var name = _look.Text(course.Name, "Caption", "Secondary");
                name.TextTrimming = TextTrimming.CharacterEllipsis;
                var button = _look.Plain(Look.Row(12, dot, new StackPanel { Children = { _look.Text(course.ShortName, "BodyStrong"), name } }, null), "", $"settings.colours.course[{i}]", () => { });
                var menu = new MenuFlyout();
                menu.Opening += (_, _) =>
                {
                    menu.Items.Clear();
                    if (_shown?.Colours?.FirstOrDefault(each => each.Id == course.Id) is not { } now) return;
                    var picker = new HuePicker(_look, _text, now.ShortName, now.Hue);
                    AutomationProperties.SetAutomationId(picker, "settings.colours.picker");
                    picker.Click += (_, _) => _session.SetColour(course.Id, picker.Hue);
                    menu.Items.Add(picker);
                };
                button.Flyout = menu;
                (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
                Paint(course, button, dot);
                dots[course.Id] = (button, dot);
                if (i % 2 == 0) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                Grid.SetColumn(button, i % 2);
                Grid.SetRow(button, i / 2);
                grid.Children.Add(button);
            }
            expander.Content = grid;
        }
    }

    private void Appearance(SettingsPage page)
    {
        if (_palettes.Count == 0) foreach (var palette in Enum.GetValues<Palette>()) if (palette != Palette.Custom) _palettes[palette] = new Look.Swatches(palette);
        if (page.Options.Custom is { } own && own != _own) (_own, _palettes[Palette.Custom]) = (own, new Look.Swatches(Palette.Custom, own));
        var themes = Tiles("theme_11ef4f", "settings.theme", page => (int)page.Options.Theme, index => _session.SetTheme((ShellTheme)index), Enum.GetValues<ShellTheme>().Select(theme =>
        {
            string name = _text(theme switch { ShellTheme.Light => "light_ed9da6", ShellTheme.Dark => "dark_3854a6", _ => "automatic_0d46e3" });
            var label = _look.Text(name, "Body");
            label.HorizontalAlignment = HorizontalAlignment.Center;
            return (name, (FrameworkElement)new StackPanel { Width = 106, Spacing = 4, Children = { Picture(_palettes[page.Options.Palette], theme, 106, 60), label } });
        }), framed: true);
        var card = Card("theme_11ef4f", _text("SettingsThemeDetail"), themes);
        (card.Margin, card.Padding) = (new Thickness(0, -4, 0, 0), new Thickness(Look.PaneInset, 12, Look.PaneInset, 3)); // the list of the themes has a margin of its own below

        Title("palette_d22892");
        _body.Children.Add(Tiles("palette_d22892", "settings.palette", page => (int)page.Options.Palette, index => _session.SetPalette((Palette)index), _palettes.Select(entry =>
        {
            // The names are the same in every language, but for one.
            string name = entry.Key == Palette.Custom ? page.Options.Custom!.Name : entry.Key == Palette.Classica ? _text("classic_c4f52c") : entry.Key.ToString(), detail = _text(entry.Key == Palette.Custom ? "custom_f460a6" : entry.Key == Palette.Carta ? "warm_ivory_and_terracotta_9aaf1b" : $"SettingsPalette{entry.Key}");
            var title = Look.Line(8, _look.Text(name, "BodyStrong"), entry.Key == default ? _look.Text(_text("SettingsPaletteDefault"), "Caption", "Secondary") : null);
            var words = new StackPanel { Spacing = 2, Margin = new Thickness(4, 6, 4, 4), Children = { title, _look.Text(detail, "Caption", "Secondary") } };
            return ($"{name}, {detail}", (FrameworkElement)new StackPanel { Width = PictureWidth, Children = { Picture(entry.Value, ShellTheme.System, PictureWidth, PictureHeight), words } });
        }), page.Options.Custom is null ? NewPalette() : null, EditOwn));
        if (page.Options.Custom is not null) Card("custom_f460a6", _text("PaletteCustomDetail"), Button("edit_3d4a15", "settings.palette.edit", EditOwn)).Margin = new Thickness(0, 12, 0, 0);
        _body.Children.Add(Colours());
        var note = _look.Text(_text("blue_is_reserved_for_new_status_colours_always_c_083876"), "Caption", "Secondary");
        (note.TextWrapping, note.Margin) = (TextWrapping.Wrap, new Thickness(0, 14, 0, 0));
        _body.Children.Add(note);
    }

    private void EditOwn() => Edit(_shown!.Options.Custom ?? Look.Maker.Start(_shown.Options.Palette, _text("PaletteName")));

    /// <summary>The place of a palette of one's own, among the others until there is one.</summary>
    private GridViewItem NewPalette()
    {
        var create = _look.Text(_text("create_yours_05cb1d"), "Body");
        var ground = new Grid
        {
            Width = PictureWidth, Height = PictureHeight,
            Children =
            {
                new Rectangle { RadiusX = 4, RadiusY = 4, Fill = _look.Brush("Fill"), Stroke = _look.Brush("Tertiary"), StrokeThickness = 1, StrokeDashArray = [4, 3] },
                new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Children = { Look.Icon("\uE710", 16, _look.Brush("Label")), create } },
            },
        };
        var words = new StackPanel { Spacing = 2, Margin = new Thickness(4, 6, 4, 4), Children = { _look.Text(_text("custom_f460a6"), "BodyStrong"), _look.Text(_text("PaletteCustomDetail"), "Caption", "Secondary") } };
        var item = new GridViewItem { Content = new StackPanel { Width = PictureWidth, Children = { ground, words } } };
        AutomationProperties.SetName(item, $"{create.Text}, {_text("PaletteCustomDetail")}");
        AutomationProperties.SetAutomationId(item, "settings.palette.edit");
        return item;
    }

    /// <summary>Opens the editor in place of the page.</summary>
    internal PaletteEditor Edit(CustomPalette start, string? focused = null)
    {
        Content = _editor = new PaletteEditor(start, Look.Of(this), _text, saved =>
        {
            Close();
            if (saved is not null) _session.SaveCustom(saved);
            UpdateLayout();
            Look.Below(_body).OfType<Control>().FirstOrDefault(control => AutomationProperties.GetAutomationId(control) == "settings.palette.edit")?.Focus(FocusState.Programmatic);
        }, focused is { Length: > 0 } ? focused : "palette.name");
        return _editor;
    }

    private void Close()
    {
        (_editor, Content) = (null, _page);
    }

    /// <summary>The window in small. With the theme of Windows its lower right half is dark.</summary>
    private static Border Picture(Look.Swatches palette, ShellTheme theme, double width, double height)
    {
        var canvas = new Canvas { Width = width, Height = height };
        double side = width * .24, top = height * .16, bar = Math.Max(2, height * .03);
        Window(theme == ShellTheme.Dark ? palette.Dark : palette.Light);
        if (theme == ShellTheme.System)
        {
            // Only the page shows on this side: the navigation stays in the light half.
            Fill(palette.Dark.Layer, new(width, 0), new(width, height), new(0, height));
            for (int i = 0; i < 2; i++) Row(palette.Dark, i, inDark: true);
            Box(palette.Dark.Accent, width * .7, height * .74, width * .22, height * .1);
        }
        return new Border { Child = canvas, Width = width, Height = height, CornerRadius = Look.SmallRadius, Background = (theme == ShellTheme.Dark ? palette.Dark : palette.Light).Mica };

        void Window(Look.Swatch colors)
        {
            Fill(colors.Layer, new(side, top), new(width, top), new(width, height), new(side, height));
            for (int i = 0; i < 4; i++)
            {
                Box(colors.Course(i), width * .04, top + height * (.14 + .14 * i), bar * 1.6, bar * 1.6);
                Box(colors.Line, width * .09, top + height * (.15 + .14 * i), side * .5, bar);
            }
            Box(colors.Label, side + width * .05, top + height * .1, width * .16, bar * 1.4);
            for (int i = 0; i < 2; i++) Row(colors, i, inDark: false);
            if (theme != ShellTheme.System) Box(colors.Accent, width * .7, height * .74, width * .22, height * .1);
        }

        // A course: its ground, its square, its name and what is new. The dark half has what is left of it, from the diagonal on.
        void Row(Look.Swatch colors, int i, bool inDark)
        {
            double left = side + width * .05, right = width * .92, y = top + height * (.22 + .15 * i), high = height * .11;
            var ground = new SolidColorBrush(((SolidColorBrush)colors.Course(1 - i)).Color) { Opacity = .16 };
            double From(double at) => inDark ? Math.Max(left, width * (1 - at / height)) : left;
            Fill(ground, new(From(y), y), new(right, y), new(right, y + high), new(From(y + high), y + high));
            if (inDark || theme != ShellTheme.System) Box(colors.Course(1 - i), right - width * .13, y + high / 2 - bar / 2, width * .1, bar);
            if (inDark) return;
            Box(colors.Course(1 - i), left + width * .02, y + high / 2 - bar * .8, bar * 1.6, bar * 1.6);
            Box(colors.Line, left + width * .06, y + high / 2 - bar / 2, width * (.22 - .05 * i), bar);
        }

        void Box(Brush brush, double x, double y, double w, double h)
        {
            var box = new Rectangle { Width = w, Height = h, RadiusX = h / 2, RadiusY = h / 2, Fill = brush };
            Canvas.SetLeft(box, x);
            Canvas.SetTop(box, y);
            canvas.Children.Add(box);
        }

        void Fill(Brush brush, params Point[] corners)
        {
            var points = new PointCollection();
            foreach (var corner in corners) points.Add(corner);
            canvas.Children.Add(new Polygon { Points = points, Fill = brush });
        }
    }

    /// <summary>Pictures to choose one from. The last may be one that opens something instead.</summary>
    private GridView Tiles(string name, string id, Func<SettingsPage, int> chosen, Action<int> choose, IEnumerable<(string Name, FrameworkElement Content)> tiles, GridViewItem? last = null, Action? open = null, bool framed = false)
    {
        var grid = new GridView { SelectionMode = ListViewSelectionMode.Single, IsMultiSelectCheckBoxEnabled = false, ItemContainerTransitions = null, Margin = framed ? new Thickness(0, 0, -18, 0) : new Thickness(-4, 0, 0, -12) };
        ScrollViewer.SetVerticalScrollMode(grid, ScrollMode.Disabled); // the page scrolls
        // Framed: the frame of the chosen one is round its picture and not round its name as well, as that of the control is.
        if (framed)
            foreach (string part in new[] { "BackgroundSelected", "BackgroundSelectedPointerOver", "BackgroundSelectedPressed", "BackgroundPointerOver", "BackgroundPressed", "SelectedBorderBrush", "SelectedPointerOverBorderBrush", "SelectedPressedBorderBrush", "SelectedInnerBorderBrush", "PointerOverBorderBrush" })
                grid.Resources[$"GridViewItem{part}"] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        var marks = new List<FrameworkElement>();
        foreach (var (label, content) in tiles)
        {
            // The mark of the chosen one, on its picture.
            var mark = Look.Dot(18, _look.Brush("Accent"), Look.Check(9, _look.Brush("OnAccent")));
            (mark.HorizontalAlignment, mark.VerticalAlignment, mark.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new Thickness(0, 4, 4, 0));
            FrameworkElement chosenMark = !framed ? mark : new Grid
            {
                Height = 64, Margin = new Thickness(-2), VerticalAlignment = VerticalAlignment.Top,
                Children = { new Border { BorderBrush = _look.Brush("Accent"), BorderThickness = new Thickness(2), CornerRadius = Look.Radius }, mark },
            };
            marks.Add(chosenMark);
            var item = new GridViewItem { Content = new Grid { Children = { content, chosenMark } } };
            AutomationProperties.SetName(item, label);
            AutomationProperties.SetAutomationId(item, $"{id}[{grid.Items.Count}]");
            grid.Items.Add(item);
        }
        if (last is not null)
        {
            grid.Items.Add(last);
            grid.SingleSelectionFollowsFocus = false; // or the arrows would open it on their way
        }
        foreach (var item in grid.Items.Cast<GridViewItem>()) (item.Padding, item.Margin, item.Background, item.CornerRadius) = framed
            ? (new Thickness(2), new Thickness(0, 0, 14, 0), new SolidColorBrush(Microsoft.UI.Colors.Transparent), Look.Radius)
            : (new Thickness(6), new Thickness(4, 0, 8, 12), _look.Brush("Surface"), Look.Radius);
        AutomationProperties.SetName(grid, _text(name));
        AutomationProperties.SetAutomationId(grid, id);
        grid.SelectedIndex = chosen(_shown!);
        Mark();
        grid.SelectionChanged += (_, _) =>
        {
            // Ctrl and a click take the selection away, and one of them is always in use.
            if (grid.SelectedIndex < 0) grid.SelectedIndex = chosen(_shown!);
            else if (last is not null && ReferenceEquals(grid.SelectedItem, last))
            {
                grid.SelectedIndex = chosen(_shown!);
                open!();
            }
            else if (grid.SelectedIndex != chosen(_shown!)) choose(grid.SelectedIndex);
            Mark();
        };
        _follow += page => grid.SelectedIndex = chosen(page);
        return grid;

        void Mark()
        {
            for (int i = 0; i < marks.Count; i++) marks[i].Visibility = i == grid.SelectedIndex ? Visibility.Visible : Visibility.Collapsed;
        }
    }

    // ----- Parts -----

    private void Title(string? key, string? name = null)
    {
        var title = _look.Text(name ?? _text(key!), "BodyStrongLarge");
        title.Margin = new Thickness(0, _body.Children.Count == 0 ? 8 : 24, 0, 8);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        _body.Children.Add(title);
    }

    private Border Card(string? key, string? detail, FrameworkElement? control, string? name = null, FrameworkElement? leading = null, FrameworkElement? dot = null, Func<SettingsPage, string>? live = null, bool wraps = false)
    {
        var title = _look.Text(name ?? _text(key!), "BodyStrong");
        if (wraps) title.TextWrapping = TextWrapping.Wrap;
        var words = new StackPanel { Children = { title } };
        if (detail is not null)
        {
            var text = _look.Text(detail, "Caption", "Secondary");
            text.TextWrapping = TextWrapping.Wrap;
            if (live is not null) _follow += page => text.Text = live(page);
            words.Children.Add(dot is null ? text : Look.Row(8, dot, text, null));
        }
        var card = new Border
        {
            Child = Look.Row(16, leading, words, control), MinHeight = RowHeight, Padding = new Thickness(Look.PaneInset, 10, Look.PaneInset, 10), CornerRadius = Look.SmallRadius,
            Background = _look.Card, BorderBrush = _look.Edge(), BorderThickness = new Thickness(1), BackgroundSizing = BackgroundSizing.OuterBorderEdge,
        };
        AutomationProperties.SetAutomationId(card, $"settings.row[{_rows++}]");
        _body.Children.Add(card);
        return card;
    }

    private Button Button(string key, string id, Action click)
    {
        var button = new Button { Content = _text(key) };
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => click();
        return button;
    }

    private ToggleSwitch Toggle(string name, string id, string detail, Func<SettingsPage, bool> isOn, Action<bool> set)
    {
        var toggle = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0, Margin = new Thickness(0, 0, -12, 0), /* the control keeps 12 for its words */ IsOn = isOn(_shown!) };
        AutomationProperties.SetName(toggle, _text(name));
        AutomationProperties.SetAutomationId(toggle, id);
        AutomationProperties.SetHelpText(toggle, detail);
        toggle.Toggled += (_, _) => { if (toggle.IsOn != isOn(_shown!)) set(toggle.IsOn); };
        _follow += page => toggle.IsOn = isOn(page);
        return toggle;
    }

    private SelectorBar Choice(string name, string id, Func<SettingsPage, int> chosen, Action<int> choose, params string[] keys)
    {
        var bar = Look.Segments();
        _look.Color(bar);
        foreach (string key in keys) bar.Items.Add(Look.Segment(_text(key)));
        AutomationProperties.SetName(bar, _text(name));
        AutomationProperties.SetAutomationId(bar, id);
        bar.SelectedItem = bar.Items[chosen(_shown!)];
        bar.SelectionChanged += (_, _) => { if (bar.Items.IndexOf(bar.SelectedItem) is >= 0 and var index && index != chosen(_shown!)) choose(index); };
        _follow += page => bar.SelectedItem = bar.Items[chosen(page)];
        return bar;
    }
}
