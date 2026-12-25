#if DEBUG
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Windows.ApplicationModel.Resources;
using Windows.Graphics;
using Windows.System;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>Native preview of WinHome, with an alternate input for the shared HOME contract fixture.</summary>
internal sealed partial class HomePreview
{
    private const double BoardWidth = 1328;
    private const double BoardHeight = 808;

    private readonly Func<string, string> getString;
    private readonly CultureInfo culture;
    private readonly ResourceDictionary previewPalettes;
    private readonly Dictionary<string, SolidColorBrush> previewBrushes = new(StringComparer.Ordinal);
    private readonly HomeFixture fixture;
    private readonly StackPanel courseCards = new() { Spacing = 8 };
    private readonly StackPanel lessonRows = new();
    private readonly StackPanel fileRows = new();
    private readonly Dictionary<long, Course> courses;
    private readonly TextBlock pageTitle;
    private readonly TextBlock resultsTitle;
    private readonly AutoSuggestBox search;
    private readonly NavigationView navigation = new()
    {
        IsSettingsVisible = false,
        IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
        IsPaneToggleButtonVisible = false,
        PaneDisplayMode = NavigationViewPaneDisplayMode.Left,
        OpenPaneLength = 272, // win.css .side and .main
    };
    private readonly Grid body = new() { ColumnSpacing = 12 };
    private readonly Grid detailColumn = new();
    private readonly Grid pageHeader = new() { ColumnSpacing = 12, Margin = new Thickness(0, 0, 0, 12) };
    private readonly Border coursePanel;
    private readonly Border lessonPanel;
    private readonly Border filePanel;
    private readonly ContentControl secondaryPage = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    private ScrollViewer? pageScroll;
    private string filter = string.Empty;
    private long? courseFilter;
    private View currentView;
    private bool parityCourseSelection;

    private enum View { Home, Watchlist, News, Course, Settings, Lecture }

    private HomePreview(bool dark, bool useContractFixture, bool isParity)
    {
        culture = isParity ? CultureInfo.GetCultureInfo("it-IT") : CultureInfo.CurrentCulture;
        getString = isParity ? ItalianTexts() : new ResourceLoader().GetString;
        navigation.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        previewPalettes = new ResourceDictionary { Source = new Uri("ms-appx:///Theme/Palette.Politecnico.xaml") };
        navigation.Resources.MergedDictionaries.Add(previewPalettes);
        using var data = typeof(HomePreview).Assembly.GetManifestResourceStream(
            useContractFixture ? "BeepBar.Preview.Home.json" : "BeepBar.Preview.WinHome.json")
            ?? throw new InvalidOperationException("The HOME preview fixture is missing.");
        fixture = JsonSerializer.Deserialize<HomeFixture>(data, JsonSerializerOptions.Web)
            ?? throw new InvalidDataException("The HOME preview fixture is empty.");
        courses = fixture.Cards.ToDictionary(card => card.CourseId);
        watchlistPanel = BuildWatchlistPanel();
        newsPage = BuildNewsPage();
        pageTitle = Text(S("home_e1cbe5"), "BbPageTitleTextStyle");
        resultsTitle = Text(string.Empty, "BbBodyTextStyle", secondary: true);
        coursePanel = Panel(S("your_courses_29b1b1"), courseCards, 0,
            fixture.HoursTotal > 0 ? Format("to_watch_h_99a75e", fixture.ToWatchTotal, fixture.HoursTotal) : null);
        lessonPanel = Panel(S("to_watch_771669"), lessonRows, 1, S("newest_first_f13590"), AddWebexButton());
        var allNews = new HyperlinkButton { Content = S("all_updates_6495e6") };
        allNews.Click += (_, _) => Select(View.News);
        filePanel = Panel(S("new_materials_84e6b0"), fileRows, 2,
            fixture.Date is not null ? Format("since_yesterday_03aa0e", fixture.NewFilesTotal) : null, allNews);
        search = new AutoSuggestBox
        {
            PlaceholderText = S("search_courses_lessons_and_files_fdc523"),
            QueryIcon = new SymbolIcon(Symbol.Find),
            Width = 220,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
    }

    /// <summary>
    /// The boards are Italian. A private resource context makes a capture on an English CI runner match the labels
    /// without changing the app's preferred language.
    /// </summary>
    internal static Func<string, string> ItalianTexts()
    {
        var manager = new ResourceManager();
        var context = manager.CreateResourceContext();
        context.QualifierValues["Language"] = "it-IT";
        var localized = manager.MainResourceMap.GetSubtree("Resources");
        return key => localized.GetValue(key, context).ValueAsString;
    }

    internal static bool TryLaunch(out Window? window, bool launchByDefault, bool liveSettings)
    {
        string[] args = Environment.GetCommandLineArgs();
        window = null;
        int parity = Array.IndexOf(args, "--parity");
        bool isParity = parity >= 0;
        int onboarding = Array.IndexOf(args, "--preview-onboarding");
        int organizeIndex = Array.IndexOf(args, "--preview-organize");
        int homeLayoutIndex = Array.IndexOf(args, "--preview-home-layout");
        int trayPanelIndex = Array.IndexOf(args, "--preview-tray-panel");
        int trayStatusIndex = Array.IndexOf(args, "--preview-tray-status");
        bool checkTrayControls = args.Contains("--check-tray-controls", StringComparer.Ordinal);
        bool launchQuickLook = args.Contains("--preview-quick-look", StringComparer.Ordinal);
        if (!isParity && onboarding < 0 && organizeIndex < 0 && homeLayoutIndex < 0 && trayPanelIndex < 0 && trayStatusIndex < 0 && !launchQuickLook && !checkTrayControls
            && !launchByDefault && !args.Contains("--preview-home", StringComparer.Ordinal)) return false;

        string? board = isParity && parity + 1 < args.Length ? args[parity + 1] : null;
        TrayStatus initialTrayStatus = TrayStatusForBoard(board);
        bool trayBoard = initialTrayStatus != TrayStatus.Ready || board is "WinTray" or "WinTrayDark" or "WinTrayExpanded" or "WinTrayExpandedDark"
            or "WinTrayGrid" or "WinTrayGridDark" or "WinTrayGridOpen";
        if (trayStatusIndex >= 0 &&
            (isParity || trayStatusIndex + 1 >= args.Length
                || !Enum.TryParse(args[trayStatusIndex + 1], ignoreCase: true, out initialTrayStatus) || !Enum.IsDefined(initialTrayStatus)))
            return InvalidLaunch("--preview-tray-status requires Ready, Syncing, Cancelling, Offline or Saver.");
        TrayPanelBoard panelMode = board switch
        {
            "WinTrayExpanded" or "WinTrayExpandedDark" => TrayPanelBoard.Expanded,
            "WinTrayGrid" or "WinTrayGridDark" => TrayPanelBoard.Grid,
            "WinTrayGridOpen" => TrayPanelBoard.GridOpen,
            _ => TrayPanelBoard.List,
        };
        if (trayPanelIndex >= 0)
        {
            if (isParity || trayPanelIndex + 1 >= args.Length
                || !Enum.TryParse(args[trayPanelIndex + 1], ignoreCase: true, out panelMode) || !Enum.IsDefined(panelMode))
                return InvalidLaunch("--preview-tray-panel requires List, Expanded, Grid or GridOpen.");
        }
        bool fullBoard = board == "WinPlayer";
        bool launchFullPlayer = fullBoard;
        int onboardingStep = board switch
        {
            "WinOnboarding1" or "WinOnboardingDark" => 1,
            "WinOnboarding2" => 2,
            "WinOnboarding3" => 3,
            _ => 0,
        };
        if (onboarding >= 0)
        {
            if (isParity) return InvalidLaunch("--preview-onboarding is for the interactive preview.");
            onboardingStep = 1;
            if (onboarding + 1 < args.Length && !args[onboarding + 1].StartsWith("--", StringComparison.Ordinal)
                && (!int.TryParse(args[onboarding + 1], out onboardingStep) || onboardingStep is < 1 or > 3))
                return InvalidLaunch("--preview-onboarding accepts an optional step between 1 and 3.");
        }
        var target = board switch
        {
            "WinHome" or "WinHomeDark" or "WinHomeStriscia" or "WinHomeStrisciaDark" or "WinHomeRighe" or "WinHomeGriglia"
                or "WinCourseMenu" => View.Home,
            "WinWatchlist" or "WinWatchlistDark" => View.Watchlist,
            "WinNews" or "WinNewsDark" => View.News,
            "WinCourse" or "WinCourseDark" or "WinCourseExcluded" or "WinCourseRename" or "WinCourseTrash" or "WinCourseCtx"
                or "WinCourseDrag" or "WinCourseOrganized" or "WinCourseOrganizedDark"
                or "WinSheetOrganize" or "WinOrganize2" or "WinOrganize3" or "WinOrganize4"
                or "WinQuickLook" or "WinQuickLookDark" => View.Course,
            "WinSettings" or "WinSettingsDark" or "WinSettingsAspetto" => View.Settings,
            "WinLecture" or "WinLectureDark" or "WinPlayer" => View.Lecture,
            _ => (View?)null,
        };
        if (isParity && target is null && !trayBoard && onboardingStep == 0)
            return InvalidLaunch("Unknown parity board. Supported pages: WinHome, WinWatchlist, WinNews, WinCourse, WinSettings, WinTray, WinLecture, WinPlayer and WinOnboarding.");

        bool checkTray = args.Contains("--check-tray", StringComparer.Ordinal);
        int screenshot = Array.IndexOf(args, "--snapshot");
        string? snapshotPath = screenshot >= 0 && screenshot + 1 < args.Length ? args[screenshot + 1] : null;
        if ((isParity || screenshot >= 0 || trayPanelIndex >= 0)
            && !string.Equals(Path.GetExtension(snapshotPath), ".png", StringComparison.OrdinalIgnoreCase))
            return InvalidLaunch("--snapshot requires a PNG file path.");
        if ((isParity || trayPanelIndex >= 0) && checkTray) return InvalidLaunch("--check-tray launches the interactive shell.");
        int sizeIndex = Array.IndexOf(args, "--preview-size");
        SizeInt32? previewSize = null;
        if (sizeIndex >= 0)
        {
            string[] dimensions = sizeIndex + 1 < args.Length ? args[sizeIndex + 1].Split('x') : [];
            if (isParity || dimensions.Length != 2 || !int.TryParse(dimensions[0], out int w) || !int.TryParse(dimensions[1], out int h)
                || w < (trayPanelIndex >= 0 ? 260 : 360) || h < (trayPanelIndex >= 0 ? 270 : 300))
                return InvalidLaunch("--preview-size expects width x height in DIPs (for example 640x480) on an interactive preview.");
            previewSize = new SizeInt32(w, h);
        }
        int pageIndex = Array.IndexOf(args, "--preview-page");
        if (pageIndex >= 0)
        {
            string? page = pageIndex + 1 < args.Length ? args[pageIndex + 1] : null;
            launchFullPlayer = string.Equals(page, "Player", StringComparison.OrdinalIgnoreCase);
            if (isParity || onboardingStep > 0) return InvalidLaunch("--preview-page requires the main interactive preview.");
            if (launchFullPlayer) target = View.Lecture;
            else if (Enum.TryParse(page, ignoreCase: true, out View view) && Enum.IsDefined(view)) target = view;
            else return InvalidLaunch("--preview-page requires Home, Watchlist, News, Course, Settings, Lecture or Player.");
        }
        bool useContractFixture = args.Contains("--contract-fixture", StringComparer.Ordinal);
        if (isParity && useContractFixture) return InvalidLaunch("--parity reads the selected board's fixture.");

        var materialsVariant = board switch
        {
            "WinCourseExcluded" => CourseMaterialsBoard.Excluded,
            "WinCourseRename" => CourseMaterialsBoard.Rename,
            "WinCourseTrash" => CourseMaterialsBoard.Trash,
            "WinCourseDrag" => CourseMaterialsBoard.Drag,
            "WinCourseOrganized" or "WinCourseOrganizedDark" => CourseMaterialsBoard.Organized,
            _ => CourseMaterialsBoard.Default,
        };
        int materialsIndex = Array.IndexOf(args, "--preview-materials");
        if (materialsIndex >= 0)
        {
            string? mode = materialsIndex + 1 < args.Length ? args[materialsIndex + 1] : null;
            if (isParity || onboardingStep > 0 || !Enum.TryParse(mode, ignoreCase: true, out materialsVariant) || !Enum.IsDefined(materialsVariant))
                return InvalidLaunch("--preview-materials requires Excluded, Rename, Trash, Drag, Organized or Default in the main interactive preview.");
            target = View.Course;
        }
        var menuVariant = board switch { "WinCourseMenu" => CourseMenuBoard.Course, "WinCourseCtx" => CourseMenuBoard.File, _ => CourseMenuBoard.None };
        int menuIndex = Array.IndexOf(args, "--preview-menu");
        if (menuIndex >= 0)
        {
            string? mode = menuIndex + 1 < args.Length ? args[menuIndex + 1] : null;
            if (isParity || onboardingStep > 0 || !Enum.TryParse(mode, ignoreCase: true, out menuVariant) || menuVariant is not (CourseMenuBoard.Course or CourseMenuBoard.File))
                return InvalidLaunch("--preview-menu requires Course or File in the main interactive preview.");
            target = menuVariant == CourseMenuBoard.Course ? View.Home : View.Course;
        }
        int organizeStep = board switch { "WinSheetOrganize" => 1, "WinOrganize2" => 2, "WinOrganize3" => 3, "WinOrganize4" => 4, _ => 0 };
        if (organizeIndex >= 0)
        {
            if (isParity || onboardingStep > 0 || organizeIndex + 1 >= args.Length
                || !int.TryParse(args[organizeIndex + 1], out organizeStep) || organizeStep is < 1 or > 4)
                return InvalidLaunch("--preview-organize requires a step between 1 and 4 in the main interactive preview.");
            target = View.Course;
        }
        if (launchQuickLook)
        {
            if (isParity || onboardingStep > 0 || organizeStep > 0)
                return InvalidLaunch("--preview-quick-look requires the main interactive preview.");
            target = View.Course;
        }
        ElementTheme preferredTheme = args.Contains("--dark", StringComparer.Ordinal) ? ElementTheme.Dark
            : isParity || snapshotPath is not null ? ElementTheme.Default : SavedPreviewTheme();
        bool dark = isParity ? board is "WinCourseExcluded" or "WinOrganize3" or "WinTraySaver" || board?.EndsWith("Dark", StringComparison.Ordinal) == true
            : preferredTheme == ElementTheme.Dark || (preferredTheme == ElementTheme.Default && Application.Current.RequestedTheme == ApplicationTheme.Dark);
        HomeLayoutMode layout = board switch
        {
            "WinHomeStriscia" or "WinHomeStrisciaDark" => HomeLayoutMode.Strip,
            "WinHomeRighe" => HomeLayoutMode.Rows,
            "WinHomeGriglia" => HomeLayoutMode.Grid,
            _ => isParity || snapshotPath is not null ? HomeLayoutMode.Column : SavedHomeLayout(),
        };
        if (homeLayoutIndex >= 0)
        {
            if (isParity || onboardingStep > 0 || organizeStep > 0 || launchQuickLook || homeLayoutIndex + 1 >= args.Length
                || !Enum.TryParse(args[homeLayoutIndex + 1], ignoreCase: true, out layout) || !Enum.IsDefined(layout))
                return InvalidLaunch("--preview-home-layout requires Column, Strip, Rows or Grid in the main interactive preview.");
            target = View.Home;
        }
        var preview = new HomePreview(dark, useContractFixture, isParity)
        {
            parityCourseSelection = board is "WinCourse" or "WinCourseDark",
            courseMaterialsBoard = materialsVariant,
            courseMenuBoard = menuVariant,
            initialOrganizeStep = organizeStep,
            initialQuickLook = launchQuickLook || board is "WinQuickLook" or "WinQuickLookDark",
            homeLayout = layout,
            persistHomeLayout = !isParity && snapshotPath is null && homeLayoutIndex < 0,
            useExportedArtworkFallback = isParity,
            settingsTab = board == "WinSettingsAspetto" ? 1 : 0,
            previewTheme = preferredTheme,
            persistPreviewTheme = !isParity && snapshotPath is null && !args.Contains("--dark", StringComparer.Ordinal),
            useLiveSettings = liveSettings,
            trayStatus = initialTrayStatus,
            capturePlayer = snapshotPath is not null,
        };
        if (onboardingStep > 0)
        {
            if (checkTray) return InvalidLaunch("--check-tray requires the main preview.");
            window = preview.LaunchOnboarding(onboardingStep, isParity, snapshotPath, previewSize, args.Contains("--check-preview", StringComparer.Ordinal));
            return true;
        }
        if (trayBoard || trayPanelIndex >= 0)
        {
            preview.trayGrid = panelMode is TrayPanelBoard.Grid or TrayPanelBoard.GridOpen;
            if (panelMode is TrayPanelBoard.Expanded or TrayPanelBoard.GridOpen)
                preview.expandedTrayCourse = board == "WinTrayExpandedDark" ? 104 : 102;
            var trayWindow = new Window { Title = preview.S("beepbar_34eb1f") };
            var panel = preview.BuildTrayPanel(_ => { }, trayWindow.Close);
            panel.Width = previewSize?.Width ?? PreviewTrayHost.PanelWidth;
            panel.Height = previewSize?.Height ?? (panelMode switch
            {
                TrayPanelBoard.Expanded => 695,
                TrayPanelBoard.Grid => 550,
                TrayPanelBoard.GridOpen => 677,
                _ => 588,
            });
            window = trayWindow;
            window.Content = panel;
            double panelScale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
            window.AppWindow.ResizeClient(new SizeInt32(
                (int)Math.Round(panel.Width * panelScale), (int)Math.Round(panel.Height * panelScale)));
            if (snapshotPath is not null) CaptureOnLoad(window, panel, snapshotPath, includeBounds: true);
            window.Activate();
            return true;
        }
        var root = preview.Build(target == View.Lecture ? View.Home : target ?? View.Home);
        if (snapshotPath is not null && !launchFullPlayer) preview.AddCapturedCaption(root);
        string title = preview.S("beepbar_34eb1f");
        if (launchByDefault && !isParity) title = $"{title} — {preview.S("preview_5419f1")}";
        window = new Window { Title = title, Content = root, ExtendsContentIntoTitleBar = true };
        if (snapshotPath is null) preview.WatchSystemTheme(window, root);
        preview.BindPreviewPlayback(window);
        preview.ConfigurePreviewChrome(window, root, capturing: snapshotPath is not null);
        window.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon", "BeepBar.ico"));
        var display = DisplayArea.GetFromWindowId(window.AppWindow.Id, DisplayAreaFallback.Primary);
        var area = display.WorkArea;
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
        double boardWidth = fullBoard ? 1440 : BoardWidth;
        double boardHeight = fullBoard ? 900 : BoardHeight;
        int width = (int)Math.Round((previewSize?.Width ?? boardWidth) * scale);
        int height = (int)Math.Round((previewSize?.Height ?? boardHeight) * scale);
        if (isParity)
        {
            // With a custom title bar, the WinUI root can extend past the Win32 client area.
            // Capture a fixed CSS-sized root so that the extra caption area does not change board geometry.
            root.Width = boardWidth;
            root.Height = boardHeight;
            root.HorizontalAlignment = HorizontalAlignment.Left;
            root.VerticalAlignment = VerticalAlignment.Top;
            window.AppWindow.ResizeClient(new SizeInt32(width, height));
        }
        else
        {
            width = Math.Min(width, area.Width);
            height = Math.Min(height, area.Height);
            window.AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
            if (window.AppWindow.Presenter is OverlappedPresenter presenter)
            {
                presenter.PreferredMinimumWidth = (int)Math.Round(360 * scale);
                presenter.PreferredMinimumHeight = (int)Math.Round(300 * scale);
            }
        }

        if (target == View.Lecture) preview.OpenSampleLecture(launchFullPlayer);
        if (preview.initialQuickLook) preview.OpenSampleQuickLook();
        if (snapshotPath is not null && !checkTray)
        {
            CaptureOnLoad(window, root, snapshotPath, includeBounds: isParity || previewSize is not null, async () =>
            {
                if (preview.liveSettingsLoad is { } settingsLoad) await settingsLoad;
                if (preview.paletteArtworkReady is { } paletteArtwork) await paletteArtwork.WaitAsync(TimeSpan.FromSeconds(8));
                if (args.Contains("--check-preview", StringComparer.Ordinal))
                {
                    preview.Select(View.Home);
                    await preview.CheckNavigationAndSearch();
                    preview.CheckLecturePreview();
                    preview.CheckMaterialFixtureEdits();
                }
                if (target == View.Lecture && preview.currentView != View.Lecture) preview.OpenSampleLecture(launchFullPlayer);
                else if (target is View view && preview.currentView != view) preview.Select(view);
            });
        }
        else
        {
            var tray = new PreviewTrayHost(window, preview.S, preview.BuildTrayPanel, preview.TrayShellIcon);
            bool attached = tray.Attach();
            if (checkTray)
            {
                if (!attached)
                {
                    window.Close();
                    return InvalidLaunch("Explorer did not accept the notification icon.");
                }
                window.DispatcherQueue.TryEnqueue(async () => await tray.CheckAndCapture(snapshotPath));
            }
            else if (checkTrayControls && attached)
                window.DispatcherQueue.TryEnqueue(tray.OpenForControlCheck);
        }
        window.Activate();
        return true;
    }

    private void BindPreviewPlayback(Window window)
    {
        previewWindow = window;
        window.AppWindow.Changed += (_, e) => { if (e.DidVisibilityChange) UpdatePlaybackClock(); };
        window.Closed += (_, _) =>
        {
            miniPlayer?.Close();
            playbackTimer?.Stop();
        };
    }

    internal static void CaptureOnLoad(Window window, FrameworkElement root, string path, bool includeBounds, Func<Task>? beforeCapture = null)
    {
        root.Loaded += Save;
        async void Save(object sender, RoutedEventArgs args)
        {
            root.Loaded -= Save;
            try
            {
                if (beforeCapture is not null) await beforeCapture();
                await PreviewCapture.Save(root, Path.GetFullPath(path), includeBounds);
            }
            catch (Exception error) { Console.Error.WriteLine(error); Environment.ExitCode = 1; }
            finally
            {
                // Hidden first. A window destroyed while it is active tells its TitleBar control so, which lets go of its input source
                // in the middle of the destruction, and Windows App SDK 2.7.2 stops the process (0xC0000602).
                window.AppWindow.Hide();
                window.Close();
            }
        }
    }

    private static bool InvalidLaunch(string message)
    {
        Console.Error.WriteLine(message);
        Environment.ExitCode = 2;
        Application.Current.Exit();
        return true;
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint hwnd);

    private Grid Build(View initialView)
    {
        navigation.Background = new SolidColorBrush(Colors.Transparent);
        navigation.Resources["NavigationViewContentBackground"] = Brush("BbLayerBrush");
        var home = Nav(S("home_e1cbe5"), Symbol.Home, View.Home, "nav.item[0]");
        navigation.MenuItems.Add(home);
        navigation.MenuItems.Add(Nav(S("watchlist_c24fbf"), Symbol.Bookmarks, View.Watchlist, "nav.item[1]",
            fixture.WatchlistCount ?? fixture.LessonRows.Count(lesson => lesson.InWatchlist)));
        var news = Nav(S("what_s_new_4e976d"), Symbol.Mail, View.News, "nav.item[2]", fixture.NewsCount ?? fixture.NewFilesTotal);
        if (fixture.ToResolve > 0)
        {
            var label = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            label.Children.Add(Text(S("what_s_new_4e976d"), "BbBodyTextStyle"));
            label.Children.Add(Badge(fixture.ToResolve.ToString(culture), "BbWarnBackgroundBrush", "BbWarnInkBrush"));
            news.Content = label;
            AutomationProperties.SetName(news, S("what_s_new_4e976d"));
        }
        navigation.MenuItems.Add(news);
        AddSection(S("courses_e69edf"), 0);
        int navIndex = 3;
        foreach (Course course in fixture.Cards)
        {
            var item = new NavigationViewItem
            {
                Tag = course.CourseId,
            };
            var label = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            var swatch = new Border { Background = Brush(CourseColor(course)), CornerRadius = Radius, Width = 22, Height = 22 };
            courseSwatches.Add(course.CourseId, swatch);
            label.Children.Add(swatch);
            label.Children.Add(Text(course.ShortName, "BbBodyTextStyle"));
            item.Content = label;
            if (course.NewFiles + course.Mark > 0) item.InfoBadge = new InfoBadge { Value = course.NewFiles + course.Mark, Background = Brush("BbNewBrush") };
            AutomationProperties.SetName(item, course.Name);
            AutomationProperties.SetAutomationId(item, $"nav.item[{navIndex++}]");
            item.ContextFlyout = MenuFlyoutWith(close => BuildCourseMenu(course, item, close));
            navigation.MenuItems.Add(item);
        }
        if (fixture.Unsynced is { Length: > 0 })
        {
            AddSection(S("not_synced_2daa6c"), 1);
            foreach (string course in fixture.Unsynced)
            {
                var item = new NavigationViewItem { Content = course, Icon = new FontIcon { Glyph = "\uE753" }, IsEnabled = false };
                AutomationProperties.SetAutomationId(item, $"nav.item[{navIndex++}]");
                navigation.MenuItems.Add(item);
            }
        }
        if (fixture.AccountName is not null)
        {
            var account = new PersonPicture { Initials = fixture.AccountInitials ?? string.Empty, Width = 36, Height = 36 };
            var settings = TrayButton(Symbol.Setting, S("settings_456822"), ShowSettings, 36);
            AutomationProperties.SetAutomationId(settings, "home.settings");
            var row = Row(account, fixture.AccountName, Format("updated_at_bb14b1", fixture.LastSync), settings);
            var footer = new Border
            {
                Child = row, Background = Brush("BbSurfaceBrush"), CornerRadius = Radius,
                Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(6),
            };
            AutomationProperties.SetAutomationId(footer, "nav.account");
            navigation.PaneFooter = footer;
        }

        AutomationProperties.SetName(search, search.PlaceholderText);
        AutomationProperties.SetAutomationId(search, "titlebar.search.input");
        search.TextChanged += (_, _) => { filter = search.Text.Trim(); Render(); };
        var header = pageHeader;
        AutomationProperties.SetAutomationId(header, "page.header");
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var headings = new StackPanel { Spacing = 4 };
        headings.Children.Add(pageTitle);
        headings.Children.Add(resultsTitle);
        resultsTitle.TextWrapping = TextWrapping.Wrap;
        header.Children.Add(headings);
        var commands = new Grid { VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < 5; i++) commands.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        commands.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        commands.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var sync = new Button { Content = S("sync_36d337"), IsEnabled = false, HorizontalAlignment = HorizontalAlignment.Left };
        if (fixture.LastSync is not null)
        {
            AutomationProperties.SetAutomationId(commands, "page.commandBar");
            courseToolbar.Visibility = courseMore.Visibility = Visibility.Collapsed;
            courseToolbar.Margin = courseMore.Margin = new Thickness(0, 0, 10, 0);
            commands.Children.Add(courseToolbar);
            Grid.SetColumn(courseMore, 2);
            commands.Children.Add(courseMore);
            homeLayoutPicker = BuildHomeLayoutPicker(fixture.ViewLabel ?? S("view_6d01e1"));
            Grid.SetColumn(homeLayoutPicker, 1);
            commands.Children.Add(homeLayoutPicker);
            var status = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 10, 0),
            };
            status.Children.Add(Text("●", "BbCaptionTextStyle", color: "BbOkInkBrush"));
            status.Children.Add(Text(Format("updated_at_bb14b1", fixture.LastSync), "BbCaptionTextStyle", secondary: true));
            Grid.SetColumn(status, 3);
            commands.Children.Add(status);
            Grid.SetColumn(sync, 4);
            commands.Children.Add(sync);
            Grid.SetColumn(commands, 1);
            header.Children.Add(commands);
        }
        else
        {
            homeLayoutPicker = BuildHomeLayoutPicker(S("view_6d01e1"));
            commands.Children.Add(homeLayoutPicker);
            Grid.SetColumn(commands, 1);
            header.Children.Add(commands);
        }
        header.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        header.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        header.SizeChanged += (_, e) =>
        {
            bool narrow = e.NewSize.Width < 540;
            courseToolbar.Visibility = currentView == View.Course && e.NewSize.Width >= 730 ? Visibility.Visible : Visibility.Collapsed;
            header.ColumnSpacing = narrow ? 0 : 12;
            Grid.SetRow(commands, narrow ? 1 : 0);
            Grid.SetColumn(commands, narrow ? 0 : 1);
            commands.Margin = new Thickness(0, narrow ? 8 : 0, 0, 0);
            bool wrapCommands = e.NewSize.Width < (currentView == View.Course ? 440 : 400);
            Grid.SetRow(sync, wrapCommands ? 1 : 0);
            Grid.SetColumn(sync, wrapCommands ? 1 : 4);
            commands.RowSpacing = wrapCommands ? 6 : 0;
        };

        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3, GridUnitType.Star) });
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.SizeChanged += (_, _) => PlacePanels();
        coursePanel.SizeChanged += (_, _) => PlacePanels();
        body.Children.Add(coursePanel);
        Grid.SetColumn(detailColumn, 1);
        detailColumn.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        detailColumn.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        detailColumn.ColumnDefinitions.Add(new ColumnDefinition());
        detailColumn.ColumnDefinitions.Add(new ColumnDefinition());
        detailColumn.Children.Add(lessonPanel);
        detailColumn.Children.Add(filePanel);
        body.Children.Add(detailColumn);

        var page = new StackPanel { Padding = new Thickness(20, 16, 20, 20) };
        page.Children.Add(header);
        page.Children.Add(body);
        page.Children.Add(secondaryPage);
        pageScroll = new ScrollViewer { Content = page, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        pageScroll.SizeChanged += (_, args) =>
        {
            watchlistPanel.MinHeight = Math.Max(0, args.NewSize.Height - 106);
            if (settingsPage is not null) settingsPage.Height = Math.Max(240, args.NewSize.Height - 36);
            UpdateHomeLayoutTiles();
        };
        navigation.Content = pageScroll;
        navigation.SelectionChanged += (_, args) =>
        {
            if (args.SelectedItem is NavigationViewItem item) NavigateTo(item);
        };
        navigation.ItemInvoked += (_, args) =>
        {
            if (currentView is View.Settings or View.Lecture && args.InvokedItemContainer is NavigationViewItem item) NavigateTo(item);
        };
        if (initialView == View.Settings) Select(View.Home);
        Select(initialView);
        Render();

        var title = new TitleBar
        {
            Height = CaptionHeight,
            Title = useLiveSettings ? $"{S("beepbar_34eb1f")} — {S("preview_5419f1")}" : S("beepbar_34eb1f"),
            IconSource = new ImageIconSource { ImageSource = new BitmapImage(PreviewIcon) },
            IsHitTestVisible = false,
        };
        var titleBar = new Grid { Height = CaptionHeight };
        titleBar.Children.Add(title);
        titleBar.Children.Add(BuildSearchTrigger());
        AutomationProperties.SetAutomationId(titleBar, "titlebar");
        var root = new Grid { Background = Brush("BbMicaBrush"), RequestedTheme = navigation.RequestedTheme };
        AutomationProperties.SetAutomationId(root, "window");
        bool compact = false;
        root.SizeChanged += (_, e) =>
        {
            double width = e.NewSize.Width;
            search.Width = Math.Clamp(width - 320, 104, 220);
            search.PlaceholderText = search.Width >= 220 ? S("search_courses_lessons_and_files_fdc523") : S("search_dd9969");
            bool useCompactPane = width < 1024;
            if (useCompactPane == compact) return;
            compact = useCompactPane;
            navigation.PaneDisplayMode = compact ? NavigationViewPaneDisplayMode.LeftCompact : NavigationViewPaneDisplayMode.Left;
            navigation.IsPaneToggleButtonVisible = compact;
            navigation.IsPaneOpen = !compact;
        };
        StyleCheckedToggles(root);
        // The default shows the window's shortcut (Ctrl+F) as a tooltip over everything inside it.
        root.KeyboardAcceleratorPlacementMode = Microsoft.UI.Xaml.Input.KeyboardAcceleratorPlacementMode.Hidden;
        var find = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.F, Modifiers = VirtualKeyModifiers.Control };
        find.Invoked += (_, args) =>
        {
            OpenSearch();
            args.Handled = true;
        };
        root.KeyboardAccelerators.Add(find);
        var add = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.N, Modifiers = VirtualKeyModifiers.Control };
        add.Invoked += async (_, args) =>
        {
            args.Handled = true;
            if (organizeLayer.Visibility != Visibility.Visible && !IsQuickLookOpen) await AddWebexLesson();
        };
        root.KeyboardAccelerators.Add(add);
        var settingsShortcut = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = (VirtualKey)0xbc, Modifiers = VirtualKeyModifiers.Control };
        settingsShortcut.Invoked += (_, args) =>
        {
            args.Handled = true;
            if (organizeLayer.Visibility != Visibility.Visible && !IsQuickLookOpen) ShowSettings();
        };
        root.KeyboardAccelerators.Add(settingsShortcut);
        var fullShortcut = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.F };
        fullShortcut.Invoked += (_, e) =>
        {
            if (IsQuickLookOpen || currentView != View.Lecture || Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(root.XamlRoot) is TextBox) return;
            e.Handled = true;
            if (fullPlayer.Visibility == Visibility.Visible) ExitFullPlayer(); else ShowFullPlayer();
        };
        root.KeyboardAccelerators.Add(fullShortcut);
        var exitFullShortcut = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.Escape };
        exitFullShortcut.Invoked += (_, e) =>
        {
            if (fullPlayer.Visibility != Visibility.Visible) return;
            e.Handled = true;
            ExitFullPlayer();
        };
        root.KeyboardAccelerators.Add(exitFullShortcut);
        var undoMaterialShortcut = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control };
        undoMaterialShortcut.Invoked += (_, e) =>
        {
            if (IsQuickLookOpen || organizeLayer.Visibility == Visibility.Visible || currentView != View.Course || courseFilter is not long id || editingMaterial is not null
                || Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(root.XamlRoot) is TextBox) return;
            e.Handled = UndoMaterialChange(courses[id]);
        };
        root.KeyboardAccelerators.Add(undoMaterialShortcut);
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        previewTint = BuildWindowTint();
        root.Children.Add(previewTint);
        root.Children.Add(titleBar);
        Grid.SetRow(navigation, 1);
        root.Children.Add(navigation);
        Grid.SetRow(materialFeedback, 1);
        root.Children.Add(materialFeedback);
        Grid.SetRowSpan(fullPlayer, 2);
        root.Children.Add(fullPlayer);
        AddCourseMenuCapture(root);
        AttachOrganizeLayer(root);
        AttachQuickLookLayer(root);
        return root;
    }

    private void AddSection(string title, int index)
    {
        var section = new NavigationViewItemHeader { Content = title };
        AutomationProperties.SetAutomationId(section, $"nav.section[{index}]");
        navigation.MenuItems.Add(section);
    }

    private void Render()
    {
        if (homeLayoutPicker is { } picker)
        {
            picker.IsEnabled = currentView == View.Home;
            picker.Visibility = currentView == View.Home || fixture.ViewLabel is not null ? Visibility.Visible : Visibility.Collapsed;
        }
        DrawCourseToolbar(currentView == View.Course && courseFilter is long courseId ? courses[courseId] : null);
        courseToolbar.Visibility = currentView == View.Course && pageHeader.ActualWidth >= 730 ? Visibility.Visible : Visibility.Collapsed;
        if (currentView != View.Course)
        {
            materialFeedback.Content = null;
            materialFeedback.Visibility = Visibility.Collapsed;
        }
        bool hasDedicatedPage = currentView != View.Home;
        pageHeader.Visibility = currentView == View.Settings ? Visibility.Collapsed : Visibility.Visible;
        pageHeader.Margin = new Thickness(0, 0, 0, currentView == View.Course ? 8
            : currentView == View.Home && homeLayout != HomeLayoutMode.Column ? 6 : 12);
        body.Visibility = hasDedicatedPage ? Visibility.Collapsed : Visibility.Visible;
        secondaryPage.Visibility = hasDedicatedPage ? Visibility.Visible : Visibility.Collapsed;
        if (hasDedicatedPage)
        {
            if (currentView == View.Watchlist) RenderWatchlist();
            else if (currentView == View.News) RenderNews();
            else if (currentView == View.Lecture) RenderLecture();
            else if (currentView == View.Settings)
            {
                settingsPage ??= BuildSettingsPreview();
                settingsPage.Height = Math.Max(240, (pageScroll?.ActualHeight ?? 740) - 36);
                secondaryPage.Content = settingsPage;
            }
            else if (courseFilter is long id)
            {
                var course = courses[id];
                resultsTitle.Text = course.Name;
                RenderCourse(course);
            }
            resultsTitle.Visibility = Visibility.Visible;
            return;
        }
        coursePanel.Visibility = currentView == View.Home ? Visibility.Visible : Visibility.Collapsed;
        PlacePanels();
        lessonPanel.Visibility = currentView == View.News ? Visibility.Collapsed : Visibility.Visible;
        filePanel.Visibility = currentView == View.Watchlist ? Visibility.Collapsed : Visibility.Visible;
        resultsTitle.Text = currentView == View.Home && filter.Length == 0
            ? $"{Day(fixture.Date, "dddd d MMMM")}{(fixture.Date is null ? "" : " · ")}{Count("lessons_to_watch_b3e20a", fixture.ToWatchTotal)} · {Count("new_files_4344f0", fixture.NewFilesTotal)}"
            : string.Empty;
        resultsTitle.Visibility = resultsTitle.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        lessonRows.Children.Clear();
        fileRows.Children.Clear();
        if (currentView == View.Home)
            RenderHomeCards(fixture.Cards.Where(c => Matches(c.Name, c.ShortName)).ToArray());

        foreach (Lesson lesson in fixture.LessonRows.Where(l => InCourse(l.CourseId) && Matches(l.Title, CourseName(l.CourseId))))
        {
            lessonRows.Children.Add(LessonRow(lesson));
        }
        ShowEmpty(lessonRows, "no_results_769bd0");

        if (currentView != View.Watchlist)
        {
            if (fixture.ToResolve > 0 && currentView == View.Home && filter.Length == 0)
            {
                var warning = new Border
                {
                    CornerRadius = Radius, Background = Brush("BbFill2Brush"), Padding = new Thickness(10, 8, 10, 8),
                    Child = Text($"●  {Count("file_to_resolve_3f1d61_other", fixture.ToResolve)} {S("choose_what_to_keep_2ffa54")}", "BbBodyTextStyle"),
                };
                AutomationProperties.SetAutomationId(warning, "home.newFiles.banner");
                fileRows.Children.Add(warning);
            }
            foreach (FileRow row in fixture.FileRows.Where(f => InCourse(f.CourseId) && Matches(f.File.Name, CourseName(f.CourseId))))
            {
                var leading = new SymbolIcon(Symbol.Document);
                var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                if (row.File.State == "new") trailing.Children.Add(Badge(S("new_373317"), "BbNewBackgroundBrush", "BbNewInkBrush"));
                if (row.File.Time is not null) trailing.Children.Add(Text(row.File.Time, "BbCaptionTextStyle", secondary: true));
                var item = Row(leading, row.File.Name, $"{CourseName(row.CourseId)} · {row.File.Folder}",
                    trailing);
                AutomationProperties.SetAutomationId(item, $"home.newFiles.row[{fileRows.Children.OfType<Grid>().Count()}]");
                fileRows.Children.Add(item);
            }
            ShowEmpty(fileRows, filter.Length == 0 ? "no_new_files_94188f" : "no_results_769bd0");
        }
    }

    private void PlacePanels()
    {
        bool hasCourses = currentView == View.Home;
        bool stack = hasCourses && body.ActualWidth is > 0 and < 700;
        bool strip = hasCourses && homeLayout == HomeLayoutMode.Strip;
        bool splitDetail = strip && !stack;
        body.ColumnDefinitions[0].Width = new GridLength(hasCourses ? 2 : 0, GridUnitType.Star);
        body.ColumnDefinitions[1].Width = new GridLength(stack ? 0 : 3, GridUnitType.Star);
        body.ColumnSpacing = hasCourses && !stack && !strip ? 12 : 0;
        body.RowSpacing = stack || strip ? 12 : 0;
        Grid.SetColumnSpan(coursePanel, strip ? 2 : 1);
        Grid.SetRow(detailColumn, stack || strip ? 1 : 0);
        Grid.SetColumn(detailColumn, stack || strip ? 0 : 1);
        Grid.SetColumnSpan(detailColumn, strip ? 2 : 1);
        detailColumn.RowSpacing = splitDetail ? 0 : 12;
        detailColumn.ColumnSpacing = splitDetail ? 12 : 0;
        detailColumn.ColumnDefinitions[1].Width = new GridLength(splitDetail ? 1 : 0, GridUnitType.Star);
        Grid.SetColumn(filePanel, splitDetail ? 1 : 0);
        Grid.SetRow(filePanel, splitDetail ? 0 : 1);
        SizeHomeLayoutPanels(stack, strip);
    }

    private void ShowEmpty(StackPanel panel, string key)
    {
        if (panel.Children.Count == 0) panel.Children.Add(Text(S(key), "BbBodyTextStyle", secondary: true));
    }

    private Border CourseCard(Course course, int index)
    {
        string color = CourseColor(course);
        var tile = new Border { Width = 44, Height = 44, VerticalAlignment = VerticalAlignment.Center };
        tile.Background = Brush(color);
        tile.CornerRadius = Radius;
        var newLessons = course.Mark == 0 ? null : Badge($"● {Count("new_03adbb", course.Mark)}", "BbNewBackgroundBrush", "BbNewInkBrush");
        string caption = course.HoursLeft > 0 ? Format("to_watch_h_99a75e", course.ToWatch, course.HoursLeft) : Count("to_watch_bb659b", course.ToWatch);
        var cardBody = new StackPanel { Spacing = 7 };
        var header = new Button
        {
            Content = Row(tile, course.CourseId == 103 ? course.Name : course.ShortName, caption, newLessons, rowHeight: 44, inset: 0),
            Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(), Padding = new Thickness(),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetAutomationId(header, $"home.course.open[{index}]");
        AutomationProperties.SetName(header, course.Name);
        header.Click += (_, _) => SelectCourse(course.CourseId);
        cardBody.Children.Add(header);
        if (course.Histogram.Length != 0)
        {
            var progress = new Grid { ColumnSpacing = 6 };
            progress.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            progress.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            progress.Children.Add(BuildHistogram(course, 20));
            var status = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            if (course.Status is not null)
            {
                var (key, ink) = CourseStatus(course.Status);
                status.Children.Add(Text("●", "BbCaptionTextStyle", color: ink));
                status.Children.Add(Text(S(key), "BbCaptionStrongTextStyle", secondary: true));
            }
            if (course.NewFiles > 0) status.Children.Add(Badge(Count("files_edab2b", course.NewFiles), "BbSurface2Brush", "BbLabelBrush"));
            Grid.SetColumn(status, 1);
            progress.Children.Add(status);
            cardBody.Children.Add(progress);
        }
        if (course.NextTitle is not null)
        {
            var next = new Grid { ColumnSpacing = 6 };
            next.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            next.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var playNext = new Button
            {
                Background = Brush("BbSurface2Brush"), CornerRadius = Radius, Padding = new Thickness(8, 0, 8, 0), Height = 36,
                BorderThickness = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Content = Row(PreviewPlayGlyph(Brush(color)), $"L{course.NextNumber} · {course.NextTitle}", null,
                    Text(course.NextProgress > 0 ? $"{course.NextProgress}%" : Duration(course.NextMinutes), "BbCaptionTextStyle", secondary: true), rowHeight: 36, inset: 0),
            };
            AutomationProperties.SetName(playNext, Format("resume_e7115f", course.NextTitle));
            playNext.Click += (_, _) => OpenHomeNextLesson(course);
            next.Children.Add(playNext);
            var attended = Badge($"✓ {S("in_class_ebe6a9")}", "BbOkBackgroundBrush", "BbOkInkBrush");
            Grid.SetColumn(attended, 1);
            next.Children.Add(attended);
            cardBody.Children.Add(next);
        }

        // win.css .pcard overlays the course color at 17% → 5%, with a 22% tinted border.
        var tint = ((SolidColorBrush)Brush(color)).Color;
        var background = ((SolidColorBrush)Brush("BbLayerSolidBrush")).Color;
        var gradient = new LinearGradientBrush { StartPoint = new Windows.Foundation.Point(0, 0), EndPoint = new Windows.Foundation.Point(1, 1) };
        gradient.GradientStops.Add(new GradientStop { Offset = 0, Color = Blend(background, tint, .17) });
        gradient.GradientStops.Add(new GradientStop { Offset = 1, Color = Blend(background, tint, .05) });
        var card = new Border
        {
            Child = cardBody, Padding = new Thickness(12), CornerRadius = Radius, Background = gradient,
            BorderThickness = new Thickness(1), BorderBrush = new SolidColorBrush(Blend(background, tint, .22)),
        };
        AutomationProperties.SetAutomationId(card, $"home.course[{index}]");
        return card;
    }

    private static Windows.UI.Color Blend(Windows.UI.Color surface, Windows.UI.Color tint, double strength)
    {
        byte Channel(byte source, byte target) => (byte)Math.Round(source + (target - source) * strength);
        return new Windows.UI.Color
        {
            A = surface.A, R = Channel(surface.R, tint.R), G = Channel(surface.G, tint.G), B = Channel(surface.B, tint.B),
        };
    }

    private Grid LessonRow(Lesson lesson)
    {
        FrameworkElement check = lesson.CheckboxVisible
            ? new CheckBox { IsChecked = lesson.IsDone, IsEnabled = lesson.CheckboxEnabled, MinWidth = 0, Padding = new Thickness(0) }
            : new Border { Width = 20 };
        AutomationProperties.SetName(check, lesson.Title);
        var leading = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        leading.Children.Add(check);
        if (courses.TryGetValue(lesson.CourseId, out var course))
        {
            var chip = Badge(course.ShortName, "BbFill2Brush", CourseColor(course));
            chip.MinWidth = 50;
            leading.Children.Add(chip);
        }
        string? detail = lesson.Day is null ? null : $"{(lesson.IsNew ? $"{S("new_d7294b")} · " : "")}{Day(lesson.Day, "ddd d MMM")}";
        var item = Row(leading, $"{lesson.Kind} {lesson.Number} · {lesson.Title}", detail,
            Text(Duration(lesson.Minutes), "BbCaptionTextStyle", secondary: true));
        AutomationProperties.SetAutomationId(item, $"home.toWatch.row[{lessonRows.Children.Count}]");
        return item;
    }

    private bool InCourse(long id) => courseFilter is null || courseFilter == id;
    private bool Matches(params string[] values) => filter.Length == 0 || values.Any(value =>
        culture.CompareInfo.IndexOf(value, filter, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0);
    private string CourseName(long id) => courses.TryGetValue(id, out var course) ? course.ShortName : string.Empty;
    private string S(string key) => getString(key);
    private string Count(string key, int value) => string.Format(culture, S(key), value);
    private string Format(string key, params object?[] values) => string.Format(culture, S(key), values);
    private Grid BuildHistogram(Course course, double height)
    {
        var bars = new Grid { ColumnSpacing = 2, Height = height, VerticalAlignment = VerticalAlignment.Center };
        var radius = new CornerRadius(Radius.TopLeft / 4);
        Brush color = Brush(CourseColor(course));
        foreach (Segment segment in course.Histogram)
        {
            var bar = new Grid
            {
                Children =
                {
                    new Border { Background = Brush("BbFill2Brush"), CornerRadius = radius, Height = height },
                    new Border
                    {
                        VerticalAlignment = VerticalAlignment.Bottom,
                        Height = segment.IsNew ? height : height * segment.Watched,
                        BorderBrush = segment.IsNew ? Brush("BbNewBrush") : null,
                        BorderThickness = new Thickness(segment.IsNew ? 1 : 0),
                        Background = segment.IsNew ? null : color, CornerRadius = radius,
                    },
                },
            };
            Grid.SetColumn(bar, bars.ColumnDefinitions.Count);
            bars.ColumnDefinitions.Add(new ColumnDefinition());
            bars.Children.Add(bar);
        }
        bars.SizeChanged += (_, _) =>
        {
            // Layout rounding can take a pixel from a bar, and a radius over half its size draws a point.
            double pixel = 1 / (bars.XamlRoot?.RasterizationScale ?? 1);
            foreach (Grid bar in bars.Children)
                foreach (Border part in bar.Children)
                    part.CornerRadius = new CornerRadius(Math.Clamp((Math.Min(bar.ActualWidth, part.Height) - pixel) / 2, 0, radius.TopLeft));
        };
        return bars;
    }

    /// <summary>
    /// A thin bar with round ends. WinUI draws a radius over half the height as a point, not as a semicircle, and a
    /// parent's rounded clip has jagged edges: the fill lies over the background instead of inside it.
    /// </summary>
    private Grid ProgressTrack(double percent, string color, double height = 4)
    {
        var round = new CornerRadius(height / 2);
        percent = Math.Clamp(percent, 0, 100);
        var track = new Grid { Height = height, VerticalAlignment = VerticalAlignment.Center };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(percent, GridUnitType.Star), MinWidth = percent > 0 ? height : 0 });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100 - percent, GridUnitType.Star) });
        var background = new Border { Background = Brush("BbFill2Brush"), CornerRadius = round };
        Grid.SetColumnSpan(background, 2);
        track.Children.Add(background);
        track.Children.Add(new Border { Background = Brush(color), CornerRadius = round });
        AutomationProperties.SetName(track, $"{percent:0}%");
        return track;
    }

    /// <summary>A caption beside a subtitle, on the same baseline.</summary>
    private TextBlock SubtitleCaption(string text)
    {
        var caption = Text(text, "BbCaptionTextStyle", secondary: true);
        caption.VerticalAlignment = VerticalAlignment.Bottom;
        caption.Margin = new Thickness(0, 0, 0, 3);
        return caption;
    }

    private readonly SolidColorBrush clear = new(Microsoft.UI.Colors.Transparent);

    /// <summary>The selected segment: lighter than its track in both themes (the dark boards use a slightly stronger white).</summary>
    private Brush SelectedSegment => Brush("BbControlHoverBrush");

    /// <summary>The shared track behind mutually exclusive segments.</summary>
    private StackPanel SegmentTrack() => new()
    {
        Orientation = Orientation.Horizontal, Spacing = 2, Padding = new Thickness(3),
        Background = Brush("BbFill2Brush"), CornerRadius = Radius, HorizontalAlignment = HorizontalAlignment.Left,
    };

    /// <summary>The boards mark a selection with a light surface; the WinUI default fills it with the accent, dark under dark text.</summary>
    private void StyleCheckedToggles(FrameworkElement scope)
    {
        foreach (string state in new[] { "", "PointerOver", "Pressed" })
        {
            scope.Resources[$"ToggleButtonBackgroundChecked{state}"] = SelectedSegment;
            scope.Resources[$"ToggleButtonForegroundChecked{state}"] = Brush("BbLabelBrush");
            scope.Resources[$"ToggleButtonBorderBrushChecked{state}"] = Brush("BbHairlineBrush");
        }
    }

    private string CourseColor(Course course) => $"BbCourse{courseHues.GetValueOrDefault(course.CourseId, course.HueIndex) % 10 + 1:00}Brush";

    private static (string Key, string Ink) CourseStatus(string status) => status switch
    {
        "behind" => ("behind_78b327", "BbBadInkBrush"),
        "aBitBehind" => ("a_bit_behind_159a25", "BbWarnInkBrush"),
        "almostCaughtUp" => ("almost_caught_up_cc5166", "BbOkInkBrush"),
        _ => ("caught_up_6d0c8c", "BbOkInkBrush"),
    };
    private string Day(DateOnly? date, string format) => date?.ToString(format, culture) ?? string.Empty;
    private static string Duration(int minutes) => $"{minutes / 60} h {minutes % 60:00}";
    private static CornerRadius Radius => (CornerRadius)Application.Current.Resources["BbRadiusOverlay"];

    private static NavigationViewItem Nav(string label, Symbol icon, View view, string id, int count = 0)
    {
        var item = new NavigationViewItem { Content = label, Icon = new SymbolIcon(icon), Tag = view };
        if (count > 0) item.InfoBadge = new InfoBadge { Value = count };
        AutomationProperties.SetAutomationId(item, id);
        return item;
    }

    private void Select(View view)
    {
        if (view == View.Course) SelectCourse(fixture.Cards[0].CourseId);
        else if (view == View.Settings) ShowSettings();
        else SelectNavigationItem(view);
    }

    private void SelectNavigationItem(object tag)
    {
        var target = navigation.MenuItems.OfType<NavigationViewItem>().First(item => Equals(item.Tag, tag));
        if (ReferenceEquals(navigation.SelectedItem, target)) NavigateTo(target);
        else navigation.SelectedItem = target;
    }

    private void NavigateTo(NavigationViewItem item)
    {
        if (currentView == View.Lecture) LeaveLecture();
        courseFilter = item.Tag is long id ? id : null;
        currentView = item.Tag is View view ? view : View.Course;
        pageTitle.Text = currentView switch
        {
            View.Course when courseFilter is long selected => courses[selected].ShortName,
            View.Watchlist => S("watchlist_c24fbf"),
            View.News => S("what_s_new_4e976d"),
            _ => S("home_e1cbe5"),
        };
        pageScroll?.ChangeView(null, 0, null, disableAnimation: true);
        Render();
    }

    private void ShowSettings()
    {
        if (currentView == View.Lecture) LeaveLecture();
        currentView = View.Settings;
        pageScroll?.ChangeView(null, 0, null, disableAnimation: true);
        Render();
    }

    private Border Panel(string title, StackPanel contents, int index, string? subtitle = null, FrameworkElement? action = null)
    {
        var stack = new StackPanel { Spacing = 10 };
        var top = new Grid { ColumnSpacing = 8, MinHeight = 32 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var heading = Text(title, "BbSubtitleTextStyle");
        heading.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetAutomationId(heading, $"home.pane.title[{index}]");
        AutomationProperties.SetAutomationId(top, $"home.pane.header[{index}]");
        if (subtitle is not null)
        {
            heading.Text = string.Empty;
            heading.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = title });
            heading.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
            {
                Text = "\u2002\u2009" + subtitle,
                FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"],
                FontWeight = (Windows.UI.Text.FontWeight)Application.Current.Resources["BbTypeCaptionWeight"],
                Foreground = Brush("BbSecondaryBrush"),
            });
        }
        top.Children.Add(heading);
        if (action is not null) { Grid.SetColumn(action, 1); top.Children.Add(action); }
        stack.Children.Add(top);
        stack.Children.Add(contents);
        var panel = new Border { Child = stack, Padding = new Thickness(14), BorderThickness = new Thickness(1), VerticalAlignment = VerticalAlignment.Top };
        panel.Background = Brush("BbSurfaceBrush");
        panel.BorderBrush = Brush("BbHairlineBrush");
        panel.CornerRadius = Radius;
        AutomationProperties.SetAutomationId(panel, $"home.pane[{index}]");
        return panel;
    }

    private Border Badge(string text, string background, string foreground) => new()
    {
        Background = Brush(background), CornerRadius = (CornerRadius)Application.Current.Resources["BbRadiusControl"],
        Padding = new Thickness(6, 2, 6, 2), VerticalAlignment = VerticalAlignment.Center,
        Child = CenteredBadgeText(text, foreground),
    };

    private TextBlock CenteredBadgeText(string text, string foreground)
    {
        var label = Text(text, "BbCaptionStrongTextStyle", color: foreground);
        label.TextAlignment = TextAlignment.Center;
        label.VerticalAlignment = VerticalAlignment.Center;
        return label;
    }

    private Border Surface(FrameworkElement content, string id, Thickness? padding = null)
    {
        var panel = new Border
        {
            Child = content, Padding = padding ?? new Thickness(16), BorderThickness = new Thickness(1),
            Background = Brush("BbSurfaceBrush"), BorderBrush = Brush("BbHairlineBrush"), CornerRadius = Radius,
        };
        AutomationProperties.SetAutomationId(panel, id);
        return panel;
    }

    private Border CourseChip(long courseId)
    {
        var chip = courses.TryGetValue(courseId, out var course)
            ? Badge(course.ShortName, "BbFill2Brush", CourseColor(course))
            : Badge(S("lessons_fd7e5a"), "BbFill2Brush", "BbSecondaryBrush");
        if (course is not null)
        {
            var tint = ((SolidColorBrush)Brush(CourseColor(course))).Color;
            tint.A = 30;
            chip.Background = new SolidColorBrush(tint);
        }
        chip.MinWidth = 52;
        return chip;
    }

    private Grid Row(FrameworkElement leading, string title, string? detail, FrameworkElement? trailing = null, double rowHeight = 42, double inset = 5)
    {
        var row = new Grid { ColumnSpacing = 9, Padding = new Thickness(0, inset, 0, inset), MinHeight = rowHeight };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        leading.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(leading);
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(Text(title, "BbBodyStrongTextStyle"));
        if (detail is not null) words.Children.Add(Text(detail, "BbCaptionTextStyle", secondary: true));
        Grid.SetColumn(words, 1);
        row.Children.Add(words);
        if (trailing is not null)
        {
            trailing.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(trailing, 2);
            row.Children.Add(trailing);
        }
        return row;
    }

    private TextBlock Text(string text, string style, bool secondary = false, string? color = null)
    {
        var block = new TextBlock { Text = text, TextTrimming = TextTrimming.CharacterEllipsis };
        block.Style = (Style)Application.Current.Resources[style];
        block.Foreground = Brush(color ?? (secondary ? "BbSecondaryBrush" : "BbLabelBrush"));
        return block;
    }

    private async Task CheckNavigationAndSearch()
    {
        var home = navigation.SelectedItem;
        long id = fixture.Cards[0].CourseId;
        navigation.SelectedItem = navigation.MenuItems.OfType<NavigationViewItem>().First(item => Equals(item.Tag, id));
        if (courseFilter != id || pageTitle.Text != courses[id].ShortName || !ReferenceEquals(secondaryPage.Content, coursePage) || coursePage.Children.Count != 2)
            throw new InvalidOperationException("Home preview did not navigate to the selected course.");

        navigation.SelectedItem = home;
        OpenSearch();
        try
        {
            await SetSearchForCheck(fixture.FileRows[0].File.Name).WaitAsync(TimeSpan.FromSeconds(4));
            var filtered = fileRows.Children.OfType<Grid>().SingleOrDefault();
            if (courseFilter is not null || filtered is null || AutomationProperties.GetAutomationId(filtered) != "home.newFiles.row[0]")
                throw new InvalidOperationException("Home preview did not filter the file rows.");
            await SetSearchForCheck(string.Empty).WaitAsync(TimeSpan.FromSeconds(4));
            if (fileRows.Children.OfType<Grid>().Count() != fixture.FileRows.Length)
                throw new InvalidOperationException("Home preview did not reset the search.");
        }
        finally { searchFlyout?.Hide(); }

        Select(View.Watchlist);
        if (!ReferenceEquals(secondaryPage.Content, watchlistPanel) || watchlistRows.Children.Count != 3)
            throw new InvalidOperationException("Watchlist did not render the three board groups.");
        SetWatchlistDone(watchlist[0].Id, true);
        if (lastCompletedLesson?.Id != watchlist[0].Id || watchlistRows.Children[0] is not InfoBar)
            throw new InvalidOperationException("Watchlist did not show an undo after marking the lesson done.");
        SetWatchlistDone(watchlist[0].Id, false);
        if (completedLessons.Count != 0 || lastCompletedLesson is not null)
            throw new InvalidOperationException("Watchlist did not undo the lesson change.");
        if (!ValidWebexLink("https://example.webex.com/recording") || ValidWebexLink("https://webex.com.example.invalid/recording"))
            throw new InvalidOperationException("Watchlist accepted an unexpected recording link.");

        Select(View.News);
        ChangeNewsFilter(NewsFilter.Choices);
        if (newsCards.Children.Count != PendingChoices.Length)
            throw new InvalidOperationException("News did not display the choices in its dedicated filter.");
        await ResolvePreviewChoice(PendingChoices[0], 0);
        if (newsCards.Children.Count != PendingChoices.Length - 1 || previewChoices[PendingChoices[0].Id] != 0)
            throw new InvalidOperationException("News did not store only the explicitly selected demo choice.");
        previewChoices.Clear();
        ChangeNewsFilter(NewsFilter.Lessons);
        if (newsCards.Visibility != Visibility.Collapsed || newsRows.Children.Count != 4)
            throw new InvalidOperationException("News did not filter the activity to recordings.");
        ChangeNewsFilter(NewsFilter.All);
        Select(View.Home);
    }

    private Task SetSearchForCheck(string query)
    {
        var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        void OnChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
        {
            if (filter != query) return;
            sender.TextChanged -= OnChanged;
            changed.TrySetResult();
        }
        search.TextChanged += OnChanged;
        search.Text = query;
        return changed.Task;
    }

    // View-only projection. The strict live contract remains owned by Core.Interop.
    private sealed record HomeFixture(Course[] Cards, Lesson[] LessonRows, FileRow[] FileRows, int ToWatchTotal, int NewFilesTotal,
        int HoursTotal, int ToResolve, DateOnly? Date, string? LastSync, string? AccountName, string? AccountInitials, string[]? Unsynced,
        int? WatchlistCount, int? NewsCount, string? ViewLabel);
    private sealed record Course(long CourseId, string ShortName, string Name, int HueIndex, int ToWatch, int HoursLeft, int NewFiles, Segment[] Histogram,
        int Mark, int NextNumber, string? NextTitle, int NextMinutes, int NextProgress, string? Status);
    private sealed record Segment(double Watched, bool IsNew);
    private sealed record Lesson(long CourseId, int Number, string Title, string Kind, int Minutes, bool CheckboxVisible, bool CheckboxEnabled, bool IsDone,
        bool InWatchlist, DateOnly? Day, bool IsNew);
    private sealed record FileRow(long CourseId, Material File);
    private sealed record Material(string Name, string Folder, string State, string? Time);
}
#endif
