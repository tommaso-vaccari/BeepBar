#if DEBUG
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics;
using Windows.System;
using WinRT.Interop;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private const int OnboardingWidth = 680;
    private const int OnboardingHeight = 600;
    private static readonly Uri PreviewIcon = new("ms-appx:///Assets/AppIcon/Tiles/Square44x44Logo.targetsize-16.png");
    private static readonly Uri OnboardingLogo = new("ms-appx:///Assets/AppIcon/Tiles/OnboardingHero.png");

    // Fixture IDs and labels follow MoodleSite.unipd in the shared model.
    private static readonly (string Id, string Name)[] PadovaAreas =
    [
        ("unipd-stem", "Macroarea STEM"),
        ("unipd-medicine", "Medicina e Chirurgia"),
        ("unipd-psychology", "Psicologia"),
        ("unipd-law", "Giurisprudenza"),
        ("unipd-economics", "Economia e Scienze Politiche"),
        ("unipd-humanities", "Scienze Umane"),
        ("unipd-agriculture", "Agraria e Medicina Veterinaria"),
    ];

    private sealed class OnboardingState(int startStep, bool signedIn, string documents)
    {
        internal int Step { get; private set; } = startStep;
        internal bool IsPolimi => SiteId == "polimi";
        internal string SiteId { get; private set; } = "polimi";
        internal string Folder { get; private set; } = $@"{documents}\Polimi";
        internal bool AccountLinked { get; private set; } = signedIn;
        internal bool RecordingsLinked { get; private set; }
        internal bool CanContinue => Step == 1 || (Folder.Length > 0 && (Step == 2 || AccountLinked));

        internal void ChooseSite(string site)
        {
            if (SiteId == site) return;
            SiteId = site;
            Folder = $@"{documents}\{(IsPolimi ? "Polimi" : "Unipd")}";
            AccountLinked = false;
            RecordingsLinked = false;
        }

        internal void ChooseFolder(string folder) => Folder = folder;
        internal void LinkAccount() => AccountLinked = true;
        internal void LinkRecordings() { if (IsPolimi) RecordingsLinked = true; }
        internal void Back() { if (Step > 1) Step--; }
        internal void Next() { if (Step < 3 && CanContinue) Step++; }
    }

    private Window LaunchOnboarding(int step, bool isParity, string? snapshot, SizeInt32? size, bool check)
    {
        string documents = culture.TwoLetterISOLanguageName == "it" ? "Documenti" : "Documents";
        var state = new OnboardingState(step, signedIn: isParity && step == 3, documents);
        var window = new Window
        {
            Title = S("beepbar_34eb1f"),
            ExtendsContentIntoTitleBar = true,
        };
        window.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon", "BeepBar.ico"));
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
        var artworkReady = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var artwork = new BitmapImage();
        artwork.ImageOpened += (_, _) => artworkReady.TrySetResult();
        artwork.ImageFailed += (_, args) => artworkReady.TrySetException(new InvalidOperationException(args.ErrorMessage));
        artwork.UriSource = OnboardingLogo;
        var (surface, titleBar) = BuildOnboarding(state, documents, artwork, Complete);
        window.Content = surface;
        window.SetTitleBar(titleBar);
        ConfigurePreviewChrome(window, surface, capturing: snapshot is not null);
        if (window.AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.IsMaximizable = false;
            presenter.PreferredMinimumWidth = (int)Math.Round(360 * scale);
            presenter.PreferredMinimumHeight = (int)Math.Round(300 * scale);
        }
        if (isParity)
        {
            surface.Width = OnboardingWidth;
            surface.Height = OnboardingHeight;
            surface.HorizontalAlignment = HorizontalAlignment.Left;
            surface.VerticalAlignment = VerticalAlignment.Top;
            window.AppWindow.ResizeClient(new SizeInt32((int)Math.Round(OnboardingWidth * scale), (int)Math.Round(OnboardingHeight * scale)));
        }
        else ResizeOnboardingWindow(window, size?.Width ?? OnboardingWidth, size?.Height ?? OnboardingHeight, scale);
        if (snapshot is not null)
        {
            AddCapturedCaption(surface, canMaximize: false);
            CaptureOnLoad(window, surface, snapshot, includeBounds: true, async () =>
            {
                if (step != 2) await artworkReady.Task.WaitAsync(TimeSpan.FromSeconds(5));
                if (check) await VerifyOnboarding();
            });
        }
        window.Activate();
        return window;

        void Complete()
        {
            if (snapshot is not null || !state.CanContinue || state.Step != 3) return;
            var home = Build(View.Home);
            window.Content = home;
            window.SetTitleBar(null);
            window.ExtendsContentIntoTitleBar = true;
            ConfigurePreviewChrome(window, home, capturing: false);
            WatchSystemTheme(window, home);
            if (window.AppWindow.Presenter is OverlappedPresenter homePresenter) homePresenter.IsMaximizable = true;
            ResizeOnboardingWindow(window, BoardWidth, BoardHeight, GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0);
            BindPreviewPlayback(window);
            var tray = new PreviewTrayHost(window, S, BuildTrayPanel);
            tray.Attach();
        }
    }

    private static void ResizeOnboardingWindow(Window window, double width, double height, double scale)
    {
        var work = DisplayArea.GetFromWindowId(window.AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        int w = Math.Min((int)Math.Round(width * scale), work.Width);
        int h = Math.Min((int)Math.Round(height * scale), work.Height);
        window.AppWindow.MoveAndResize(new RectInt32(work.X + (work.Width - w) / 2, work.Y + (work.Height - h) / 2, w, h));
    }

    private (Grid Root, TitleBar TitleBar) BuildOnboarding(OnboardingState state, string documents, BitmapImage artwork, Action complete)
    {
        var root = new Grid { Background = Brush("BbMicaBrush"), RequestedTheme = navigation.RequestedTheme };
        AutomationProperties.SetAutomationId(root, "onboarding");
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(40) });
        root.RowDefinitions.Add(new RowDefinition());
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Children.Add(BuildWindowTint(onboarding: true));
        var titleBar = new TitleBar
        {
            Title = S("beepbar_34eb1f"),
            IconSource = new ImageIconSource { ImageSource = new BitmapImage(PreviewIcon) },
        };
        AutomationProperties.SetAutomationId(titleBar, "onboarding.titlebar");
        root.Children.Add(titleBar);

        var body = new StackPanel { Spacing = 14, Padding = new Thickness(64, 12, 64, 16) };
        var scroll = new ScrollViewer { Content = body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        AutomationProperties.SetAutomationId(scroll, "onboarding.body");
        Grid.SetRow(scroll, 1);
        root.Children.Add(scroll);

        var stepLabel = Text(string.Empty, "BbCaptionTextStyle", secondary: true);
        var back = new Button { Content = S("back_bb3730"), Height = 32 };
        var next = new Button { Height = 32 };
        var primaryText = Text(string.Empty, "BbBodyStrongTextStyle", color: "BbOnAccentBrush");
        next.Content = primaryText;
        next.Background = Brush("BbAccentBrush");
        next.BorderThickness = new Thickness(0);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(back);
        buttons.Children.Add(next);
        var footer = new Border
        {
            Child = ResponsiveHeader(stepLabel, buttons, 350, 12),
            Padding = new Thickness(24, 16, 24, 16),
            BorderThickness = new Thickness(0, 1, 0, 0),
            BorderBrush = Brush("BbHairlineBrush"),
            Background = Brush("BbFill2Brush"),
        };
        AutomationProperties.SetAutomationId(footer, "onboarding.footer");
        Grid.SetRow(footer, 2);
        root.Children.Add(footer);
        root.SizeChanged += (_, e) => FitOnboarding(e.NewSize.Width, e.NewSize.Height);
        back.Click += (_, _) => { state.Back(); Draw(move: true); };
        next.Click += (_, _) => Advance();
        var enter = new KeyboardAccelerator { Key = VirtualKey.Enter };
        enter.Invoked += (_, e) =>
        {
            // Return advances the first two steps. Completing sign-in requires the explicit finish action.
            if (state.Step == 3 || !state.CanContinue || FocusManager.GetFocusedElement(root.XamlRoot) is Control) return;
            e.Handled = true;
            Advance();
        };
        root.KeyboardAccelerators.Add(enter);
        Draw(move: false);
        return (root, titleBar);

        void Advance()
        {
            if (!state.CanContinue) return;
            if (state.Step == 3) complete();
            else { state.Next(); Draw(move: true); }
        }

        void Draw(bool move)
        {
            body.Children.Clear();
            var (titleKey, messageKey) = state.Step switch
            {
                1 => ("welcome_to_beepbar_60ff38", "OnboardingWelcomeWindows"),
                2 => ("where_should_materials_go_3e2c89", "a_folder_for_each_course_updated_automatically_u_c361a7"),
                _ => ("connect_your_account_234e51", state.IsPolimi ? "OnboardingPolimiAccountWindows" : "OnboardingMoodleAccountWindows"),
            };
            body.Children.Add(OnboardingHero(state.Step == 2, artwork));
            var heading = Text(S(titleKey), "BbHeroTitleTextStyle");
            heading.TextAlignment = TextAlignment.Center;
            heading.TextWrapping = TextWrapping.Wrap;
            AutomationProperties.SetAutomationId(heading, "onboarding.title");
            body.Children.Add(heading);
            var message = Text(S(messageKey), "BbBodyTextStyle", secondary: true);
            message.MaxWidth = 420;
            message.TextAlignment = TextAlignment.Center;
            message.HorizontalAlignment = HorizontalAlignment.Center;
            message.TextWrapping = TextWrapping.Wrap;
            body.Children.Add(message);
            var choices = new StackPanel { Spacing = 8 };
            choices.RequestedTheme = root.RequestedTheme;
            body.Children.Add(choices);
            if (state.Step == 1) DrawSiteChoices(choices);
            else if (state.Step == 2) DrawFolder(choices);
            else DrawAccounts(choices);
            stepLabel.Text = Format("step_of_b4d0f9", state.Step, 3);
            back.Visibility = state.Step == 1 ? Visibility.Collapsed : Visibility.Visible;
            AutomationProperties.SetAutomationId(back, "onboarding.button[0]");
            AutomationProperties.SetAutomationId(next, state.Step == 1 ? "onboarding.button[0]" : "onboarding.button[1]");
            primaryText.Text = S(state.Step == 3 ? "start_using_beepbar_efc798" : "continue_41bb61");
            AutomationProperties.SetName(next, primaryText.Text);
            next.IsEnabled = state.CanContinue;
            primaryText.Foreground = Brush(state.CanContinue ? "BbOnAccentBrush" : "BbSecondaryBrush");
            next.Background = Brush(state.CanContinue ? "BbAccentBrush" : "BbFill2Brush");
            if (root.ActualWidth > 0) FitOnboarding(root.ActualWidth, root.ActualHeight);
            if (move)
            {
                scroll.ChangeView(null, 0, null, disableAnimation: true);
                (next.IsEnabled ? next : back).Focus(FocusState.Programmatic);
            }
        }

        void FitOnboarding(double width, double height)
        {
            double inset = Math.Clamp((width - 360) / 4, 16, 64);
            bool shortWindow = height < 500;
            body.Padding = new Thickness(inset, shortWindow ? 8 : 12, inset, 16);
            body.Spacing = shortWindow ? 8 : 14;
            double footerInset = width < 460 ? 12 : 24;
            double footerY = shortWindow ? 10 : 16;
            footer.Padding = new Thickness(footerInset, footerY, footerInset, footerY);
            buttons.Spacing = width < 460 ? 4 : 8;
            if (body.Children[0] is Image logo)
            {
                // The artwork includes transparent room for the shadow around the 88 DIP mark.
                logo.Width = logo.Height = shortWindow ? 84 : 140;
                logo.Margin = shortWindow ? new Thickness(0, -12, 0, -22) : new Thickness(0, -22, 0, -37);
            }
            if (body.Children[1] is TextBlock heading)
                heading.Style = (Style)Application.Current.Resources[shortWindow ? "BbDialogTitleTextStyle" : "BbHeroTitleTextStyle"];
        }

        void DrawSiteChoices(StackPanel choices)
        {
            choices.Children.Add(SiteChoice(0, S("politecnico_di_milano_dc14ad"), S("webeep_plus_recorded_lectures_e304f9"), state.IsPolimi, "polimi"));
            choices.Children.Add(SiteChoice(1, S("another_university_with_moodle_698081"), S("universita_di_padova_choose_your_moodle_area_433bdd"),
                !state.IsPolimi, PadovaAreas[0].Id));
            if (state.IsPolimi) return;
            var areas = new ComboBox { Header = S("moodle_area_ecd1cf"), HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var (id, name) in PadovaAreas)
                areas.Items.Add(new ComboBoxItem { Content = name, Tag = id });
            areas.SelectedItem = areas.Items.OfType<ComboBoxItem>().First(item => Equals(item.Tag, state.SiteId));
            areas.SelectionChanged += (_, _) => { if (areas.SelectedItem is ComboBoxItem { Tag: string id }) state.ChooseSite(id); };
            choices.Children.Add(areas);
        }

        Border SiteChoice(int index, string title, string subtitle, bool selected, string site)
        {
            var labels = OnboardingLabels(title, subtitle);
            labels.Margin = new Thickness(12, 0, 0, 0);
            var row = new RadioButton
            {
                Content = labels, IsChecked = selected, GroupName = "OnboardingSite",
                HorizontalAlignment = HorizontalAlignment.Stretch, MinWidth = 0, Padding = new Thickness(0),
            };
            AutomationProperties.SetName(row, title);
            row.Click += (_, _) =>
            {
                if (selected) return;
                state.ChooseSite(site);
                Draw(move: false);
                var group = body.Children.OfType<StackPanel>().Last();
                if (((Border)group.Children[index]).Child is RadioButton replacement) replacement.Focus(FocusState.Programmatic);
            };
            return OnboardingCard(row, index, selected);
        }

        void DrawFolder(StackPanel choices)
        {
            var change = new Button { Content = S("change_1a6c2e"), Height = 32 };
            change.Click += async (_, _) =>
            {
                var options = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
                string path = $@"{documents}\{(state.IsPolimi ? "Polimi" : "Unipd")}";
                options.Items.Add(path);
                options.Items.Add($@"{documents}\BeepBar");
                options.SelectedItem = state.Folder;
                var content = new StackPanel { Spacing = 12 };
                content.Children.Add(Text(S("OnboardingPreviewFolderNote"), "BbBodyTextStyle"));
                content.Children.Add(options);
                var dialog = new ContentDialog
                {
                    XamlRoot = root.XamlRoot, Title = S("choose_the_materials_folder_4ae53c"), Content = content,
                    PrimaryButtonText = S("choose_b34480"), CloseButtonText = S("close_c35e5c"), DefaultButton = ContentDialogButton.Primary,
                };
                if (await dialog.ShowAsync() == ContentDialogResult.Primary && options.SelectedItem is string folder)
                {
                    state.ChooseFolder(folder);
                    Draw(move: false);
                }
            };
            var row = OnboardingActionRow(OnboardingFolderIcon(24, 20),
                state.Folder, S("you_can_change_it_later_in_settings_2d5054"), change);
            choices.Children.Add(OnboardingCard(row, 0, selected: true));
        }

        void DrawAccounts(StackPanel choices)
        {
            string platform = state.IsPolimi ? "WeBeep" : PadovaAreas.First(area => area.Id == state.SiteId).Name;
            string displayedAccount = fixture.AccountName ?? S("preview_5419f1");
            var signIn = new Button { Content = $"{S("sign_in_30c4f4")} · {S("preview_5419f1")}", Height = 32 };
            AutomationProperties.SetAutomationId(signIn, "onboarding.account.signIn");
            signIn.Click += async (_, _) =>
            {
                if (!await ConfirmDemoConnection(S("OnboardingPreviewAccount"))) return;
                state.LinkAccount();
                Draw(move: false);
                next.Focus(FocusState.Programmatic);
            };
            var account = OnboardingActionRow(OnboardingStatus(state.AccountLinked, Symbol.Contact), platform,
                state.AccountLinked ? Format("connected_as_fff934", displayedAccount) : S("connect_your_account_to_get_started_b70210"),
                state.AccountLinked ? null : signIn);
            choices.Children.Add(OnboardingCard(account, 0, state.AccountLinked));
            if (!state.IsPolimi) return;
            var recordings = new Button { Content = S("sign_in_with_polimi_569c1c"), Height = 32 };
            AutomationProperties.SetAutomationId(recordings, "onboarding.recordings.signIn");
            recordings.Click += async (_, _) =>
            {
                if (!await ConfirmDemoConnection(S("OnboardingPreviewRecordings"))) return;
                state.LinkRecordings();
                Draw(move: false);
                (next.IsEnabled ? next : back).Focus(FocusState.Programmatic);
            };
            var optional = OnboardingActionRow(OnboardingStatus(state.RecordingsLinked, Symbol.Play), S("lecture_recordings_c74540"),
                state.RecordingsLinked ? S("connected_726f71") : S("optional_you_can_do_this_later_from_settings_acc_e37eef"),
                state.RecordingsLinked ? null : recordings);
            choices.Children.Add(OnboardingCard(optional, 1, state.RecordingsLinked));
        }

        async Task<bool> ConfirmDemoConnection(string title)
        {
            var dialog = new ContentDialog
            {
                XamlRoot = root.XamlRoot, Title = title, Content = S("OnboardingPreviewAccountNote"),
                PrimaryButtonText = S("continue_41bb61"), CloseButtonText = S("close_c35e5c"),
            };
            return await dialog.ShowAsync() == ContentDialogResult.Primary;
        }
    }

    private FrameworkElement OnboardingHero(bool folder, BitmapImage artwork)
    {
        if (folder)
        {
            var icon = OnboardingFolderIcon(72, 56);
            icon.Margin = new Thickness(0, 12, 0, 0);
            return icon;
        }
        return new Image
        {
            Source = artwork, Width = 140, Height = 140,
            Margin = new Thickness(0, -22, 0, -37),
            HorizontalAlignment = HorizontalAlignment.Center,
        };
    }

    private Grid OnboardingFolderIcon(double width, double height)
    {
        var gold = ((SolidColorBrush)Brush("BbWarnBrush")).Color;
        var gloss = ((SolidColorBrush)SlidePalette["BbOnAccentBrush"]).Color;
        var face = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(0, 1) };
        face.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(gold, gloss, 0.3) });
        face.GradientStops.Add(new GradientStop { Offset = 1, Color = gold });
        var icon = new Grid { Width = width, Height = height, HorizontalAlignment = HorizontalAlignment.Center };
        icon.Children.Add(new Border
        {
            Width = width / 5, Height = height / 5,
            CornerRadius = Radius, Background = face,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
        });
        icon.Children.Add(new Border { Margin = new Thickness(0, height / 15, 0, 0), Background = face, CornerRadius = Radius });
        return icon;
    }

    private Grid OnboardingActionRow(FrameworkElement icon, string title, string subtitle, Button? action)
    {
        var labels = TrayRow(icon, OnboardingLabels(title, subtitle), null, 36);
        return action is null ? labels : ResponsiveHeader(labels, action, 350, 12);
    }

    private StackPanel OnboardingLabels(string title, string subtitle)
    {
        var name = Text(title, "BbBodyStrongTextStyle");
        var detail = Text(subtitle, "BbCaptionTextStyle", secondary: true);
        name.TextWrapping = detail.TextWrapping = TextWrapping.Wrap;
        var labels = new StackPanel { Spacing = 2 };
        labels.Children.Add(name);
        labels.Children.Add(detail);
        return labels;
    }

    private Border OnboardingStatus(bool linked, Symbol icon) =>
        linked ? TrayIcon(Symbol.Accept, "BbOkBrush", "BbOnAccentBrush", 24)
               : TrayIcon(icon, "BbFill2Brush", "BbSecondaryBrush", 24);

    private Border OnboardingCard(FrameworkElement content, int index, bool selected)
    {
        var card = new Border
        {
            Child = content, MinHeight = 70, CornerRadius = (CornerRadius)Application.Current.Resources["BbRadiusControl"],
            Background = Brush(selected ? "BbSelectionBrush" : "BbSurfaceBrush"),
            BorderBrush = Brush(selected ? "BbAccentBrush" : "BbHairlineBrush"),
            BorderThickness = new Thickness(selected ? 2 : 1),
            Padding = new Thickness(selected ? 16 : 17, 15, selected ? 16 : 17, 15),
        };
        AutomationProperties.SetAutomationId(card, $"onboarding.choice[{index}]");
        return card;
    }

    private static Task VerifyOnboarding()
    {
        var preview = new OnboardingState(1, signedIn: false, "Documents");
        preview.Next();
        preview.ChooseFolder("");
        preview.Next();
        if (preview.Step != 2 || preview.CanContinue) throw new InvalidOperationException("The folder step accepted an empty path.");
        preview.ChooseFolder(@"Documents\Polimi");
        preview.Next();
        preview.LinkRecordings();
        if (preview.Step != 3 || preview.CanContinue) throw new InvalidOperationException("Recordings alone could complete the account step.");
        preview.LinkAccount();
        if (!preview.CanContinue) throw new InvalidOperationException("The linked account could not complete onboarding.");
        preview.Back();
        preview.Back();
        preview.ChooseSite(PadovaAreas[0].Id);
        if (preview.AccountLinked || preview.RecordingsLinked || preview.Folder != @"Documents\Unipd")
            throw new InvalidOperationException("Switching institution retained the previous account or folder.");
        return Task.CompletedTask;
    }
}
#endif
