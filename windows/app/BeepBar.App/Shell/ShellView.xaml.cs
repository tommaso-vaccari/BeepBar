using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BeepBar.App;

/// <summary>What the window asks its host to do. Everything else is navigation, which the session does itself.</summary>
internal enum ShellCommand { Sync, Stop, OpenFolder }

/// <summary>The main window around its pages: title bar, navigation, command bar, search and shortcuts (#478).</summary>
internal sealed partial class ShellView : UserControl
{
    /// <summary>Below this width the navigation shows only its icons, or the page would have no room.</summary>
    private const double CompactWidth = 1024;
    /// <summary>From here the open sidebar moves the page, which keeps 560: the least the window can be. Under it the sidebar opens over the page.</summary>
    private const double PushWidth = SidebarWidth.Least + SidebarWidth.Page;
    /// <summary>What the user wants: a smaller window can have less.</summary>
    private double _sidebar;
    private (bool Opens, bool Pushes)? _room;

    private readonly ShellSession _session;
    private readonly HomeSession _homePage;
    private readonly NewsSession _news;
    private readonly WatchlistSession _watched;
    private XamlRoot? _root;
    private readonly CourseSession _course;
    private readonly SettingsSession _settings;
    private readonly OrganizeSession _organize;
    private readonly ModuleFoldersSession _modules;
    private readonly Action<HomeLayout> _setLayout;
    private HomeLayout _layout;
    private readonly Func<string, string> _text;
    private readonly Action<ShellCommand> _perform;
    private readonly Dictionary<ShellPage, NavigationViewItem> _items = [];
    private readonly NavigationViewItem _home, _watchlist, _newsItem;
    private readonly InfoBadge _watchlistCount = new(), _newsCount = new(), _toResolve = new();
    private ShellContent? _content;
    private ShellTheme _theme;
    private bool? _stops;
    private ShellPage? _page;
    /// <summary>The dialog that this view opened, and what it shows.</summary>
    private ContentDialog? _dialog;
    private OrganizeView? _organizeView;
    private ModuleFoldersView? _modulesView;

    /// <summary>Makes the study timer's button of a Home page (#951).</summary>
    internal Func<UIElement>? HomeTimer { get; init; }

    /// <summary>The dialog in the window itself instead of above it, for a capture of the window.</summary>
    internal ContentDialogPlacement DialogPlacement { get; init; } = ContentDialogPlacement.Popup;

    /// <param name="organize">Shows its sheet over any page, like <paramref name="modules"/>.</param>
    /// <param name="home">The page «Home», which this view opens and closes like <paramref name="news"/>, «Novità», <paramref name="course"/> and <paramref name="settings"/>.</param>
    public ShellView(ShellSession session, HomeSession home, WatchlistSession watchlist, NewsSession news, CourseSession course, SettingsSession settings, OrganizeSession organize, ModuleFoldersSession modules, CourseMenuSession menus, FolderSession folder, EnrolmentSession enrolment, Func<string, string> text, Action<ShellCommand> perform, ShellPreferences look, Action<HomeLayout> setLayout, LectureSession lecture, Func<FrameworkElement> video)
    {
        (_lecture, _video) = (lecture, video);
        (_session, _homePage, _news, _course, _settings, _text, _perform, _setLayout, _layout) = (session, home, news, course, settings, text, perform, setLayout, look.Home);
        (_organize, _modules, _menus, _folder, _enrolment) = (organize, modules, menus, folder, enrolment);
        _course.AskExtension = _ => AskExtension(() => _course.Shown?.CanEdit == true, _course.ConfirmExtension, () => _course.IsAsking);
        _homePage.AskExtension = _ => AskExtension(() => _homePage.CanConfirmExtension, _homePage.ConfirmExtension, () => _homePage.IsAsking);
        _watched = watchlist;
        _watched.AskDelete = lesson => AskToDelete(lesson.Title, () => _watched.Delete(lesson));
        _course.AskDelete = lesson => AskToDelete(lesson.Title, () => _course.Delete(lesson));
        InitializeComponent();
        ShowTheme(look.Theme);

        BarButtons.Fit(Commands);
        Bar.Loaded += (_, _) =>
        {
            // Over the icons of the rows. The control sets the space before the button by itself.
            if (Look.Below(Bar).OfType<Button>().FirstOrDefault(button => button.Name == "PART_PaneToggleButton") is { } toggle) toggle.Margin = new Thickness(10, 2, 2, 2);
            if (Look.Below(Bar).OfType<TextBlock>().FirstOrDefault(words => words.Text == Bar.Title) is { } name) name.Style = (Style)Application.Current.Resources["BbBodyStrongTextStyle"];
            FitBar();
        };
        _home = Item(ShellPage.Home, ShellIcons.Home(), text("home_e1cbe5"));
        _watchlist = Item(new(ShellPageKind.Watchlist), ShellIcons.Bookmark(), text("watchlist_c24fbf"));
        _newsItem = Item(new(ShellPageKind.News), ShellIcons.Tray(), text("what_s_new_4e976d"));
        Grid.SetColumn(_toResolve, 1);
        _newsItem.Content = new Grid
        {
            ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } },
            Children = { new TextBlock { Text = text("what_s_new_4e976d"), VerticalAlignment = VerticalAlignment.Center }, _toResolve },
        };
        foreach (var badge in new[] { _toResolve, _newsCount, _watchlistCount }) Enlarge(badge);
        _unsyncedTitle = UnsyncedTitle();
        ToolTipService.SetToolTip(_newsItem, text("what_s_new_4e976d")); // the control gives one only to a plain text
        _newsItem.InfoBadge = _newsCount;
        _watchlist.InfoBadge = _watchlistCount;

        Label(SearchButton, "search_courses_lessons_and_files_fdc523", "Ctrl+F");
        SearchBox.PlaceholderText = text("search_dd9969");
        AutomationProperties.SetName(SearchBox, text("search_courses_lessons_and_files_fdc523"));
        Label(SettingsButton, "settings_456822", "Ctrl+,");
        ToolTipService.SetToolTip(AccountButton, text("account_ea4b7f"));
        Label(ShortcutsButton, "keyboard_shortcuts_e627a0", "Ctrl+/");

        (OrganizeButton.Label, FolderButton.Label) = (text("organize_538a0f"), text("open_folder_b4b8f7"));
        ToolTipService.SetToolTip(OrganizeButton, text("organize_folders_4e1909"));
        ToolTipService.SetToolTip(FolderButton, text("open_the_course_folder_04601e"));
        CourseButton.Label = text("more_actions_8b9a91"); // for the screen reader
        ToolTipService.SetToolTip(CourseButton, text("more_actions_8b9a91"));
        PlaybackButton.Label = text("LecturePlayback");
        ToolTipService.SetToolTip(PlaybackButton, PlaybackButton.Label);
        BrowserButton.Label = text("open_in_browser_a1ce19"); // for the screen reader
        ToolTipService.SetToolTip(BrowserButton, text("open_in_browser_a1ce19"));
        DrawLinkButton(copied: false);
        _lecture.Copied += () => DrawLinkButton(copied: true);
        PlaybackMenu.Opening += (_, _) => FillPlaybackMenu();
        CourseMenu.Opening += (_, _) => { if (_page is { Kind: ShellPageKind.Course } page) FillCourseMenu(CourseMenu, page.CourseId, onPage: true); };
        _courseMenu.Opening += (_, _) => { if (_courseMenu.Target is { Tag: ShellPage page }) FillCourseMenu(_courseMenu, page.CourseId, onPage: false); };
        organize.Changed += _ => DrawSheets();
        modules.Changed += _ => DrawSheets();
        FolderBarButton.Content = text("manage_8becc5");
        Loaded += (_, _) =>
        {
            folder.Changed += DrawSheets; // they outlive this view
            enrolment.Changed += DrawSheets;
            DrawSheets();
            _root = XamlRoot;
            _root.Changed += OnScale;
            OnScale(_root, null);
        };
        Unloaded += (_, _) =>
        {
            folder.Changed -= DrawSheets;
            enrolment.Changed -= DrawSheets;
            if (_root is not null) _root.Changed -= OnScale;
            _root = null;
        };

        Navigation.OpenPaneLength = _sidebar = look.Sidebar; // from the first frame
        AutomationProperties.SetName(Grip, text("SidebarWidth"));
        (Grip.Read, Grip.Resize, Grip.Done) = (() => Navigation.OpenPaneLength, ResizeSidebar, () => SidebarResized?.Invoke(_sidebar));
        AddShortcuts();
        // The control goes from one mode to the other by itself: PaneDisplayMode set from here fails now and then while the window is resized, and closes the app.
        Navigation.ExpandedModeThresholdWidth = PushWidth;
        // It says nothing when it closes the pane with the window's width.
        Navigation.RegisterPropertyChangedCallback(NavigationView.IsPaneOpenProperty, (_, _) => { FollowPane(Navigation.IsPaneOpen); DispatcherQueue.TryEnqueue(FitSidebar); FitBar(); }); // the width too waits for the end of the change of mode
        // After the layout: NavigationView can fail, and take the app down, when its mode changes inside one.
        SizeChanged += (_, _) => DispatcherQueue.TryEnqueue(() => Fit(ActualWidth));
        Look.Follow(this, () => Draw(redraw: true));
        session.Changed += content =>
        {
            _content = content;
            Draw(redraw: false);
            LeaveTour(content.Page);
        };
    }

    public void Attach(Window window)
    {
        _window = window;
        _detach = Attach(window, this, Bar, Backdrop);
        window.Closed += Closed;
    }

    private Action? _detach;

    private void Closed(object sender, WindowEventArgs args) => _isClosed = true;

    /// <summary>Another view takes its place: the window, which lives on, holds it no more.</summary>
    public void Detach()
    {
        _isClosed = true;
        _window!.Closed -= Closed;
        _detach!();
    }

    /// <summary>Gives the window this title bar. It has Mica only in a contrast theme: elsewhere the backdrop would cover it, and both would be paid for.</summary>
    /// <returns>Takes the view out of the events of the window.</returns>
    internal static Action Attach(Window window, FrameworkElement view, TitleBar bar, WindowBackdrop backdrop)
    {
        window.ExtendsContentIntoTitleBar = true;
        window.SetTitleBar(bar);
        FitMica();
        if (!AppWindowTitleBar.IsCustomizationSupported()) return () => { };
        var caption = window.AppWindow.TitleBar;
        caption.PreferredHeightOption = view is ShellView ? TitleBarHeightOption.Tall : TitleBarHeightOption.Standard; // as high as the bar with the name of the page
        double fitted = 0;
        bool isClosed = false; // the queued calls below can come after it
        window.Closed += Closed;
        ColourCaption(caption, view);
        // The TitleBar template refreshes its native appearance while WinUI propagates the theme.
        bar.ActualThemeChanged += (_, _) => QueueColour();
        view.Loaded += (_, _) =>
        {
            var root = view.XamlRoot;
            QueueFit();
            QueueColour();
            root.Changed += Fit;
            Contrast.Changed += QueueColour; // not ThemeSettings: the ink is the one of Contrast.IsOn, and has to come after it
            view.Unloaded += Leave;

            void Fit(XamlRoot sender, XamlRootChangedEventArgs e) => QueueFit();
            // Another view may take its place in the window, in another language.
            void Leave(object sender, RoutedEventArgs e)
            {
                root.Changed -= Fit;
                Contrast.Changed -= QueueColour;
                view.Unloaded -= Leave;
            }
        };

        return () =>
        {
            window.Closed -= Closed;
            End();
        };

        void Closed(object sender, WindowEventArgs args) => End();
        void End()
        {
            isClosed = true;
            Contrast.Changed -= QueueColour;
        }
        void QueueFit() => view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, FitSystemButtons);
        void QueueColour() => view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, ColourSystemButtons);

        // Windows App SDK 2.7.2: the TitleBar control takes the width of the system buttons in physical pixels, so at 150%
        // it leaves half as much again beside them.
        void FitSystemButtons()
        {
            if (isClosed || !view.IsLoaded || view.XamlRoot is not { } root) return;
            // Below zero while the window is minimised, and GridLength throws: from a queued call that closes the app. It comes back here when the window does.
            if (caption.RightInset < 0) return;
            (view as ShellView)?.FitBar(); // what changed meanwhile did not fit the commands
            double scale = root.RasterizationScale;
            bool moved = scale != fitted;
            fitted = scale;
            if (VisualTreeHelper.GetChildrenCount(bar) != 0 && VisualTreeHelper.GetChild(bar, 0) is Grid { ColumnDefinitions: [.., var last] })
            {
                var width = new GridLength(caption.RightInset / scale);
                if (last.Width != width) (last.Width, moved) = (width, true);
            }
            if (view is ShellView && bar.RightHeader is FrameworkElement commands && caption.Height > 0)
            {
                var margin = new Thickness(0, CaptionChrome.CommandTop(caption, scale), CaptionChrome.SearchGap, 0);
                if (commands.Margin != margin) (commands.Margin, moved) = (margin, true);
            }
            if (!moved) return;
            // The control leaves the clicks of its header to the page only where the header was when it last looked.
            bar.UpdateLayout();
            bar.RecomputeDragRegions();
        }

        void ColourSystemButtons()
        {
            if (isClosed || !view.IsLoaded) return;
            ColourCaption(caption, view);
            backdrop.Draw();
            FitMica();
        }

        void FitMica()
        {
            bool contrast = Contrast.IsOn;
            if (contrast != window.SystemBackdrop is MicaBackdrop) window.SystemBackdrop = contrast ? new MicaBackdrop() : null;
        }
    }

    private static void ColourCaption(AppWindowTitleBar caption, FrameworkElement view)
    {
        var theme = view.RequestedTheme == ElementTheme.Default ? view.ActualTheme : view.RequestedTheme;
        CaptionChrome.ApplyColors(caption, theme, Look.Of(theme).Brush("Label").Color);
    }

    public void ShowTheme(ShellTheme theme)
    {
        _theme = theme;
        RequestedTheme = theme.ToElementTheme();
        if (_window is { } window && AppWindowTitleBar.IsCustomizationSupported()) ColourCaption(window.AppWindow.TitleBar, this);
    }

    /// <summary>Another palette is in the resources: only a change of theme makes WinUI and the pages read them again.</summary>
    public void Recolour()
    {
        RequestedTheme = ActualTheme == ElementTheme.Dark ? ElementTheme.Light : ElementTheme.Dark;
        ShowTheme(_theme);
    }

    private void Label(Button button, string key, string keys)
    {
        AutomationProperties.SetName(button, _text(key));
        ToolTipService.SetToolTip(button, $"{_text(key)} ({keys})");
    }

    // Drawing. Text and colours change in place: a rebuilt control would lose the focus and a click that is under way.

    private void Draw(bool redraw)
    {
        if (_content is not { } content) return;
        long started = Stopwatch.GetTimestamp();
        var (model, look) = (content.Model, Look.Of(this));
        // The boards have no arrow in the title bar. Alt+Left goes back.
        Bar.IsBackButtonEnabled = content.CanGoBack;

        look.CoverBackdrop(Layers);
        DrawNavigation(model, look, redraw);
        var selected = content.Page.Kind == ShellPageKind.Settings ? null : _items.GetValueOrDefault(content.Page.Kind == ShellPageKind.Lesson ? ShellPage.Course(content.Page.CourseId) : content.Page);
        if (!ReferenceEquals(Navigation.SelectedItem, selected)) Navigation.SelectedItem = selected;

        AccountName.Text = model.AccountName;
        AutomationProperties.SetName(AccountButton, $"{_text("account_ea4b7f")}: {model.AccountName}");
        PortraitFace.Initials = model.Initials;
        if (StatusLine.Text != model.Sync.Line)
        {
            AccountLine.Text = StatusLine.Text = model.Sync.Line;
            FrameworkElementAutomationPeer.FromElement(StatusLine)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
            FitBar();
        }
        AccountDot.Fill = StatusDot.Fill = look.Brush(model.Sync.Tone switch
        {
            PanelTone.Ok => "Ok",
            PanelTone.Syncing => "Accent",
            PanelTone.Warning => "Warn",
            _ => "Tertiary",
        });
        AccountDot.Visibility = StatusDot.Visibility = model.Sync.Line.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        SyncButton.IsEnabled = model.Sync.ButtonEnabled;
        if (_stops != model.Sync.ShowsStop)
        {
            _stops = model.Sync.ShowsStop;
            SyncLabel.Text = _text(model.Sync.ShowsStop ? "ShellStop" : "sync_36d337");
            AutomationProperties.SetName(SyncButton, SyncLabel.Text);
            FitBar();
            SyncIcon.Glyph = model.Sync.ShowsStop ? "\uE73B" : "\uE895";
            ToolTipService.SetToolTip(SyncButton, _text(model.Sync.ShowsStop ? "stop_syncing_bdfb67" : "sync_now_dabead") + (model.Sync.ShowsStop ? " (Ctrl+.)" : " (Ctrl+R)"));
        }

        DrawSheets(); // one may wait for a dialog from elsewhere
        // As a chosen row of the navigation, whose place the settings do not have.
        bool settings = content.Page.Kind == ShellPageKind.Settings;
        SettingsButton.Background = settings ? look.Brush("RowSelected") : new SolidColorBrush(Look.Fade(look.Brush("RowSelected").Color, 0)); // clear, but not white: it fades between the two
        var ink = look.Brush(settings && !look.IsContrast ? "Accent" : "Label");
        SettingsButton.Foreground = ink;
        var touched = look.IsContrast ? look.Brush("Accent") : ink; // a contrast theme has one ground for every state
        foreach (var (key, color) in new[]
        {
            ("BackgroundPointerOver", look.Brush(settings ? "RowSelected" : "ControlHover")), ("BackgroundPressed", look.Brush(settings ? "RowSelected" : "ControlPressed")),
            ("ForegroundPointerOver", touched), ("ForegroundPressed", touched),
        })
            ((SolidColorBrush)SettingsButton.Resources[$"Button{key}"]).Color = color.Color;
        (SettingsButton.BorderBrush, SettingsButton.BorderThickness) = (look.Brush("Accent"), new Thickness(settings && look.IsContrast ? 1 : 0));
        SettingsGround.Visibility = settings && !look.IsContrast ? Visibility.Visible : Visibility.Collapsed;
        if (_page == content.Page)
        {
            NamePage(content);
            if (PageHost.Content is HomeView shownHome) shownHome.CanAdd = model.CanAddLesson;
            return;
        }
        if (_page?.Kind == ShellPageKind.Watchlist) _watched.Close();
        if (_page?.Kind == ShellPageKind.News) _news.Close();
        if (_page?.Kind == ShellPageKind.Home) _homePage.Close();
        if (_page?.Kind == ShellPageKind.Course) _course.Close();
        if (_page?.Kind == ShellPageKind.Settings) _settings.Close();
        if (_page?.Kind == ShellPageKind.Lesson) LeaveLecture(content.Page);
        _page = content.Page;
        DrawPageCommands(content.Page.Kind);
        FitBar();
        PageHost.Content = Page(content.Page);
        NamePage(content);
        EnterLecture();
        StartupLog.NextFrame("page-to-first-frame", started); // B3, B6 (#440)
    }

    /// <summary>The window does not write what page it shows: the sidebar marks it. A screen reader hears it. A lecture says its own.</summary>
    private void NamePage(ShellContent content)
    {
        if (content.Page.Kind != ShellPageKind.Lesson && PageHost.Content is FrameworkElement page) AutomationProperties.SetName(page, content.Title);
    }

    /// <summary>Only a course and a lecture have commands. Their numbers are those of the boards, where a course has another button before the last one.</summary>
    private void DrawPageCommands(ShellPageKind page)
    {
        bool course = page == ShellPageKind.Course, lesson = page == ShellPageKind.Lesson;
        _hasCommands = course || lesson;
        Commands.Visibility = _hasCommands ? Visibility.Visible : Visibility.Collapsed;
        BrowserButton.Visibility = LinkButton.Visibility = PlaybackButton.Visibility = lesson ? Visibility.Visible : Visibility.Collapsed;
        OrganizeButton.Visibility = FolderButton.Visibility = CourseButton.Visibility = course ? Visibility.Visible : Visibility.Collapsed;
        var buttons = course ? new[] { (OrganizeButton, 0), (FolderButton, 1), (CourseButton, 3) } : lesson ? [(BrowserButton, 0), (LinkButton, 1), (PlaybackButton, 2)] : [];
        foreach (var (button, number) in buttons) AutomationProperties.SetAutomationId(button, $"page.commandBar.button[{number}]");
    }

    private void OnCourse(Action<long> click)
    {
        if (_page is { Kind: ShellPageKind.Course } page && !IsDialogOpen) click(page.CourseId);
    }

    private IReadOnlyList<ShellCourse> _courses = [], _unsynced = [];

    /// <summary>The tiles of the courses that are not synced, which share one picture, and the scale it was painted for.</summary>
    private readonly List<ImageIcon> _offTiles = [];
    private double _offTileScale;

    private void PaintOffTiles(Look look)
    {
        _offTileScale = XamlRoot?.RasterizationScale ?? 1;
        if (_offTiles.Count == 0) return;
        var picture = ShellIcons.OffTile(look, _offTileScale);
        foreach (var tile in _offTiles) tile.Source = picture;
    }

    /// <summary>The rows can be there before the window is, and the window can go to another screen (#912).</summary>
    private void OnScale(XamlRoot root, XamlRootChangedEventArgs? args)
    {
        if (!_isClosed && root.RasterizationScale != _offTileScale) PaintOffTiles(Look.Of(this)); // the root also changes with every size of the window
    }

    private void DrawNavigation(ShellModel model, Look look, bool redraw)
    {
        static IEnumerable<ShellCourse> Rows(IEnumerable<ShellCourse> courses) => courses.Select(course => course with { New = 0 });
        if (redraw || Navigation.MenuItems.Count == 0 || _items.ContainsKey(new(ShellPageKind.Watchlist)) != model.HasWatchlist
            || !Rows(model.Courses).SequenceEqual(Rows(_courses)) || !Rows(model.Unsynced).SequenceEqual(Rows(_unsynced)))
            BuildNavigation(model, look);
        (_courses, _unsynced) = (model.Courses, model.Unsynced);

        Count(_watchlistCount, model.InWatchlist);
        AutomationProperties.SetItemStatus(_watchlist, model.InWatchlist > 0 ? $"{model.InWatchlist}" : "");
        Count(_newsCount, model.News);
        Count(_toResolve, model.ToResolve);
        AutomationProperties.SetItemStatus(_newsItem, EngineText.Join(Said("new_cb6358", model.News), Said("to_resolve_ab4342", model.ToResolve)));
        foreach (var course in model.Courses)
        {
            var item = _items[ShellPage.Course(course.Id)];
            Count(item.InfoBadge, course.New);
            AutomationProperties.SetItemStatus(item, Said("new_cb6358", course.New) ?? "");
        }

        string? Said(string key, long count) => count > 0 ? string.Format(CultureInfo.CurrentCulture, _text(key), count) : null;

        static void Count(InfoBadge badge, long count) => (badge.Value, badge.Visibility) = ((int)count, count > 0 ? Visibility.Visible : Visibility.Collapsed);
    }

    /// <summary>
    /// Every row there has been, until the window closes: one for a course that is synced, one for a course that is not.
    /// NavigationView (Windows App SDK 2.7.2) still uses a row that was taken out of it, and closes the app with 0x80004005 when
    /// the sidebar changes its width after that row has been freed. So a row is drawn again, never made again.
    /// </summary>
    private readonly Dictionary<(long Course, bool IsSynced), NavigationViewItem> _courseRows = [];
    private NavigationViewItemHeader? _coursesTitle;

    private NavigationViewItem CourseRow(ShellCourse course, bool isSynced, IconElement icon, string title)
    {
        if (_courseRows.TryGetValue((course.Id, isSynced), out var item)) item.Icon = icon;
        else
        {
            _courseRows[(course.Id, isSynced)] = item = Item(ShellPage.Course(course.Id), icon, course.Name);
            HoldTile(item);
            item.ContextFlyout = _courseMenu;
            if (isSynced)
            {
                item.InfoBadge = Enlarge(new InfoBadge());
                AddRevealKey(item, course.Id);
            }
            else item.SelectsOnInvoked = false; // it has no page: a click asks whether to turn it on
        }
        // The control cuts a plain string without a sign that more follows.
        item.Content = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis };
        AutomationProperties.SetName(item, course.Name);
        return item;
    }

    private void BuildNavigation(ShellModel model, Look look)
    {
        Navigation.SelectedItem = null;
        Navigation.MenuItems.Clear();
        var accent = look.Brush("Accent").Color;
        var chosen = ((LinearGradientBrush)Navigation.Resources["NavigationViewItemBackgroundSelected"]).GradientStops;
        (chosen[0].Color, chosen[1].Color) = look.IsDark ? (Wash(.2), Wash(.12)) : (Wash(.11), Wash(.06));
        var edge = Wash(.1);
        if (look.IsContrast) (chosen[0].Color, chosen[1].Color, edge) = (look.Brush("LayerSolid").Color, look.Brush("LayerSolid").Color, accent);
        ((SolidColorBrush)Navigation.Resources["NavigationViewItemBorderBrushSelected"]).Color = edge;
        foreach (var (key, color) in new[] // the ground of the pane is in FollowPane: only the open one over the page has it
        {
            ("ContentGridBorderBrush", "Hairline"), ("ItemForeground", "Label"), ("ItemForegroundSelected", "Label"),
            ("ItemHeaderForeground", "Secondary"), ("SelectionIndicatorForeground", "Accent"),
        })
            ((SolidColorBrush)Navigation.Resources[$"NavigationView{key}"]).Color = look.Brush(color).Color;
        var ground = ((LinearGradientBrush)Navigation.Resources["NavigationViewContentBackground"]).GradientStops;
        (ground[0].Color, ground[1].Color) = look.PageGround;
        DrawGrounds(look);
        _items.Clear();
        Add(ShellPage.Home, _home);
        if (model.HasWatchlist) Add(new(ShellPageKind.Watchlist), _watchlist);
        Add(new(ShellPageKind.News), _newsItem);
        // A plain number says how many, a coloured one asks for something.
        foreach (var plain in new[] { _watchlistCount, _newsCount }) (plain.Background, plain.Foreground) = (new SolidColorBrush(Microsoft.UI.Colors.Transparent), look.Brush("Secondary"));
        (_toResolve.Background, _toResolve.Foreground) = (look.Brush("Warn"), look.OnWarn);

        if (model.Courses.Count > 0) Navigation.MenuItems.Add(_coursesTitle ??= CoursesTitle());
        int position = 0;
        foreach (var course in model.Courses)
        {
            var item = CourseRow(course, isSynced: true, CourseArtwork.Icon(look, course.Id, course.ShortName, course.Hue, 24, 6), course.Label);
            int digit = position++ + 4;
            ToolTipService.SetToolTip(item, digit < 10 ? $"{course.Name} (Ctrl+{digit})" : course.Name);
            (item.InfoBadge.Background, item.InfoBadge.Foreground) = (look.Brush("New"), look.OnNew);
            Add(ShellPage.Course(course.Id), item);
        }
        _offTiles.Clear();
        if (model.Unsynced.Count > 0) Navigation.MenuItems.Add(_unsyncedTitle);
        foreach (var course in model.Unsynced)
        {
            var tile = ShellIcons.Tile();
            _offTiles.Add(tile);
            var item = CourseRow(course, isSynced: false, tile, course.Label);
            ToolTipService.SetToolTip(item, course.Name);
            item.Foreground = look.Brush("Secondary");
            Number(item);
            Navigation.MenuItems.Add(item);
        }
        PaintOffTiles(look);
        foreach (var item in _items.Values) Mark(item);
        DrawUnsynced();
        FollowPane(Navigation.IsPaneOpen);

        Windows.UI.Color Wash(double strength) => Look.Fade(accent, strength);

        void Add(ShellPage page, NavigationViewItem item)
        {
            Number(item);
            _items.Add(page, item);
            Navigation.MenuItems.Add(item);
        }

        void Number(NavigationViewItem item) => AutomationProperties.SetAutomationId(item, $"nav.item[{Navigation.MenuItems.Count(row => row is NavigationViewItem { Tag: ShellPage })}]");

        NavigationViewItemHeader CoursesTitle()
        {
            var header = new NavigationViewItemHeader { Content = _text("courses_e69edf"), Style = (Style)Navigation.Resources["SectionHeaderStyle"] };
            AutomationProperties.SetAutomationId(header, "nav.section[0]");
            return header;
        }
    }

    /// <summary>The portrait and the ground of the settings.</summary>
    private void DrawGrounds(Look look)
    {
        look.Portrait(PortraitFace, PortraitRing);
        SettingsGround.Background = look.SettingsGround();
    }

    private NavigationViewItem Item(ShellPage page, IconElement icon, string text)
    {
        var item = new NavigationViewItem { Tag = page, Icon = icon, Content = text };
        AutomationProperties.SetName(item, text);
        // Read by the row's template, once: 18 high, and the words 54 from the edge of the window, as beside a tile.
        item.Resources["NavigationViewItemOnLeftIconBoxHeight"] = 18.0;
        item.Resources["NavigationViewItemContentPresenterMargin"] = new Thickness(-4, -1, 8, -1);
        item.RegisterPropertyChangedCallback(NavigationViewItemBase.IsSelectedProperty, (_, _) => Mark(item));
        return item;
    }

    /// <summary>A row with a tile of 24 for its icon.</summary>
    private static void HoldTile(NavigationViewItem item)
    {
        item.Resources["NavigationViewItemOnLeftIconBoxHeight"] = 24.0;
    }

    /// <summary>The page on screen has strong words and an icon in the accent (.it.on in win.css).</summary>
    private void Mark(NavigationViewItem item)
    {
        item.FontWeight = item.IsSelected ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal;
        if (item.Icon is not PathIcon icon) return;
        if (item.IsSelected && !Contrast.IsOn) icon.Foreground = Look.Of(this).Brush("Accent");
        else icon.ClearValue(IconElement.ForegroundProperty);
    }

    /// <summary>The control's own badge is 16 high, with words of 11.</summary>
    private static InfoBadge Enlarge(InfoBadge badge)
    {
        badge.MinWidth = badge.MinHeight = badge.MaxHeight = 20;
        badge.Resources["InfoBadgeValueFontSize"] = 12.0;
        badge.Resources["ValueInfoBadgeTextMargin"] = new Thickness(5, 1, 5, 2);
        badge.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        return badge;
    }

    /// <summary>The closed sidebar has icons only, at the place they have in the open one: their middle is 30 from the edge, half of the closed sidebar. The control puts it at 32.</summary>
    private void FollowPane(bool open)
    {
        foreach (var item in Navigation.MenuItems.OfType<NavigationViewItem>())
        {
            // An icon is drawn at 18 of its 24, and the move with it.
            if (item.Icon is { } icon) icon.Translation = new(icon is PathIcon ? -2 / .75f : -2, 0, 0);
        }
        _unsyncedTitle.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        if (_coursesTitle is not null) _coursesTitle.Opacity = open ? 1 : 0; // its place stays, and the icons with it
        FitAccount(open);
        // Over the page it needs a ground, or the words of both mix.
        ((SolidColorBrush)Navigation.Resources["NavigationViewDefaultPaneBackground"]).Color = open && _room is { Pushes: false } ? Look.Of(this).Brush("Mica").Color : Microsoft.UI.Colors.Transparent;
    }

    private void OnPaneMoves(NavigationView sender, object args) => FollowPane(open: args is not NavigationViewPaneClosingEventArgs);

    // The courses that are not synced can be put away, as on the Mac: until the window closes.

    private readonly NavigationViewItem _unsyncedTitle;
    private readonly FontIcon _unsyncedArrow = new() { FontSize = 10, Margin = new Thickness(0, 0, 5, 0) };
    private bool _hidesUnsynced, _togglesUnsynced;

    private NavigationViewItem UnsyncedTitle()
    {
        var words = new TextBlock { Text = _text("not_synced_2daa6c"), FontSize = (double)Application.Current.Resources["BbTypeCaptionStrongSize"], FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, CharacterSpacing = 17, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(_unsyncedArrow, 1);
        var title = new NavigationViewItem
        {
            SelectsOnInvoked = false,
            Content = new Grid { ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } }, Children = { words, _unsyncedArrow } },
        };
        // As high as the other title, with the words at the same place.
        title.Resources["NavigationViewItemOnLeftMinHeight"] = 24.0;
        title.Resources["NavigationViewItemButtonMargin"] = new Thickness(6, 12, 6, 0);
        title.Resources["NavigationViewItemContentPresenterMargin"] = new Thickness(4, -1, 0, -1);
        AutomationProperties.SetName(title, words.Text);
        AutomationProperties.SetAutomationId(title, "nav.section[1]");
        return title;
    }

    /// <summary>
    /// Later, and once for one click: a click from Narrator selects the row, which the control takes back, and it
    /// reports the row both times.
    /// </summary>
    private void ToggleUnsynced()
    {
        if (_togglesUnsynced) return;
        _togglesUnsynced = DispatcherQueue.TryEnqueue(() =>
        {
            _togglesUnsynced = false;
            _hidesUnsynced = !_hidesUnsynced;
            DrawUnsynced();
        });
    }

    private void DrawUnsynced()
    {
        _unsyncedTitle.Foreground = Look.Of(this).Brush("Secondary");
        _unsyncedArrow.Glyph = _hidesUnsynced ? "\uE76C" : "\uE70D";
        AutomationProperties.SetItemStatus(_unsyncedTitle, _text(_hidesUnsynced ? "collapsed_8a8383" : "expanded_a16301"));
        foreach (var row in Navigation.MenuItems.OfType<NavigationViewItem>())
            if (row is { SelectsOnInvoked: false, Tag: ShellPage }) row.Visibility = _hidesUnsynced ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>The pages are their own issues (#481 to #486); each replaces its line here.</summary>
    private FrameworkElement Page(ShellPage page) => page.Kind switch
    {
        ShellPageKind.Home => new HomeView(_homePage, _text, _layout, ShowLayout, AddLesson) { CanAdd = _content?.Model.CanAddLesson == true, Timer = HomeTimer?.Invoke() },
        ShellPageKind.Watchlist => new WatchlistView(_watched, _text, AddLesson),
        ShellPageKind.News => new NewsView(_news, _text),
        ShellPageKind.Settings => new SettingsView(_settings, _text, StartTour),
        ShellPageKind.Course => new CourseView(_course, page.CourseId, _text, AddLesson),
        ShellPageKind.Lesson => LecturePageOf(page),
        _ => new TextBlock
        {
            Text = _text("ShellPageMissing"), Tag = page, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Style = (Style)Application.Current.Resources["BbBodyTextStyle"],
        },
    };

    private void Fit(double width)
    {
        FitSidebar();
        FitBar();
        var room = (Opens: width >= CompactWidth, Pushes: width >= PushWidth);
        if (_room == room) return;
        _room = room;
        Navigation.IsPaneOpen = room.Opens;
        FollowPane(room.Opens);
    }

    /// <summary>The user has chosen how wide the sidebar is.</summary>
    internal Action<double>? SidebarResized { get; init; }

    internal void ResizeSidebar(double width)
    {
        _sidebar = Math.Round(SidebarWidth.Fit(width, ActualWidth));
        FitSidebar();
        FitBar();
    }

    /// <summary>Over the page, in a narrow window, the sidebar keeps its usual width and has no grip.</summary>
    private void FitSidebar()
    {
        double width = SidebarWidth.Fit(_sidebar, ActualWidth);
        if (Navigation.OpenPaneLength != width) Navigation.OpenPaneLength = width;
        Grip.Margin = new Thickness(width, 0, 0, 0);
        Grip.Visibility = Navigation is { IsPaneOpen: true, Visibility: Visibility.Visible } && ActualWidth >= PushWidth ? Visibility.Visible : Visibility.Collapsed;
    }

    private bool _fitsBar, _hasCommands;

    private void FitBar()
    {
        if (_fitsBar) return;
        _fitsBar = true;
        DispatcherQueue.TryEnqueue(() =>
        {
            _fitsBar = false;
            if (!_isClosed && XamlRoot is not null && Bar.ActualWidth > 0 && Bar.Visibility == Visibility.Visible) FitCommands();
        });
    }

    /// <summary>
    /// The commands have the bar over the page, less a place to take the window by. Where that is not enough, first those of the
    /// page lose their words, then the line about the last sync goes, which is over the settings too, then «Sincronizza» loses its word.
    /// The open search then gets shorter, and where it would hold too little the commands of the page go until it closes (#913).
    /// </summary>
    private void FitCommands()
    {
        if (_window?.AppWindow.TitleBar.RightInset < 0) return; // minimised: FitSystemButtons calls again when the window comes back
        const double grip = 48, name = 144; // where «BeepBar» ends
        const double field = 320, shorter = 200, shortest = 120;
        bool searches = SearchBox.Visibility == Visibility.Visible;
        double inset = _window is { } window && AppWindowTitleBar.IsCustomizationSupported() ? window.AppWindow.TitleBar.RightInset / XamlRoot.RasterizationScale : 0;
        double room = Bar.ActualWidth - inset - (Navigation.IsPaneOpen ? Navigation.OpenPaneLength : name) - grip;
        for (int step = 0; step <= (searches ? 4 : 3); step++)
        {
            SearchBox.Width = field;
            Commands.Visibility = _hasCommands && step < 4 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var button in new[] { OrganizeButton, FolderButton, PlaybackButton })
            {
                button.LabelPosition = step < 1 ? CommandBarLabelPosition.Default : CommandBarLabelPosition.Collapsed;
                button.Width = step < 1 ? double.NaN : ShortcutsButton.Width;
            }
            Status.Visibility = step < 2 ? Visibility.Visible : Visibility.Collapsed;
            SyncLabel.Visibility = step < 3 ? Visibility.Visible : Visibility.Collapsed;
            BarCommands.Measure(new(double.PositiveInfinity, double.PositiveInfinity));
            double over = BarCommands.DesiredSize.Width - room;
            if (over <= 0) break;
            if (!searches || step < 3) continue;
            SearchBox.Width = Math.Max(field - over, shortest);
            if (SearchBox.Width >= shorter) break;
        }
    }

    /// <summary>The control leaves the clicks of its header to the page only where the header was when it last looked.</summary>
    private void OnBarCommandsSized(object sender, SizeChangedEventArgs e) => Bar.RecomputeDragRegions();

    /// <summary>The closed pane has room for the settings button only.</summary>
    private void FitAccount(bool open)
    {
        AccountButton.Visibility = Portrait.Visibility = AccountTexts.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        (AccountCard.Padding, AccountGrid.ColumnSpacing) = open ? (new Thickness(14, 0, 12, 0), 8) : (new Thickness(12, 0, 12, 0), 0);
    }

    // Clicks.

    private void OnItemInvoked(NavigationView sender, NavigationViewItemInvokedEventArgs args)
    {
        if (args.InvokedItemContainer == _unsyncedTitle)
        {
            ToggleUnsynced();
            return;
        }
        if (args.InvokedItemContainer?.Tag is not ShellPage page) return;
        if (page.Kind == ShellPageKind.Course && _unsynced.Any(course => course.Id == page.CourseId)) AskToSync(page.CourseId);
        else _session.Go(page);
    }

    private void OnBack(TitleBar sender, object args) => _session.Back();
    private void OnPaneToggle(TitleBar sender, object args) => Navigation.IsPaneOpen = !Navigation.IsPaneOpen;
    private void OnSettings(object sender, RoutedEventArgs e) => _session.Go(new(ShellPageKind.Settings));

    /// <summary>The account's page of the settings, where the user signs in and out. The Mac has a menu here.</summary>
    private void OnAccount(object sender, RoutedEventArgs e)
    {
        _session.Go(new(ShellPageKind.Settings));
        if (_settings.Tab != SettingsTab.Account) _settings.Show(SettingsTab.Account); // again, it would drop what the user is typing there
    }

    private void OnSync(object sender, RoutedEventArgs e) => _perform(_stops == true ? ShellCommand.Stop : ShellCommand.Sync);
    private void OnOrganize(object sender, RoutedEventArgs e) => OnCourse(course => _organize.Open(course, restore: false));
    private void OnCourseFolder(object sender, RoutedEventArgs e) => _course.OpenFolder();
    private void OnShortcuts(object sender, RoutedEventArgs e) => ShowShortcuts();

    // Search. The field takes the place of its button in the title bar, and gives it back when the keyboard leaves it.

    private void OnSearch(object sender, RoutedEventArgs e) => OpenSearch();

    private void OpenSearch()
    {
        if (SearchBox.Visibility == Visibility.Collapsed)
        {
            SearchBox.Text = "";
            SearchBox.ItemsSource = null;
            ShowSearch(open: true);
            if (new Windows.UI.ViewManagement.UISettings().AnimationsEnabled) GrowSearch();
        }
        SearchBox.Focus(FocusState.Keyboard);
    }

    /// <param name="focus">Whether the keyboard goes back to the button.</param>
    private void CloseSearch(bool focus)
    {
        if (SearchBox.Visibility == Visibility.Collapsed) return;
        SearchBox.IsSuggestionListOpen = false;
        SearchButton.Visibility = Visibility.Visible;
        if (focus) SearchButton.Focus(FocusState.Programmatic); // before the field goes, or WinUI looks for a place of its own
        ShowSearch(open: false);
    }

    private void ShowSearch(bool open)
    {
        (SearchButton.Visibility, SearchBox.Visibility) = open ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
        // The title bar leaves clicks to its header only where the header was when it last looked.
        FitCommands();
        Bar.UpdateLayout();
        Bar.RecomputeDragRegions();
    }

    /// <summary>Uncovers the field from the button to the left. The compositor does it: nothing is laid out again.</summary>
    private void GrowSearch()
    {
        var visual = ElementCompositionPreview.GetElementVisual(SearchBox);
        var compositor = visual.Compositor;
        var clip = compositor.CreateInsetClip((float)(SearchBox.Width - SearchButton.Width), 0, 0, 0);
        var grow = compositor.CreateScalarKeyFrameAnimation();
        grow.InsertKeyFrame(1, 0, compositor.CreateCubicBezierEasingFunction(new(.1f, .9f), new(.2f, 1)));
        grow.Duration = TimeSpan.FromMilliseconds(250);
        visual.Clip = clip;
        clip.StartAnimation("LeftInset", grow);
    }

    private void OnSearchKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Escape) return;
        e.Handled = true;
        CloseSearch(focus: true);
    }

    private void OnSearchLeft(object sender, RoutedEventArgs e) => DispatcherQueue.TryEnqueue(() =>
    {
        if (_isClosed || XamlRoot is null) return;
        var focused = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject;
        // The list of what was found is in a popup of its own.
        if (IsIn(focused, SearchBox) || SearchBox.IsSuggestionListOpen && focused is ListViewItem) return;
        CloseSearch(focus: false);
    });

    private void OnSearchChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
        var found = _session.Search(sender.Text);
        SearchBox.ItemsSource = found.Count > 0 || string.IsNullOrWhiteSpace(sender.Text) ? found : new[] { _text("ShellNoCourse") };
    }

    /// <summary>Enter opens the course chosen in the list, or the first one found.</summary>
    private void OnSearchSubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        if ((args.ChosenSuggestion as ShellCourse ?? _session.Search(args.QueryText).FirstOrDefault()) is not { } course) return;
        CloseSearch(focus: false);
        _session.Go(ShellPage.Course(course.Id));
    }

    /// <summary>As on the Mac, choosing a layout from another page opens Home, where it shows.</summary>
    private void ShowLayout(HomeLayout layout)
    {
        _layout = layout;
        _setLayout(layout);
        (PageHost.Content as HomeView)?.SetLayout(layout);
        _session.Go(ShellPage.Home);
    }

    // Keyboard.

    private void AddShortcuts()
    {
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control, shift = VirtualKeyModifiers.Shift;
        const VirtualKey comma = (VirtualKey)0xBC, period = (VirtualKey)0xBE; // the same keys on every layout
        On(VirtualKey.R, ctrl, () => { if (_content?.Model.Sync is { ShowsStop: false, ButtonEnabled: true }) _perform(ShellCommand.Sync); });
        On(period, ctrl, () => { if (_content?.Model.Sync is { ShowsStop: true, ButtonEnabled: true }) _perform(ShellCommand.Stop); });
        On(VirtualKey.F, ctrl, OpenSearch);
        On(VirtualKey.Number1, ctrl, () => _session.Go(ShellPage.Home));
        On(VirtualKey.Number2, ctrl, () => { if (_content?.Model.HasWatchlist == true) _session.Go(new(ShellPageKind.Watchlist)); });
        On(VirtualKey.Number3, ctrl, () => _session.Go(new(ShellPageKind.News)));
        for (int i = 0; i < 6; i++)
        {
            int position = i;
            On(VirtualKey.Number4 + i, ctrl, () => _session.OpenCourse(position));
        }
        On(VirtualKey.N, ctrl, AddLesson);
        AddLectureKeys(On);
        On(VirtualKey.Left, VirtualKeyModifiers.Menu, _session.Back);
        On(comma, ctrl, () => _session.Go(new(ShellPageKind.Settings)));
        On(VirtualKey.O, ctrl | shift, () => _perform(ShellCommand.OpenFolder));
        // «/» is a key of its own on a US keyboard and Shift+7 on an Italian one. Where it needs AltGr, or is missing, there is the button.
        short slash = VkKeyScanW('/');
        if (slash >> 8 is 0 or 1) On((VirtualKey)(slash & 0xFF), slash >> 8 == 1 ? ctrl | shift : ctrl, ShowShortcuts);

        void On(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, args) =>
            {
                args.Handled = true;
                if (!IsDialogOpen) action(); // the page under a dialog does not move
            };
            KeyboardAccelerators.Add(accelerator);
        }
    }

    /// <summary>Also one that is not from here, such as the crash report. A second one would throw. The tour is one too: nothing opens over it.</summary>
    internal bool IsDialogOpen => _dialog is not null || _tour is not null || Other is not null;

    /// <summary>The open dialog of someone else.</summary>
    private ContentDialog? Other => VisualTreeHelper.GetOpenPopupsForXamlRoot(XamlRoot).Select(popup => popup.Child).OfType<ContentDialog>().FirstOrDefault(dialog => dialog != _dialog);
    private ContentDialog? _awaited;

    private async void ShowShortcuts() => await ShowShortcutsAsync();

    /// <param name="opened">Called when the opening animation is over.</param>
    internal async Task ShowShortcutsAsync(Action? opened = null)
    {
        if (IsDialogOpen) return;
        await ShowAsync(ShortcutsSheet.Build(Look.Of(this), _text), opened);
    }

    /// <summary>
    /// The sheets as their sessions want them. One dialog at a time: a move that failed in the background waits until the
    /// open one is closed.
    /// </summary>
    private void DrawSheets()
    {
        if (_isClosed) return; // a call can still be queued
        DrawFolder();
        DrawEnrolment();
        if (XamlRoot is not null && (_enrolment.Dialog is not null || _organize.Shown is not null || _modules.Shown is not null) && Other is { } other && other != _awaited)
        {
            _awaited = other;
            other.Closed += (_, _) => DispatcherQueue.TryEnqueue(DrawSheets);
        }
        if (_organize.Shown is { } organize)
        {
            if (_organizeView is null && XamlRoot is not null && !IsDialogOpen)
            {
                var opened = _organizeView = new OrganizeView(_organize, Look.Of(this), _text);
                opened.Draw(organize);
                ShowSheet(opened.Sheet, () =>
                {
                    if (_organizeView != opened) return; // the session closed it, and may want another one already
                    _organizeView = null;
                    _organize.Dismiss();
                });
            }
            else _organizeView?.Draw(organize);
        }
        else if (_organizeView is { } organized)
        {
            _organizeView = null;
            organized.Sheet.Dialog.Hide();
        }

        if (_modules.Shown is { } modules)
        {
            if (_modulesView is null && XamlRoot is not null && !IsDialogOpen)
            {
                var opened = _modulesView = new ModuleFoldersView(_modules, Look.Of(this), _text);
                opened.Draw(modules);
                ShowSheet(opened.Sheet, () =>
                {
                    if (_modulesView != opened) return;
                    _modulesView = null;
                    _modules.Close();
                });
            }
            else _modulesView?.Draw(modules);
        }
        else if (_modulesView is { } arranged)
        {
            _modulesView = null;
            arranged.Sheet.Dialog.Hide();
        }
    }

    /// <summary>Set by the harness, which waits for the end of the animations.</summary>
    internal Action? SheetOpened { get; set; }
    internal Action? SheetClosed { get; set; }

    /// <param name="closed">Whoever closed it: a button, Esc or the session. Called twice, and the second time there is nothing left to do.</param>
    private async void ShowSheet(Sheet sheet, Action closed)
    {
        sheet.Fit(XamlRoot);
        // At once, not after the animation: what fails in between has to come back.
        sheet.Dialog.Closing += (_, _) => closed();
        try { await ShowAsync(sheet.Dialog, SheetOpened); }
        catch (COMException error) { Debug.WriteLine(error); } // another dialog opened in the meantime
        closed();
        SheetClosed?.Invoke();
    }

    private async Task ShowAsync(ContentDialog dialog, Action? opened)
    {
        _dialog = dialog;
        dialog.RequestedTheme = ActualTheme;
        if (DialogPlacement == ContentDialogPlacement.InPlace)
        {
            Grid.SetRowSpan(dialog, 2);
            Layers.Children.Add(dialog);
        }
        else dialog.XamlRoot = XamlRoot;
        if (opened is not null) dialog.Opened += (_, _) => opened();
        Contrast.Changed += Legible;
        try { await dialog.ShowAsync(DialogPlacement); }
        finally
        {
            Contrast.Changed -= Legible;
            _dialog = null;
            if (DialogPlacement == ContentDialogPlacement.InPlace) Layers.Children.Remove(dialog);
            DispatcherQueue.TryEnqueue(DrawSheets); // one may be waiting
        }

        // The words of an open dialog keep the colours that the code gave them, and its ground changes: Windows writes them then.
        void Legible() => dialog.HighContrastAdjustment = Contrast.IsOn ? ElementHighContrastAdjustment.Auto : ElementHighContrastAdjustment.Application;
    }

    [LibraryImport("user32.dll")]
    private static partial short VkKeyScanW(ushort character);
}

internal static class ShellThemes
{
    public static ElementTheme ToElementTheme(this ShellTheme theme) =>
        theme switch { ShellTheme.Light => ElementTheme.Light, ShellTheme.Dark => ElementTheme.Dark, _ => ElementTheme.Default };
}
