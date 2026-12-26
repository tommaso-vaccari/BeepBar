using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace BeepBar.App;

/// <summary>The first run (#480): one step at a time in a small window.</summary>
internal sealed partial class OnboardingView : UserControl
{
    public const double Wide = 680, High = 600;
    private const double BarHeight = 40, RowHeight = 70, ButtonHeight = 32, LogoSize = 140, SmallLogoSize = 96, FolderSize = 72, BadgeSize = 24, Slide = 24;

    private readonly OnboardingSession _session;
    private readonly Func<string, string> _text;
    private readonly TitleBar _bar;
    private readonly HyperlinkButton _guide = new() { Height = ButtonHeight, Padding = new Thickness(8, 0, 8, 0) };
    private readonly HyperlinkButton _privacy = new() { Height = ButtonHeight, Padding = new Thickness(8, 0, 8, 0), Visibility = Visibility.Collapsed };
    private readonly SelectorBar _language = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel _body = new() { Spacing = 14 };
    private readonly ScrollViewer _scroll;
    private readonly Border _footer = new() { BorderThickness = new Thickness(0, 1, 0, 0) };
    private Look _look;
    private OnboardingPage? _shown;
    private Button? _next;
    private SitePicker? _sites;
    /// <summary>The choice that has the list below it.</summary>
    private (RadioButton Radio, TextBlock Detail)? _others;

    /// <summary>For a capture, which would catch a step on its way in.</summary>
    internal bool Slides { get; set; } = true;
    internal int Step => _shown?.Step ?? 1;
    internal void Reopen() => _session.Open(Draw);

    public OnboardingView(OnboardingSession session, Func<string, string> text)
    {
        (_session, _text, _look) = (session, text, Look.Of(this));
        AutomationProperties.SetAutomationId(this, "onboarding");
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;

        AutomationProperties.SetAutomationId(_guide, "onboarding.guide");
        _guide.Click += (_, _) => ShowGuide();
        AutomationProperties.SetAutomationId(_privacy, "onboarding.privacy");
        _privacy.Click += (_, _) => PrivacyNoticeDialog.Show(this, _text);
        // Beside the guide, in the order of the Mac.
        // Tighter than by default, or the title bar cuts the mark under the chosen one.
        var tight = new Thickness(10, 4, 10, 1);
        _language.Items.Add(new SelectorBarItem { Tag = SettingsLanguage.En, Padding = tight });
        _language.Items.Add(new SelectorBarItem { Tag = SettingsLanguage.It, Padding = tight });
        AutomationProperties.SetAutomationId(_language, "onboarding.language");
        _language.SelectionChanged += (_, _) => { if (_language.SelectedItem?.Tag is SettingsLanguage chosen && !_session.SetLanguage(chosen)) SelectLanguage(); };
        _bar = new TitleBar { Title = "BeepBar", Height = BarHeight, IconSource = new ImageIconSource { ImageSource = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/BeepBar.ico")) }, RightHeader = Look.Line(8, _privacy, _guide, _language) };
        // As in ShellView.xaml.
        foreach (var (key, value) in new (string, object)[] { ("TitleBarCompactHeight", BarHeight), ("TitleBarExpandedHeight", BarHeight), ("TitleBarMinDragRegionWidth", 0d), ("TitleBarLeftHeaderPaddingWidth", 16d), ("TitleBarIconMaxWidth", 18d), ("TitleBarIconMaxHeight", 18d), ("TitleBarIconMargin", new Thickness(0, 0, 8, 0)) })
            _bar.Resources[key] = value;
        AutomationProperties.SetAutomationId(_bar, "onboarding.titlebar");

        _scroll = new ScrollViewer { Content = _body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        AutomationProperties.SetAutomationId(_scroll, "onboarding.body");
        AutomationProperties.SetAutomationId(_footer, "onboarding.footer");
        Grid.SetRow(_scroll, 1);
        Grid.SetRow(_footer, 2);
        Content = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } }, Children = { _bar, _scroll, _footer } };

        // Enter goes on from anywhere but a control with its own use for it. The last step needs its button, as on the Mac.
        var enter = new KeyboardAccelerator { Key = VirtualKey.Enter };
        enter.Invoked += (_, e) =>
        {
            if (_shown is not { Step: < OnboardingPage.Steps } || FocusManager.GetFocusedElement(XamlRoot) is Button or HyperlinkButton or ComboBox or ComboBoxItem or ItemContainer) return; // ItemContainer: the language
            e.Handled = true;
            _session.Next();
        };
        KeyboardAccelerators.Add(enter);
        SizeChanged += (_, e) => Fit(e.NewSize.Width);
        ActualThemeChanged += (_, _) => { if (_shown is { } page) Draw(page); };
        Loading += (_, _) => { if (_shown is null) session.Open(Draw); };
    }

    /// <summary>Gives the window its title bar.</summary>
    public void Attach(Window window) => ShellView.Attach(window, this, _bar);

    private void Draw(OnboardingPage page)
    {
        if (Follow(page)) return;
        int before = _shown?.Step ?? page.Step;
        string? problem = Problem(page), old = _shown is { } was ? Problem(was) : null;
        bool isNews = _shown is { } last && (problem, page.Folder, page.AccountDetail) != (Problem(last), last.Folder, last.AccountDetail) && page.Step == last.Step && page.Step > 1;
        // The control in use is made again: the keyboard stays on it.
        var focused = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as Control;
        bool isNext = focused is not null && focused == _next;
        string? id = focused is not null && Look.Below(this).Contains(focused) ? AutomationProperties.GetAutomationId(focused) : null;
        var state = focused?.FocusState ?? FocusState.Unfocused;
        (_shown, _look) = (page, Look.Of(this));

        // The title bar is not made again: only its words and the choice change.
        _guide.Content = _text("how_it_works_5db941");
        _privacy.Content = _text("privacy_notice_5c4e33");
        _privacy.Visibility = page.Step == OnboardingPage.Steps ? Visibility.Visible : Visibility.Collapsed; // before signing in, as on the Mac
        AutomationProperties.SetName(_language, _text("lingua_language_cc91af"));
        ((SelectorBarItem)_language.Items[0]).Text = _text("en_8c4e02");
        ((SelectorBarItem)_language.Items[1]).Text = _text("it_783ee5");
        SelectLanguage();

        // The new step comes in from the side it is on. Windows leaves it out when animations are off.
        _body.ChildrenTransitions = before == page.Step || !Slides ? null : [new EntranceThemeTransition { FromHorizontalOffset = page.Step > before ? Slide : -Slide, FromVerticalOffset = 0, IsStaggeringEnabled = true }];
        _body.Children.Clear();
        _body.Children.Add(Picture(page.Step, page is { Step: 1, Site.IsPolimi: false } ? SmallLogoSize : LogoSize));
        var title = Centred(_text(page.Step switch { 1 => "welcome_to_beepbar_60ff38", 2 => "where_should_materials_go_3e2c89", _ => "connect_your_account_234e51" }), "HeroTitle");
        AutomationProperties.SetAutomationId(title, "onboarding.title");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        var message = Centred(_text(page.Step switch
        {
            1 => "OnboardingWelcomeWindows",
            2 => "a_folder_for_each_course_updated_automatically_u_c361a7",
            _ => page.Site?.IsPolimi == true ? "OnboardingPolimiAccountWindows" : "OnboardingMoodleAccountWindows",
        }), "Body", "Secondary");
        message.MaxWidth = 420;
        _body.Children.Add(title);
        _body.Children.Add(message);
        var choices = new StackPanel { Spacing = 8 };
        if (page.Step == 1) Universities(choices, page);
        else if (page.Step == 2) Folder(choices, page);
        else Account(choices, page);
        if (problem is not null)
        {
            var words = _look.Text(problem, "Caption", "WarnInk");
            words.TextWrapping = TextWrapping.Wrap;
            AutomationProperties.SetAutomationId(words, "onboarding.problem");
            choices.Children.Add(words);
        }
        if (page.Step > 1 && page.Confirm is { } confirm)
        {
            var use = new Button { Content = confirm, Height = ButtonHeight };
            AutomationProperties.SetAutomationId(use, "onboarding.folder.confirm");
            AutomationProperties.SetHelpText(use, problem ?? "");
            use.Click += (_, _) => _session.ConfirmFolder();
            choices.Children.Add(use);
        }
        _body.Children.Add(choices);
        Footer(page);
        Fit(ActualWidth);

        if (before != page.Step)
        {
            _scroll.ChangeView(null, 0, null, disableAnimation: true);
            Say($"{title.Text}. {message.Text}");
        }
        else if (isNews) Say(problem is not null && problem != old ? problem : page.Step == 2 ? page.Folder ?? "" : page.AccountDetail);
        if (string.IsNullOrEmpty(id)) return;
        UpdateLayout();
        var controls = Look.Below(this).OfType<Control>().Where(control => control.IsEnabled && control.IsTabStop).ToLookup(AutomationProperties.GetAutomationId);
        // A button that has done its work goes away, and so does «Back» on the first step.
        // The button that goes on is the first of the footer on one step and the second on the others.
        var next = (isNext ? [] : controls[id]).Concat([_next!]).Concat(controls["onboarding.folder.choose"]).Concat(controls["onboarding.guide"]).First(control => control.IsEnabled);
        next.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);
    }

    private void SelectLanguage()
    {
        _language.IsEnabled = _shown?.Language is not null;
        _language.SelectedItem = _language.Items.FirstOrDefault(item => Equals(item.Tag, _shown?.Language));
    }

    private static string? Problem(OnboardingPage page) => page.Step switch { 1 => null, 2 => page.FolderProblem, _ => page.AccountProblem ?? page.FolderProblem };

    private void Say(string words) => (FrameworkElementAutomationPeer.FromElement(this) ?? FrameworkElementAutomationPeer.CreatePeerForElement(this))
        ?.RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, words, "onboarding");

    /// <param name="logo">Smaller above the lists of the universities, which would end below the window.</param>
    private FrameworkElement Picture(int step, double logo)
    {
        if (step == 2)
        {
            var folder = FolderIcon(FolderSize);
            (folder.Margin, folder.HorizontalAlignment) = (new Thickness(0, 12, 0, 0), HorizontalAlignment.Center);
            return folder;
        }
        // The picture has room for its shadow around the logo.
        var picture = new Image { Source = new BitmapImage(new Uri("ms-appx:///Assets/AppIcon/Tiles/OnboardingHero.png")), Width = logo, Height = logo, Margin = new Thickness(0, -22 * logo / LogoSize, 0, -37 * logo / LogoSize), HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetAccessibilityView(picture, AccessibilityView.Raw);
        return picture;
    }

    private FontIcon FolderIcon(double size)
    {
        var gold = _look.Brush("Warn").Color;
        return Look.Icon("\uE8D5", size, Look.Gradient(new(0, 0), new(0, 1), (0, Look.Mix(gold, _look.OnFill.Color, .3)), (1, gold))); // FolderFill
    }

    private TextBlock Centred(string text, string style, string ink = "Label")
    {
        var block = _look.Text(text, style, ink);
        (block.TextAlignment, block.HorizontalAlignment, block.TextWrapping) = (TextAlignment.Center, HorizontalAlignment.Center, TextWrapping.Wrap);
        return block;
    }

    // ----- The three steps -----

    private void Universities(StackPanel choices, OnboardingPage page)
    {
        var universities = _session.Universities;
        bool isPolimi = page.Site?.IsPolimi == true, isOther = page.Site is not null && !isPolimi;
        University(0, "politecnico_di_milano_dc14ad", "webeep_plus_recorded_lectures_e304f9", isPolimi, universities.FirstOrDefault());
        // The first one, until the user chooses another below.
        _others = University(1, "another_university_with_moodle_698081", OthersDetail(page.Site), isOther, universities.Skip(1).FirstOrDefault());
        if (!isOther) return;
        _sites = new SitePicker(_text, [.. universities.Skip(1)], "onboarding", true, Choose);
        _sites.Show(page.Site, page.CanChooseSite);
        choices.Children.Add(_sites);

        bool Choose(string site) => _session.ChooseSite(site);

        (RadioButton, TextBlock) University(int index, string name, string detail, bool isChosen, MoodleUniversity? university)
        {
            var (words, about) = Words(_text(name), _text(detail));
            words.Margin = new Thickness(12, 0, 0, 0);
            var radio = new RadioButton { Content = words, IsChecked = isChosen, IsEnabled = page.CanChooseSite && university is not null, GroupName = "onboarding.university", MinWidth = 0, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(0) };
            AutomationProperties.SetName(radio, _text(name));
            AutomationProperties.SetHelpText(radio, _text(detail));
            AutomationProperties.SetAutomationId(radio, $"onboarding.university[{index}]");
            // A refusal puts the choice back where it was.
            radio.Checked += (_, _) => { if (!isChosen && !Choose(university!.Sites[0].Id) && _shown is { } now) Draw(now); };
            choices.Children.Add(Card(radio, index, isChosen));
            return (radio, about);
        }
    }

    private static string OthersDetail(MoodleSite? site) =>
        site?.University.Id == "unipd" ? "universita_di_padova_choose_your_moodle_area_433bdd" : "choose_your_university_from_the_list_9b54db";

    /// <summary>From one entry of the list to another only the words around it change: see <see cref="SitePicker"/>.</summary>
    private bool Follow(OnboardingPage page)
    {
        if (_shown is not { Step: 1, Site.IsPolimi: false } last || page.Site is not { IsPolimi: false } site || site == last.Site || page != last with { Site = site } || _others is not { } others) return false;
        _shown = page;
        others.Detail.Text = _text(OthersDetail(site));
        AutomationProperties.SetHelpText(others.Radio, others.Detail.Text);
        _sites!.Show(site, page.CanChooseSite);
        return true;
    }

    private void Folder(StackPanel choices, OnboardingPage page)
    {
        var choose = Action(page.Folder is null ? "choose_21091c" : "change_1a6c2e", "onboarding.folder.choose", _session.ChooseFolder);
        AutomationProperties.SetHelpText(choose, page.Folder ?? "");
        choices.Children.Add(Card(Look.Row(12, FolderIcon(BadgeSize), Words(page.Folder ?? _text("choose_the_materials_folder_4ae53c"), _text("you_can_change_it_later_in_settings_2d5054")).Panel, choose), 0, page.Folder is not null));
    }

    private void Account(StackPanel choices, OnboardingPage page)
    {
        bool isPolimi = page.Site?.IsPolimi == true;
        var badge = page.IsConnected ? Look.Dot(BadgeSize, _look.Brush("Ok"), Look.Check(BadgeSize / 2, _look.OnFill))
            : Look.Dot(BadgeSize, _look.Brush("Fill"), Look.Icon("\uE77B", BadgeSize / 2, _look.Brush("Secondary")));
        string name = isPolimi ? page.Site!.Platform : string.Format(_text("sign_in_to_815ec5"), page.Site?.Name ?? "Moodle");
        Button? signIn = null;
        if (!page.IsConnected)
        {
            signIn = Action(page.IsSigningIn ? "signing_in_d218b2" : "sign_in_73736c", "onboarding.account.signIn", _session.SignIn);
            if (isPolimi && !page.IsSigningIn) signIn.Content = string.Format(_text("sign_in_to_815ec5"), page.Site!.Platform);
            signIn.IsEnabled = !page.IsSigningIn && page.Site is not null;
        }
        choices.Children.Add(Card(Look.Row(12, badge, Words(name, page.AccountDetail).Panel, signIn), 0, page.IsConnected));
        if (page.Recordings is not { } recordings) return;
        var state = recordings.IsReady ? Look.Dot(BadgeSize, _look.Brush("Ok"), Look.Check(BadgeSize / 2, _look.OnFill))
            : Look.Dot(BadgeSize, _look.Brush("Fill"), Look.Icon("\uE714", BadgeSize / 2, _look.Brush("Secondary")));
        var polimi = recordings.IsReady ? null : Action("sign_in_with_polimi_569c1c", "onboarding.recordings.signIn", _session.SignInToRecordings);
        if (polimi is not null) polimi.IsEnabled = recordings.CanSignIn;
        choices.Children.Add(Card(Look.Row(12, state, Words(_text("lecture_recordings_c74540"), recordings.Detail).Panel, polimi), 1, recordings.IsReady));
    }

    // ----- Parts -----

    private (StackPanel Panel, TextBlock Detail) Words(string title, string detail)
    {
        var (name, about) = (_look.Text(title, "BodyStrong"), _look.Text(detail, "Caption", "Secondary"));
        name.TextWrapping = about.TextWrapping = TextWrapping.Wrap;
        return (new StackPanel { Spacing = 2, Children = { name, about } }, about);
    }

    private Border Card(FrameworkElement content, int index, bool isChosen)
    {
        double edge = isChosen ? 2 : 1, side = 18 - edge;
        var card = new Border
        {
            Child = content, MinHeight = RowHeight, CornerRadius = Look.SmallRadius, Padding = new Thickness(side, 12, side, 12), BorderThickness = new Thickness(edge),
            Background = _look.Brush(isChosen ? "Selection" : "Surface"), BorderBrush = _look.Brush(isChosen ? "Accent" : "Hairline"),
        };
        AutomationProperties.SetAutomationId(card, $"onboarding.choice[{index}]");
        return card;
    }

    private Button Action(string key, string id, Action click)
    {
        var button = new Button { Content = _text(key), Height = ButtonHeight };
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => click();
        return button;
    }

    private void Footer(OnboardingPage page)
    {
        (_footer.BorderBrush, _footer.Background) = (_look.Brush("Hairline"), _look.Brush("Fill"));
        var back = page.Step == 1 ? null : Action("back_bb3730", "onboarding.button[0]", _session.Back);
        _next = Action(page.Step == OnboardingPage.Steps ? "start_using_beepbar_efc798" : "continue_41bb61", page.Step == 1 ? "onboarding.button[0]" : "onboarding.button[1]", _session.Next);
        _next.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        _next.IsEnabled = page.CanContinue;
        _footer.Child = Look.Row(12, null, _look.Text(string.Format(_text("step_of_b4d0f9"), page.Step, OnboardingPage.Steps), "Caption", "Secondary"), Look.Line(8, back, _next));
    }

    private void Fit(double width)
    {
        double side = Math.Clamp((width - 360) / 4, 16, 64), edge = width < 460 ? 12 : 24;
        _body.Padding = new Thickness(side, 12, side, 16);
        _footer.Padding = new Thickness(edge, 16, edge, 16);
    }

    private async void ShowGuide()
    {
        var words = new StackPanel { Spacing = 12 };
        foreach (string line in new[]
        {
            _text("it_never_overwrites_your_work_if_you_edit_a_file_026c34"), _text("it_checks_for_new_materials_in_the_background_as_5c80d4"), _text("OnboardingGuideTray"),
            _text("how_often_to_check_automatically_and_app_updates_577ce9"), string.Format(_text("OnboardingGuideConflict"), _shown?.Site?.Platform ?? "WeBeep"),
        }) words.Children.Add(new TextBlock { Text = line, TextWrapping = TextWrapping.Wrap });
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme, Title = _text("how_beepbar_works_a9e385"),
            Content = new ScrollViewer { Content = words }, CloseButtonText = _text("close_c35e5c"), DefaultButton = ContentDialogButton.Close,
        };
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog is open
    }
}

/// <summary>The window of the first run, in the middle of the screen.</summary>
internal sealed partial class OnboardingWindow : Window
{
    public OnboardingWindow(OnboardingView view)
    {
        Title = "BeepBar";
        Content = view;
        view.Attach(this);
        AppWindow.SetIcon("Assets/AppIcon/BeepBar.ico");
        if (AppWindow.Presenter is OverlappedPresenter presenter) presenter.IsMaximizable = false;
        MainWindow.Place(AppWindow, OnboardingView.Wide, OnboardingView.High);
    }
}
