using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>What a page gets from the app, here with a fixed state: the engine, the time and the texts.</summary>
internal sealed record ParityContext(Engine Engine, TimeProvider Time, Func<string, string> Text, Dictionary<(int Model, long Argument), string> Documents)
{
    /// <summary>What --check-preview does with the page before the capture.</summary>
    public Func<Task>? Check { get; set; }
    /// <summary>What the engine does with a choice; it accepts every one when null.</summary>
    public Func<string, int, int>? Resolve { get; set; }
    /// <summary>What the engine does with a command of the folders; it accepts every one when null.</summary>
    public Func<string, object?[], int>? Folders { get; set; }
    /// <summary>What the engine does with a language; it accepts every one when null.</summary>
    public Func<string, int>? SetLanguage { get; set; }
    public Func<string, int>? SetSite { get; set; }
    /// <summary>What has to happen once the page is on screen, before the capture.</summary>
    public Func<Task>? Ready { get; set; }
    /// <summary>What a page that is a whole window does with it.</summary>
    public Action<Window>? Attach { get; set; }
    /// <summary>The Moodle pictures the engine has loaded.</summary>
    public Dictionary<long, byte[]> Images { get; init; } = [];
}

/// <summary>
/// "--parity BOARD --snapshot FILE.png" for the pages of the real app (#477): the engine is a fixture, everything above
/// it is the code that ships. Boards that are not listed here are still drawn by <see cref="HomePreview"/>; a page
/// moves over when its screen is built. Debug builds only: the project leaves this folder out of a release.
/// </summary>
internal static partial class ParityHarness
{
    /// <param name="State">The board in Fixtures.json; its own when null.</param>
    /// <param name="Fits">The page chooses its height, up to <paramref name="Height"/>.</param>
    /// <param name="IsContrast">With the colours that code draws in a contrast theme (#850). They are the system colours of the computer, and what
    /// WinUI draws itself keeps Light or Dark: only Windows can give a contrast theme to that.</param>
    private sealed record Page(Func<ParityContext, FrameworkElement> Build, double Width, double Height, bool Dark = false, string? State = null, bool Fits = false, bool IsContrast = false);

    private static readonly Dictionary<string, Page> Pages = new(StringComparer.Ordinal)
    {
        ["SelfTest"] = new(SelfTestPage.Build, 400, 300),
        ["WinHome"] = Shell(),
        ["WinHomeDark"] = Shell(dark: true, state: "WinHome"),
        ["WinHomeNoNew"] = Shell(),
        // No mockup has them: not in parity-app-boards.txt.
        ["WinHomeContrast"] = Shell(state: "WinHome") with { IsContrast = true },
        ["HomeMosaicContrast"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic) with { IsContrast = true },
        ["WinCourseContrast"] = Shell(state: "WinCourse", page: ShellPage.Course(101)) with { IsContrast = true },
        ["WinLectureContrast"] = Shell(state: "WinLecture", page: ShellPage.Lesson("l101-15", 101)) with { IsContrast = true },
        ["WinSettingsAccountContrast"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Account) with { IsContrast = true },
        ["WinTrayContrast"] = Panel(state: "WinTray", expanded: 102) with { IsContrast = true },
        // Home's other layouts, with every lesson of the courses. 7: seven courses; Done: nothing left; Off: no recordings.
        ["HomeWeek"] = Shell(state: "WinHome", layout: HomeLayout.Week),
        ["HomeWeekDark"] = Shell(dark: true, state: "WinHome", layout: HomeLayout.Week),
        ["HomeWeek7"] = Shell(state: "WinHome", layout: HomeLayout.Week, fill: home => HomeFixtures.Fill(home, courses: 7)),
        ["HomeWeekDone"] = Shell(state: "WinHome", layout: HomeLayout.Week, fill: home => HomeFixtures.Fill(home, caughtUp: true)),
        ["HomeWeekOff"] = Shell(state: "WinHome", layout: HomeLayout.Week, fill: home => HomeFixtures.Fill(home, recordings: false)),
        ["HomeMosaic"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic),
        ["HomeMosaicDark"] = Shell(dark: true, state: "WinHome", layout: HomeLayout.Mosaic),
        ["HomeMosaic7"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic, fill: home => HomeFixtures.Fill(home, courses: 7)),
        ["HomeMosaic1"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic, fill: home => HomeFixtures.Fill(home, courses: 1)),
        ["HomeMosaicDone"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic, fill: home => HomeFixtures.Fill(home, caughtUp: true)),
        ["HomeMosaicOff"] = Shell(state: "WinHome", layout: HomeLayout.Mosaic, fill: home => HomeFixtures.Fill(home, recordings: false)),
        ["HomeSemester"] = Shell(state: "WinHome", layout: HomeLayout.Semester),
        ["HomeSemesterDark"] = Shell(dark: true, state: "WinHome", layout: HomeLayout.Semester),
        ["HomeSemester7"] = Shell(state: "WinHome", layout: HomeLayout.Semester, fill: home => HomeFixtures.Fill(home, courses: 7)),
        ["HomeSemesterDone"] = Shell(state: "WinHome", layout: HomeLayout.Semester, fill: home => HomeFixtures.Fill(home, caughtUp: true)),
        ["HomeSemesterOff"] = Shell(state: "WinHome", layout: HomeLayout.Semester, fill: home => HomeFixtures.Fill(home, recordings: false)),
        // The largest Home there is a budget for: seven courses with eighty lessons each.
        ["HomeLarge"] = Shell(state: "WinHome", fill: home => HomeFixtures.Fill(home, courses: 7, perCourse: 80)),
        // Names as they are on the site of a university, and a new account without courses.
        ["HomeLongNames"] = Shell(state: "WinHome", fill: HomeFixtures.LongNames),
        ["CourseNarrow"] = Shell(state: "WinCourse", page: ShellPage.Course(101)) with { Width = 900 },
        ["CourseLongNames"] = Shell(state: "WinCourse", page: ShellPage.Course(101), fill: HomeFixtures.LongNames),
        // The menu of a file and its name as a field (#978).
        ["HomeFileMenu"] = Shell(state: "WinHome", files: (view, _, context) =>
        {
            HomeFixtures.Files(context.Documents);
            var home = Look.Below(view).OfType<HomeView>().Single();
            var flyout = new MenuFlyout();
            home.Fill(flyout, home.Drawn!.Files[0]);
            return ShowMenuAsync(view, flyout, 620, 330);
        }) with { Width = 1000 },
        ["HomeFileRename"] = Shell(state: "WinHome", files: (view, _, context) =>
        {
            HomeFixtures.Files(context.Documents);
            var home = Look.Below(view).OfType<HomeView>().Single();
            home.Rename(home.Drawn!.Files[0]);
            return Task.CompletedTask;
        }) with { Width = 1000 },
        ["HomeEmpty"] = Shell(state: "WinHome", fill: HomeFixtures.Empty),
        ["WinCarta_Home"] = Shell(state: "WinHome", palette: Palette.Carta),
        ["WinCarta_HomeDark"] = Shell(dark: true, state: "WinHome", palette: Palette.Carta),
        ["WinNebbia_Home"] = Shell(state: "WinHome", palette: Palette.Nebbia),
        ["WinNebbia_HomeDark"] = Shell(dark: true, state: "WinHome", palette: Palette.Nebbia),
        ["WinNitido_Home"] = Shell(state: "WinHome", palette: Palette.Nitido),
        ["WinNitido_HomeDark"] = Shell(dark: true, state: "WinHome", palette: Palette.Nitido),
        ["WinAurora_Home"] = Shell(state: "WinHome", palette: Palette.Aurora),
        ["WinAurora_HomeDark"] = Shell(dark: true, state: "WinHome", palette: Palette.Aurora),
        ["WinClassica_Home"] = Shell(state: "WinHome", palette: Palette.Classica),
        ["WinClassica_HomeDark"] = Shell(dark: true, state: "WinHome", palette: Palette.Classica),
        ["WinWatchlist"] = Shell(page: new(ShellPageKind.Watchlist)),
        ["WinWatchlistDark"] = Shell(dark: true, state: "WinWatchlist", page: new(ShellPageKind.Watchlist)),
        ["WinLecture"] = Shell(page: ShellPage.Lesson("l101-15", 101)),
        ["WinLectureDark"] = Shell(dark: true, state: "WinLecture", page: ShellPage.Lesson("l101-15", 101)),
        ["WinPlayer"] = Shell(state: "WinLecture", page: ShellPage.Lesson("l101-15", 101), size: LectureSize.Full),
        ["WinMenuLesson"] = Shell(state: "WinLecture", page: ShellPage.Lesson("l101-15", 101), menu: (0, 720, 98)),
        ["WinPlayerMini"] = Shell(state: "WinLecture", page: ShellPage.Lesson("l101-15", 101), size: LectureSize.Mini),
        ["WinSheetAdd"] = Shell(state: "WinWatchlist", page: new(ShellPageKind.Watchlist), question: view => view.AddLesson("https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/4f2c", 101)),
        ["WinNews"] = Shell(page: new(ShellPageKind.News)),
        ["WinNewsDark"] = Shell(dark: true, state: "WinNews", page: new(ShellPageKind.News)),
        ["WinCourse"] = Shell(page: ShellPage.Course(101)),
        ["WinSidebarWide"] = Shell(state: "WinHome", files: (view, _, _) => { view.ResizeSidebar(420); view.UpdateLayout(); return Task.CompletedTask; }),
        ["WinCourseDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101)),
        ["WinCourseExcluded"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), excluded: true),
        ["WinLoading"] = Shell(page: ShellPage.Course(101)),
        ["WinCourseOrganized"] = Shell(state: "WinCourse", page: ShellPage.Course(101)),
        ["WinCourseOrganizedDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101)),
        ["WinSheetOrganize"] = Shell(page: ShellPage.Course(101), sheet: true),
        ["WinSheetOrganizeDark"] = Shell(dark: true, state: "WinSheetOrganize", page: ShellPage.Course(101), sheet: true),
        ["WinOrganize2"] = Shell(page: ShellPage.Course(101), sheet: true),
        ["WinOrganize2Dark"] = Shell(dark: true, state: "WinOrganize2", page: ShellPage.Course(101), sheet: true),
        ["WinOrganize3"] = Shell(dark: true, page: ShellPage.Course(101), sheet: true),
        ["WinOrganize4"] = Shell(page: ShellPage.Course(101), sheet: true),
        ["WinOrganize4Dark"] = Shell(dark: true, state: "WinOrganize4", page: ShellPage.Course(101), sheet: true),
        ["ModuleFolders"] = Shell(page: ShellPage.Course(101), sheet: true),
        ["ModuleFoldersDark"] = Shell(dark: true, state: "ModuleFolders", page: ShellPage.Course(101), sheet: true),
        ["WinCourseMenu"] = Shell(state: "WinHome", menu: (101, 100, 226)),
        ["WinCourseMenuDark"] = Shell(dark: true, state: "WinHome", menu: (101, 100, 226)),
        ["WinCourseCtx"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, _) =>
        {
            var flyout = new MenuFlyout();
            var made = view.FileMenu(course.Shown!.Files.First(file => file.Id == "l22"))!;
            foreach (var item in made.Items.ToArray())
            {
                made.Items.Remove(item);
                flyout.Items.Add(item);
            }
            return ShowMenuAsync(view, flyout, 900, 330);
        }),
        ["WinCourseRename"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (_, course, _) =>
        {
            course.StartRename(course.Shown!.Files.First(file => file.Id == "l23"));
            return Task.CompletedTask;
        }),
        ["WinCourseTrash"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (_, course, context) =>
        {
            Trashed(course, context);
            return Task.CompletedTask;
        }),
        ["WinCourseTrashDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (_, course, context) =>
        {
            Trashed(course, context);
            return Task.CompletedTask;
        }),
        // Under the fold on the boards.
        ["FolderQuestion"] = Shell(state: "WinHome", root: "confirm"),
        ["FolderOfAnother"] = Shell(dark: true, state: "WinHome", root: "other"),
        ["CourseExcludedRows"] = Shell(state: "WinCourse", page: ShellPage.Course(101), excluded: true, files: (view, _, _) =>
        {
            var files = Look.Below(view).OfType<CourseList>().Last();
            files.ScrollIntoView(files.Items[^1]);
            return Task.CompletedTask;
        }),
        ["WinCourseDrag"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, _) =>
        {
            var page = Look.Below(view).OfType<CourseView>().Single();
            var files = Look.Below(page).OfType<CourseList>().Last();
            files.Mark(page.DropOn(course.Shown!.Files.First(file => file.Id == "l16"), course.Shown.Files.First(file => file is { Id: null, Name: "Esercitazioni" })));
            return Task.CompletedTask;
        }),
        ["WinQuickLook"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => LookAsync(view, course, context, withSample: true)),
        ["WinQuickLookDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => LookAsync(view, course, context, withSample: true)),
        ["WinMenuFile"] = Shell(state: "WinCourse", page: ShellPage.Course(101), menu: (101, 720, 98)),
        ["WinUnsync"] = Shell(state: "WinCourse", page: ShellPage.Course(101), question: view => view.AskToStop(101)),
        ["WinUnsyncDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), question: view => view.AskToStop(101)),
        ["RenameFolder"] = Shell(state: "WinCourse", page: ShellPage.Course(101), question: view => view.RenameFolder(101)),
        ["WinSettings"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings)),
        ["WinSettingsDark"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings)),
        ["WinSettingsAccount"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Account),
        ["WinSettingsSignedOut"] = Shell(state: "WinSettingsSignedOut", page: new(ShellPageKind.Settings), tab: SettingsTab.Account), // no board
        ["WinSettingsSignedOutDark"] = Shell(dark: true, state: "WinSettingsSignedOut", page: new(ShellPageKind.Settings), tab: SettingsTab.Account),
        ["WinSettingsSync"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Sync),
        ["WinSettingsLessons"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Lessons),
        ["WinSettingsAdvanced"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Advanced),
        ["WinSettingsAspetto"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look),
        ["WinSettingsAspettoDark"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look),
        ["WinPaletteCustom"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look, draft: new("La mia palette", Palette.Nebbia, "#0B6B63", -.25, Palette.Aurora, .55, .65, .6)),
        ["WinPaletteCustomDark"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look, draft: new("La mia palette", Palette.Nebbia, "#0B6B63", -.25, Palette.Aurora, .55, .65, .6)),
        ["WinPaletteColorPicker"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look, draft: new("La mia palette", Palette.Politecnico, "#14295C", -.8, Palette.Politecnico), files: async (view, _, _) =>
        {
            var editor = Look.Below(view).OfType<PaletteEditor>().Single();
            var shown = new TaskCompletionSource<ContentDialog>();
            editor.PickerOpened = shown.SetResult;
            _ = editor.PickAsync();
            var dialog = await shown.Task;
            var sheet = Look.Below(dialog).OfType<Border>().First(border => border.Name == "BackgroundElement");
            var place = sheet.TransformToVisual(null).TransformPoint(new(0, 0));
            await LayAsync(view, sheet, place.X, place.Y);
            dialog.Hide();
        }),
        ["WinHomeCustom"] = Shell(state: "WinHome", palette: Palette.Custom, draft: new("La mia palette", Palette.Nebbia, "#0B6B63", -.25, Palette.Aurora, .55, .65, .6)),
        ["WinMarked"] = Shell(state: "WinHome", files: (view, _, _) =>
        {
            var mark = Look.Below(view).OfType<Button>().First(button => AutomationProperties.GetAutomationId(button) == "home.course.attendance[0]");
            var clicked = new TaskCompletionSource();
            mark.Click += (_, _) => clicked.SetResult();
            ((Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider)new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer(mark)).Invoke();
            return clicked.Task;
        }),
        ["WinPaletteCustomWarn"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look, draft: new("La mia palette", Palette.Politecnico, "#2F8AF0", -.8, Palette.Politecnico)),
        ["WinSettingsAspettoCarta"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Look, palette: Palette.Carta),
        ["EnrolQuestion"] = Shell(state: "WinHome", enrol: EnrolmentCheck.Request),
        ["EnrolQuestionDark"] = Shell(dark: true, state: "WinHome", enrol: EnrolmentCheck.Request),
        ["EnrolOnSite"] = Shell(state: "WinHome", enrol: EnrolmentCheck.Request with { KeyRequired = false, OnSite = true }),
        ["CourseExcludedUpdates"] = Shell(state: "WinCourse", page: ShellPage.Course(101), fill: HomeFixtures.ExcludedUpdates) with { Width = 900 },
        ["SettingsExpired"] = Shell(state: "SettingsExpired", page: new(ShellPageKind.Settings), tab: SettingsTab.Account) with { Width = 900 },
        ["EnrolLongNames"] = Shell(dark: true, state: "WinHome", enrol: EnrolmentCheck.Longest),
        ["SettingsAgents"] = Shell(state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Agents), // no board
        ["SettingsAgentsDark"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Agents),
        ["WinSettingsAdvancedDark"] = Shell(dark: true, state: "WinHome", page: new(ShellPageKind.Settings), tab: SettingsTab.Advanced),
        ["WinOnboarding1"] = Onboarding(1),
        ["WinOnboarding2"] = Onboarding(2),
        ["WinOnboarding3"] = Onboarding(3),
        ["WinOnboardingDark"] = Onboarding(1, dark: true),
        ["WinOnboardingEnglish"] = Onboarding(1, language: "en"), // no board: the Mac's switch, on its other side
        // No boards: the universities of the catalogue, one with areas and one without.
        ["WinOnboardingOther"] = Onboarding(1, site: "unito-medicina"),
        ["WinOnboardingOtherDark"] = Onboarding(1, dark: true, site: "unibas"),
        ["WinOnboardingRefused"] = Onboarding(2, refused: true),
        ["WinShortcuts"] = Shell(shortcuts: true),
        ["WinShortcutsDark"] = Shell(dark: true, state: "WinShortcuts", page: ShellPage.Course(101), shortcuts: true),
        // The study timer (#951): no mockup has it. The WinTray boards above show it folded.
        ["WinTrayTimerChoice"] = Panel(state: "WinTray", timer: StudyTimerMode.Countdown),
        ["WinTrayTimerChoiceDark"] = Panel(dark: true, state: "WinTray", timer: StudyTimerMode.Countdown),
        ["WinTrayTimerStopwatchChoice"] = Panel(state: "WinTray", timer: StudyTimerMode.Stopwatch),
        ["WinTrayTimerPomodoroChoice"] = Panel(state: "WinTray", timer: StudyTimerMode.Pomodoro),
        ["WinTrayTimerPomodoroChoiceDark"] = Panel(dark: true, state: "WinTray", timer: StudyTimerMode.Pomodoro),
        ["WinTrayTimerCountdown"] = Panel(state: "TimerCountdown"),
        ["WinTrayTimerCountdownDark"] = Panel(dark: true, state: "TimerCountdown"),
        ["WinTrayTimerStopwatch"] = Panel(state: "TimerStopwatch"),
        ["WinTrayTimerStopwatchDark"] = Panel(dark: true, state: "TimerStopwatch"),
        ["WinTrayTimerStudy"] = Panel(state: "TimerStudy"),
        ["WinTrayTimerStudyDark"] = Panel(dark: true, state: "TimerStudy"),
        ["WinTrayTimerBreak"] = Panel(state: "TimerBreak"),
        ["WinTrayTimerBreakDark"] = Panel(dark: true, state: "TimerBreak"),
        ["WinTrayTimerWaiting"] = Panel(state: "TimerWaiting"),
        ["WinTrayTimerWaitingDark"] = Panel(dark: true, state: "TimerWaiting"),
        ["HomeTimer"] = Shell(state: "HomeTimerStudy"),
        ["HomeTimerDark"] = Shell(dark: true, state: "HomeTimerStudy"),
        ["HomeTimerFlyout"] = Shell(state: "HomeTimerStudy", files: (view, _, _) => ShowTimerAsync(view)),
        ["HomeTimerFlyoutDark"] = Shell(dark: true, state: "HomeTimerStudy", files: (view, _, _) => ShowTimerAsync(view)),
        ["WinTray"] = Panel(),
        ["WinTrayDark"] = Panel(dark: true, state: "WinTray"),
        ["WinTrayExpanded"] = Panel(state: "WinTray", expanded: 102),
        ["WinTrayExpandedDark"] = Panel(dark: true, state: "WinTray", expanded: 104),
        ["WinTrayGrid"] = Panel(state: "WinTray", grid: true),
        ["WinTrayGridDark"] = Panel(dark: true, state: "WinTray", grid: true),
        ["WinTrayGridOpen"] = Panel(state: "WinTray", grid: true, expanded: 102),
        ["WinTrayPie"] = Panel(state: "WinTray", progress: PanelProgress.Pie),
        ["WinTrayHidden"] = Panel(state: "WinTray", progress: PanelProgress.Hidden),
        ["WinTraySyncing"] = Panel(),
        ["WinTrayPending"] = Panel(),
        ["WinTrayPolimi"] = Panel(),
        ["WinTrayWebeep"] = Panel(dark: true),
        ["WinTrayOffline"] = Panel(),
        ["WinTraySaver"] = Panel(dark: true),
        ["WinTrayIncomplete"] = Panel(),
        ["WinTrayNoFolder"] = Panel(),
        ["WinTrayNoRec"] = Panel(),
        ["WinTrayCaughtUp"] = Panel(dark: true),
        ["WinTray3"] = Panel(dark: true),
        ["WinTray5"] = Panel(),
        // Each step as it ends: the mockups of the tour are of the Mac.
        ["TourWelcome"] = Shell(state: "WinCourse", tour: 0),
        ["TourLook"] = Shell(state: "WinHome", tour: 1),
        ["TourLookDark"] = Shell(dark: true, state: "WinHome", tour: 1),
        ["TourAgents"] = Shell(state: "WinHome", tour: 2),
        ["TourAgentsDark"] = Shell(dark: true, state: "WinHome", tour: 2),
        ["TourTray"] = Shell(state: "WinCourse", tour: 3),
        ["TourSidebar"] = Shell(state: "WinCourse", tour: 4),
        ["TourSidebarDark"] = Shell(dark: true, state: "WinCourse", tour: 4),
        ["TourLessons"] = Shell(state: "WinCourse", tour: 5),
        ["TourMaterials"] = Shell(state: "WinCourse", tour: 6),
        ["TourMaterialsDark"] = Shell(dark: true, state: "WinCourse", tour: 6),
        ["TourLecture"] = Shell(state: "WinCourse", tour: 7),
        ["TourNews"] = Shell(state: "WinNews", tour: 8),
        ["TourEnd"] = Shell(state: "WinHome", tour: 9),
        ["TourEndDark"] = Shell(dark: true, state: "WinHome", tour: 9),
        ["WinQuickLookUnavailable"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => LookAsync(view, course, context, withSample: false)),
        ["WinQuickLookUnavailableDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => LookAsync(view, course, context, withSample: false)),
        ["WinCourseIcons"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, _) => ShowFileIcons(view, course, insideFolder: false)),
        ["WinCourseIconsDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (view, course, _) => ShowFileIcons(view, course, insideFolder: false)),
        ["WinCourseIconsFolder"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, _) => ShowFileIcons(view, course, insideFolder: true)),
        // No boards: the time and the memory of a long course, on stderr with --check-preview.
        ["WinCourseColumns"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => ShowPicturesAsync(view, course, context, CourseFileLayout.Columns)),
        ["WinCourseColumnsDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => ShowPicturesAsync(view, course, context, CourseFileLayout.Columns)),
        ["WinCourseGallery"] = Shell(state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => ShowPicturesAsync(view, course, context, CourseFileLayout.Gallery)),
        ["WinCourseGalleryDark"] = Shell(dark: true, state: "WinCourse", page: ShellPage.Course(101), files: (view, course, context) => ShowPicturesAsync(view, course, context, CourseFileLayout.Gallery)),
        ["CourseManyList"] = Shell(state: "WinCourse", page: ShellPage.Course(101), many: CourseFileLayout.List),
        ["CourseManyIcons"] = Shell(state: "WinCourse", page: ShellPage.Course(101), many: CourseFileLayout.Icons),
    };

    private static TimerSession Timer(ParityContext context)
    {
        var session = new TimerSession(() => context.Engine, context.Text, _ => { }, context.Time, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()));
        session.EngineStarted();
        return session;
    }

    /// <summary>The flyout of Home's timer, laid over the page: a capture has no popups.</summary>
    private static async Task ShowTimerAsync(ShellView view)
    {
        var button = Look.Below(view).OfType<Button>().First(button => AutomationProperties.GetAutomationId(button) == "home.timer");
        var flyout = (Flyout)button.Flyout;
        flyout.AreOpenCloseAnimationsEnabled = false;
        var shown = new TaskCompletionSource();
        flyout.Opened += (_, _) => shown.TrySetResult();
        bool taken = false;
        flyout.Closing += (_, e) => e.Cancel = !taken; // as for a menu, see ShowMenuAsync
        flyout.ShowAt(button);
        await shown.Task;
        // The control itself and not the presenter around it, whose content still fades in: it would be a picture of nothing.
        var control = (FrameworkElement)flyout.Content;
        var drawn = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, drawn.SetResult);
        await drawn.Task;
        control.UpdateLayout();
        var place = control.TransformToVisual(null).TransformPoint(new(0, 0));
        await LayAsync(view, control, place.X - 16, place.Y - 16, new Thickness(16));
        taken = true;
        flyout.Hide();
    }

    private static Page Shell(bool dark = false, string? state = null, ShellPage? page = null, bool shortcuts = false, HomeLayout layout = HomeLayout.Column, Palette palette = default, bool excluded = false, bool sheet = false, CustomPalette? draft = null, SettingsTab tab = SettingsTab.General, LectureSize size = LectureSize.Page, (long Course, double X, double Y)? menu = null, string? root = null, EnrolmentRequest? enrol = null, Action<ShellView>? question = null, Func<ShellView, CourseSession, ParityContext, Task>? files = null, int? tour = null, CourseFileLayout? many = null, Action<Dictionary<(int Model, long Argument), string>>? fill = null) => new(context =>
    {
        if (fill is not null) fill(context.Documents);
        else if (layout != HomeLayout.Column) HomeFixtures.Fill(context.Documents);
        Look.Use(palette, palette == Palette.Custom ? draft : null);
        var texts = new EngineText(context.Text, CultureInfo.GetCultureInfo("it-IT"), context.Time);
        var session = new ShellSession(() => context.Engine, new ShellModelBuilder(texts));
        var home = new HomeSession(() => context.Engine, new HomeBuilder(texts), session.Go, (_, _) => { }, _ => { }, make: make => Task.FromResult(make())); // at once: a picture or a check must not meet a page that is still to come
        var news = new NewsSession(() => context.Engine, new NewsBuilder(texts), session.Go, _ => { }, (_, _) => { }, (root, path) => Task.FromResult(NewsSession.Look(root, path)), context.Time, TimeSpan.Zero);
        var watchlist = new WatchlistSession(() => context.Engine, new WatchlistBuilder(texts), session.Go);
        // measure-playback.py: a real stream in the real player.
        var stream = page?.Kind == ShellPageKind.Lesson ? Environment.GetEnvironmentVariable(PlaybackCheck.Stream) : null;
        if (stream is not null) PlaybackCheck.Prepare(context);
        var real = stream is null ? null : new LecturePlayer(DispatcherQueue.GetForCurrentThread());
        var player = new ParityPlayer();
        var lecture = new LectureSession(() => context.Engine, new LectureBuilder(texts), (ILecturePlayer?)real ?? player, new LectureHost
        {
            Go = session.Go, OpenBrowser = _ => { }, ShowFile = (_, _) => { }, Links = new LessonLinks(() => context.Engine, texts, _ => { }, _ => { }), Read = () => player.Chosen, Save = chosen => player.Chosen = chosen,
        }, stream is null ? context.Time : TimeProvider.System, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()));
        var opened = new List<(string, bool)>();
        var course = new CourseSession(() => context.Engine, new CourseBuilder(texts, @"C:\Users\studente"), session.Go, (file, open) => opened.Add((file, open)));
        // As the app does it, but nothing is written. The boards show the theme of Windows as chosen.
        ShellView? view = null;
        var study = Timer(context);
        var options = new SettingsOptions(LoginItemStatus.Enabled, true, new(), ShellTheme.System, palette);
        var updates = new UpdateStatus("2.4.0", CanCheck: true, IsAutomatic: true, context.Time.GetUtcNow().AddHours(-1));
        var organize = new OrganizeSession(() => context.Engine, new OrganizeBuilder(texts), (_, _) => { });
        var settings = new SettingsSession(() => context.Engine, texts, new SettingsHost
        {
            Read = () => options,
            SetLogin = on => { options = options with { Login = on ? LoginItemStatus.Enabled : LoginItemStatus.NotRegistered }; return LoginItemChange.Done; },
            SetPanel = panel => options = options with { Panel = panel },
            SetPlayer = player => options = options with { Player = player },
            SetTheme = theme => { options = options with { Theme = theme }; view!.ShowTheme(theme); },
            SetPalette = chosen => { options = options with { Palette = chosen }; Look.Use(chosen, options.Custom); view!.Recolour(); },
            SaveCustom = custom => { options = options with { Custom = custom, Palette = Palette.Custom }; Look.Use(Palette.Custom, custom); view!.Recolour(); },
            AgentCommand = () => Task.FromResult<string?>(@"C:\Users\studente\AppData\Local\Programs\BeepBar\beepbar-cli.exe"), Copy = _ => true, AgentsChosen = () => { },
            ShowFolder = () => { }, OpenWindowsStartup = () => { }, SignIn = _ => { }, LeaveSignIn = () => { }, ShowExcluded = id => { course.ShowExcluded(id); session.Go(ShellPage.Course(id)); }, Organize = id => { session.Go(ShellPage.Course(id)); organize.Open(id, restore: false); }, PickFolder = () => Task.FromResult<string?>(null), PickAgentDownloads = () => Task.FromResult<string?>(@"D:\Agenti"), NotificationsBlocked = () => Task.FromResult(false), OpenWindowsNotifications = () => { },
            Updates = () => updates, CheckForUpdates = () => updates = updates with { LastCheck = context.Time.GetUtcNow() }, SetAutomaticUpdates = isOn => updates = updates with { IsAutomatic = isOn }, SetInstallsUpdates = isOn => updates = updates with { Installs = isOn, IsAutomatic = isOn || updates.IsAutomatic },
        }, @"C:\Users\studente");
        settings.Show(tab);
        var modules = new ModuleFoldersSession(() => context.Engine, new OrganizeBuilder(texts));
        var menus = new CourseMenuSession(() => context.Engine, context.Text, @"C:\Users\studente", (file, open) => opened.Add((file, open)), address => opened.Add((address, true)));
        var folder = new FolderSession(() => context.Engine, context.Text, () => { }, () => { });
        var pause = new HeldTime();
        var enrolment = new EnrolmentSession(() => context.Engine, context.Text, () => { }, pause, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()));
        var tours = new TourCheck(context, on => { Look.Use(on ? Palette.Carta : options.Palette, options.Custom); view!.Recolour(); });
        view = new ShellView(session, home, watchlist, news, course, settings, organize, modules, menus, folder, enrolment, context.Text, _ => { }, new ShellPreferences(dark ? ShellTheme.Dark : ShellTheme.Light, layout), _ => { }, lecture, () => real?.Show() ?? new LectureSlide()) { DialogPlacement = ContentDialogPlacement.InPlace, TourHost = tours.Host, HomeTimer = () => new TimerHomeButton(study, context.Text) };
        session.Open();
        if (page is { } open) session.Go(open);
        if (shortcuts) context.Ready = () =>
        {
            var shown = new TaskCompletionSource();
            _ = view.ShowShortcutsAsync(shown.SetResult);
            return shown.Task;
        };
        if (root is not null) question = _ =>
        {
            context.Documents[(Model.Root, 0)] = FolderCheck.Document(root);
            folder.WindowShown();
            if (folder.Dialog is null) folder.Ask();
        };
        if (enrol is not null) question = _ => enrolment.Received(enrol);
        if (draft is not null && palette != Palette.Custom) context.Ready = () => { Look.Below(view).OfType<SettingsView>().Single().Edit(draft); view.UpdateLayout(); return files is null ? Task.CompletedTask : files(view, course, context); };
        else if (files is not null && page is null) context.Ready = () => files(view, course, context);
        if (tour is { } step) context.Ready = () => tours.ShowAsync(view, step);
        if (size != LectureSize.Page) context.Ready = () => { view.ResizeLecture(size); view.UpdateLayout(); return Task.CompletedTask; };
        if (menu is { } wanted) context.Ready = () => ShowMenuAsync(view, wanted, page is not null);
        else if (question is not null) context.Ready = async () =>
        {
            var shown = new TaskCompletionSource();
            view.SheetOpened = () => shown.TrySetResult();
            question(view);
            await shown.Task;
        };
        else if (sheet) context.Ready = async () =>
        {
            var shown = new TaskCompletionSource();
            view.SheetOpened = () => shown.TrySetResult();
            if (context.Documents[(Model.ModuleFolders, 0)].Contains("\"sheet\":null", StringComparison.Ordinal)) organize.Open(101, restore: false);
            else modules.Open(101);
            await shown.Task;
        };
        else if (page?.Kind is ShellPageKind.Course or ShellPageKind.News && !shortcuts) context.Ready = async () =>
        {
            if (excluded) course.ToggleExcluded();
            // The rows follow the page, and a capture made in the same moment would not have them.
            var rows = new TaskCompletionSource();
            view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, rows.SetResult);
            await rows.Task;
            view.UpdateLayout();
            if (files is not null) await files(view, course, context);
            view.UpdateLayout();
        };
        context.Attach = view.Attach;
        if (size != LectureSize.Page) context.Attach = null; // the screen stays as it is
        context.Check = () => tour is not null ? tours.RunAsync(view, session, settings) : shortcuts ? new ShellCheck(view, session, context.Documents).RunAsync()
            : root == "confirm" ? new FolderCheck(view, folder, () => question!(view), context).RunAsync()
            : enrol is not null ? new EnrolmentCheck(view, enrolment, enrol, pause, tours, context).RunAsync()
            : stream is not null ? new PlaybackCheck(view, lecture, real!, context).RunAsync()
            : size != LectureSize.Page ? Task.CompletedTask
            : page?.Kind == ShellPageKind.Lesson ? new LectureCheck(view, session, lecture, player, context).RunAsync()
            : page?.Kind == ShellPageKind.Watchlist ? new WatchlistCheck(view, watchlist, context).RunAsync()
            : menu is not null || question is not null ? new CourseMenuCheck(view, session, menus, context, opened).RunAsync()
            : sheet ? new OrganizeCheck(view, organize, modules, context).RunAsync()
            : tab == SettingsTab.Account ? BrowsersAsync(context)
            : page?.Kind == ShellPageKind.Settings ? new SettingsCheck(view, session, settings, () => options, panel => options = options with { Panel = panel }, context).RunAsync()
            : many is { } layoutOfFiles ? CourseMeasure.RunAsync(view, session, course, context, layoutOfFiles)
            : page?.Kind == ShellPageKind.Course ? new CourseCheck(view, session, course, context, opened).RunAsync()
            : fill is not null ? new HomeCheck(view, session, home, context, layout).MeasureAsync()
            : page is null ? new HomeCheck(view, session, home, context, layout).RunAsync() : new NewsCheck(view, session, news, context).RunAsync();
        // Mica is not in a capture.
        ((Panel)view.Content).Background = Look.Of(dark ? ElementTheme.Dark : ElementTheme.Light).Brush("Mica");
        return view;
    }, 1328, 808, dark, state);

    private static async Task BrowsersAsync(ParityContext context)
    {
        var sites = MoodleSites.Of(context.Engine);
        await SignInCheck.RunAsync(sites.With("polimi")!, context.Text);
        await SignInCheck.RunAsync(sites.With("unito-medicina")!, context.Text);
        await RecordingsCheck.RunAsync();
    }

    /// <summary>A menu is a window of its own, which a capture does not have: here its picture is laid over the page, on a plain ground.</summary>
    private static async Task ShowMenuAsync(ShellView view, (long Course, double X, double Y) menu, bool onPage)
    {
        var flyout = new MenuFlyout();
        flyout.Opening += (_, _) => view.FillCourseMenu(flyout, menu.Course, onPage);
        await ShowMenuAsync(view, menu.Course == 0 ? view.LectureMenu : flyout, menu.X, menu.Y);
    }

    /// <summary>What the engine publishes when a file has gone to the Recycle Bin.</summary>
    private static void Trashed(CourseSession session, ParityContext context)
    {
        var file = session.Shown!.Files.First(file => file.Name == "Problem set 8.pdf");
        session.Trash(file);
        var course = System.Text.Json.Nodes.JsonNode.Parse(context.Documents[(Model.Course, 101)])!;
        course["files"]!.AsArray().First(other => (string)other!["id"]! == file.Id)!["state"] = "excluded";
        course["materials"]!["undo"] = new System.Text.Json.Nodes.JsonObject { ["text"] = "«Problem set 8.pdf» nel Cestino · non verrà più scaricato", ["depth"] = 1 };
        context.Documents[(Model.Course, 101)] = course.ToJsonString();
        session.Published(EngineEventKind.Courses);
    }

    private static async Task ShowMenuAsync(ShellView view, MenuFlyout flyout, double x, double y)
    {
        flyout.AreOpenCloseAnimationsEnabled = false;
        var shown = new TaskCompletionSource();
        flyout.Opened += (_, _) => shown.TrySetResult();
        bool taken = false;
        flyout.Closing += (_, e) => e.Cancel = !taken; // on a slow machine the window gets the focus after the menu is there, which would close it before its picture
        flyout.ShowAt(view, new Windows.Foundation.Point(x, y));
        await shown.Task;
        var presenter = VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).Select(popup => popup.Child).OfType<MenuFlyoutPresenter>().Single();
        await LayAsync(view, presenter, x, y);
        taken = true;
        flyout.Hide();
    }

    /// <summary>The preview of a real PDF or of a fixture material without a local file.</summary>
    private static async Task LookAsync(ShellView view, CourseSession course, ParityContext context, bool withSample)
    {
        using var samples = withSample ? new PreviewSamples(context) : null;
        course.Published(EngineEventKind.Settings);
        var page = Look.Below(view).OfType<CourseView>().Single();
        page.Preview(course.Shown!.Files.First(file => file.Id == "l15"));
        var preview = page.Shown!;
        preview.Pin();
        await preview.Loaded;
        preview.Panel.UpdateLayout(); // on a slow machine the frame that lays it out, and makes the pages at the side, comes later
        var pages = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, pages.SetResult);
        await pages.Task;
        await preview.Thumbnails;
        preview.Panel.UpdateLayout();
        var place = preview.Panel.TransformToVisual(null).TransformPoint(new(0, 0));
        await LayAsync(view, preview.Panel, place.X, place.Y);
        preview.Close();
    }

    private static async Task LayAsync(ShellView view, FrameworkElement presenter, double x, double y, Thickness padding = default)
    {
        var picture = new RenderTargetBitmap();
        await picture.RenderAsync(presenter); // a menu makes room for its keys only after its first frame
        await picture.RenderAsync(presenter);
        var look = Look.Of(view);
        var over = new Border
        {
            Child = new Image { Source = picture, Width = presenter.ActualWidth, Height = presenter.ActualHeight }, Background = look.Brush("LayerSolid"), CornerRadius = Look.Radius,
            BorderBrush = look.Brush("Hairline"), BorderThickness = new Thickness(1), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(x, y, 0, 0), Padding = padding,
        };
        Grid.SetRowSpan(over, 2);
        ((Panel)view.Content).Children.Add(over);
        view.UpdateLayout();
    }

    private static Task ShowFileIcons(ShellView view, CourseSession course, bool insideFolder)
    {
        course.ShowFilesAs(CourseFileLayout.Icons);
        if (insideFolder)
        {
            var grid = Look.Below(view).OfType<CourseList>().Single(list => AutomationProperties.GetAutomationId(list) == "course.materials.list");
            var folder = course.Shown!.Files.First(file => file.Id is null);
            grid.Enter(folder);
            if (course.Shown.Choices.FileFolder != folder.Path) throw new InvalidOperationException("Enter did not open the materials folder.");
        }
        view.UpdateLayout();
        return Task.CompletedTask;
    }

    /// <summary>A view with the pictures of real files, and one of them selected.</summary>
    private static async Task ShowPicturesAsync(ShellView view, CourseSession course, ParityContext context, CourseFileLayout layout)
    {
        string settings = context.Documents[(Model.Settings, 0)];
        using var samples = new PreviewSamples(context);
        course.Published(EngineEventKind.Settings);
        var page = Look.Below(view).OfType<CourseView>().Single();
        Look.Below(view).OfType<CourseList>().Single(list => AutomationProperties.GetAutomationId(list) == "course.materials.list").Go("file l15", focus: false);
        course.ShowFilesAs(layout, course.Shown!.Files.First(file => file.Id == "l15"));
        view.UpdateLayout();
        var loaded = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, loaded.SetResult);
        await loaded.Task;
        await page.Pictures.Settled;
        if (page.Pictures.Read == 0) throw new InvalidOperationException("No file was read for a picture.");
        // The cover names the folder of the fixture, not the one of the samples. The pictures are made.
        context.Documents[(Model.Settings, 0)] = settings;
        course.Published(EngineEventKind.Settings);
        view.UpdateLayout();
    }

    private static Page Onboarding(int step, bool dark = false, bool refused = false, string language = "it", string? site = null) => new(context =>
    {
        var strings = new AppText(AppText.OfWindows); // the language changes under the page, as in the app
        strings.Use("it");
        var texts = new EngineText(strings.GetString, CultureInfo.GetCultureInfo("it-IT"), context.Time);
        var check = new OnboardingCheck(context, strings);
        var session = new OnboardingSession(() => context.Engine, (key, values) => values.Length == 0 ? strings.GetString(key) : texts.Format(key, values), check.Host, @"C:\Users\studente");
        var view = new OnboardingView(session, strings.GetString);
        context.Attach = view.Attach;
        context.Check = () => check.RunAsync(view, session);
        context.Ready = async () =>
        {
            view.Slides = false;
            check.Restore(session, isConnected: step == 3);
            check.Speak(session, language);
            if (site is not null) check.Move(session, site);
            for (int i = 0; i < OnboardingPage.Steps && view.Step != step; i++)
                if (view.Step < step) session.Next(); else session.Back();
            if (view.Step != step) throw new InvalidOperationException($"The first run stays at step {view.Step}");
            if (refused) await check.RefuseAsync(session);
            await OnboardingCheck.Later();
        };
        ((Panel)view.Content).Background = Look.Of(dark ? ElementTheme.Dark : ElementTheme.Light).Brush("Mica");
        return view;
    }, OnboardingView.Wide, OnboardingView.High, dark, "WinHome");

    private static Page Panel(bool dark = false, string? state = null, bool grid = false, long? expanded = null, PanelProgress progress = PanelProgress.Histogram, StudyTimerMode? timer = null) => new(context =>
    {
        PanelContent? shown = null;
        var session = new PanelSession(() => context.Engine, new PanelModelBuilder(context.Text, CultureInfo.GetCultureInfo("it-IT"), context.Time),
            () => new PanelPreferences(grid, progress), _ => { }, _ => true, () => { });
        session.Changed += content => shown = content;
        var study = Timer(context);
        var control = new TimerView(study, context.Text, folds: true);
        if (timer is { } mode) control.Loaded += (_, _) => control.Unfold(mode, lengths: mode == StudyTimerMode.Pomodoro);
        var panel = new TrayPanel(session, context.Text, timer: control);
        context.Check = () => new PanelCheck(panel, session, context.Documents).RunAsync();
        session.Open();
        if (expanded is { } id) session.Toggle(shown!.Model.Courses.Single(course => course.Id == id));
        // The panel lets the desktop through, which a capture does not have.
        var solid = Look.Of(dark ? ElementTheme.Dark : ElementTheme.Light).Brush("LayerSolid");
        return new Border { Background = solid, Child = panel.Root };
    }, TrayPanel.Width, 800, dark, state, Fits: true);

    public static bool TryLaunch(out Window? window)
    {
        window = null;
        string[] args = Environment.GetCommandLineArgs();
        if (Value("--parity") is not { } board || !Pages.TryGetValue(board, out var page)) return false;
        if (Value("--size") is { } size)
        {
            if (size.Split('x') is not [var w, var h] || !int.TryParse(w, out int width) || !int.TryParse(h, out int height) || width <= 0 || height <= 0)
            {
                Console.Error.WriteLine("--size requires WIDTHxHEIGHT.");
                Environment.ExitCode = 2;
                Application.Current.Exit();
                return true;
            }
            if (page.Width > 900) page = page with { Width = width, Height = height }; // the boards of a part keep their own size
        }
        CultureInfo.DefaultThreadCurrentCulture = CultureInfo.GetCultureInfo("it-IT"); // the numbers of the boards, whatever the region of the computer
        if (Value("--snapshot") is not { } snapshot || !snapshot.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
        {
            Console.Error.WriteLine("--parity requires --snapshot with a PNG file path.");
            Environment.ExitCode = 2;
            Application.Current.Exit();
            return true;
        }

        // An error of WinUI reaches the handler below without the line that caused it.
        AppDomain.CurrentDomain.FirstChanceException += (_, e) => { if (e.Exception is System.Runtime.InteropServices.COMException { HResult: unchecked((int)0x80004005) }) Console.Error.WriteLine($"{board}: {e.Exception.Message}\n{Environment.StackTrace}"); };
        // An error in a callback closes the process with only a code: say which one it was.
        Application.Current.UnhandledException += (_, e) => Console.Error.WriteLine($"{board} closed with 0x{e.Exception.HResult:X8} after «{ShellCheck.Last}»: {e.Message}\n{e.Exception}");
        try { window = Show(board, page, snapshot); }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            Environment.ExitCode = 1;
            Application.Current.Exit();
        }
        return true;

        string? Value(string option)
        {
            int index = Array.IndexOf(args, option);
            return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
        }
    }

    private static Window Show(string board, Page page, string snapshot)
    {
        var documents = FixtureNative.Documents(page.State ?? board);
        var clock = new ParityClock();
        ParityContext? context = null;
        var images = new Dictionary<long, byte[]>();
        var engine = Engine.Create(new FixtureNative(documents) { Images = images, Resolve = (id, option) => context?.Resolve?.Invoke(id, option) ?? Status.Ok, Folders = (name, arguments) => context?.Folders?.Invoke(name, arguments) ?? Status.Ok, SetLanguage = language => context?.SetLanguage?.Invoke(language) ?? Status.Ok, SetSite = site => context?.SetSite?.Invoke(site) ?? Status.Ok }, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()), clock, "{}", out _)!;
        context = new ParityContext(engine, clock, HomePreview.ItalianTexts(), documents) { Images = images };
        CourseArtwork.Photos = new(() => engine, CourseArtwork.DecodeAsync, CourseArtwork.Clear);
        CourseArtwork.Photos.Show(true);
        Contrast.Read(page.IsContrast);
        var content = page.Build(context);
        content.RequestedTheme = page.Dark ? ElementTheme.Dark : ElementTheme.Light;
        content.Width = page.Width;
        if (!page.Fits) content.Height = page.Height;
        content.HorizontalAlignment = HorizontalAlignment.Left;
        content.VerticalAlignment = VerticalAlignment.Top;

        var window = new Window { Content = content };
        context.Attach?.Invoke(window);
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
        window.AppWindow.ResizeClient(new SizeInt32((int)Math.Ceiling(page.Width * scale), (int)Math.Ceiling(page.Height * scale)));
        if (content is ShellView && Environment.GetCommandLineArgs().Contains("--check-preview")) CheckClosed(window, CourseArtwork.Photos);
        HomePreview.CaptureOnLoad(window, content, snapshot, includeBounds: true, async () =>
        {
            CheckHover(content, board); // on every board: the dark ones are where it shows
            if (Environment.GetCommandLineArgs().Contains("--check-preview"))
            {
                if (board is "WinHome" or "WinHomeDark" && content is ShellView shell) await CheckCaptionAsync(window, shell, page.Dark);
                if (context.Check is { } check) await check();
                if (board is "WinShortcuts" or "WinOnboarding1") await CheckMinimisedAsync(window, content);
            }
            if (content is ShellView moving) await StillAsync(moving);
            if (context.Ready is { } ready)
            {
                await ready();
                CheckHover(content, board); // what it drew too
            }
            await ImagesAsync(content);
            if (content is ShellView still) await StillAsync(still);
            await Task.Yield();  // Let each loaded tile queue its background draw before awaiting the cache.
            await CourseArtwork.ReadyForCapture();
        });
        window.Activate();
        return window;
    }

    /// <summary>The sidebar opens and the page comes in with a movement of the control: a picture taken in the middle of it shows neither. It ends once the page has been in one place for half a second.</summary>
    private static async Task StillAsync(ShellView view)
    {
        var page = (FrameworkElement)view.FindName("PageHost");
        var done = new TaskCompletionSource();
        long started = Stopwatch.GetTimestamp(), since = started;
        (double X, double Width) place = default;
        CompositionTarget.Rendering += Look;
        await done.Task;

        void Look(object? sender, object e)
        {
            var now = (page.TransformToVisual(view).TransformPoint(default).X, page.ActualWidth);
            if (now != place) (place, since) = (now, Stopwatch.GetTimestamp());
            if (Stopwatch.GetElapsedTime(since) < TimeSpan.FromSeconds(.5) && Stopwatch.GetElapsedTime(started) < TimeSpan.FromSeconds(5)) return;
            CompositionTarget.Rendering -= Look;
            done.SetResult();
        }
    }

    /// <summary>The pictures outlive the window, as in the app: once it is closed nothing of it may still hear them.</summary>
    private static void CheckClosed(Window window, CoursePictures<CoursePicture> photos)
    {
        Application.Current.DispatcherShutdownMode = DispatcherShutdownMode.OnExplicitShutdown; // as the app: closing the window is not quitting
        string[] listened = [];
        window.AppWindow.Changed += (_, e) => { if (e.DidVisibilityChange && !window.AppWindow.IsVisible) listened = photos.Listeners; }; // hidden just before it closes
        window.Closed += async (_, _) =>
        {
            try
            {
                var queue = DispatcherQueue.GetForCurrentThread();
                long started = System.Diagnostics.Stopwatch.GetTimestamp();
                do
                {
                    var turn = new TaskCompletionSource();
                    queue.TryEnqueue(DispatcherQueuePriority.Low, turn.SetResult);
                    await turn.Task;
                }
                while (photos.Listeners.Length > 0 && System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalSeconds < 5);
                if (listened.Length == 0) throw new InvalidOperationException("Closed window: no tile heard the pictures before, so this checks nothing.");
                if (photos.Listeners is { Length: > 0 } left) throw new InvalidOperationException($"Closed window: {left.Length} still hear the pictures: {string.Join(", ", left.Distinct())}");
            }
            catch (Exception error) { Console.Error.WriteLine(error); Environment.ExitCode = 1; }
            finally { Application.Current.Exit(); }
        };
    }

    /// <summary>
    /// WinUI fades a button from its resting colour to the one under the pointer and to the pressed one, and mixes the colours as well as their opacity: from the
    /// usual transparent, which is a white one, every row flashes light grey on the way to a dark colour.
    /// </summary>
    private static void CheckHover(FrameworkElement view, string board)
    {
        var buttons = Look.Below(view).OfType<Button>().Where(button => Look.Below(button).OfType<ContentPresenter>().Any(part => part.BackgroundTransition is not null)
            && button.Resources.ContainsKey("ButtonBackgroundPointerOver")).ToList();
        if (board == "WinHome" && buttons.All(button => button.Name == "SettingsButton")) throw new InvalidOperationException("Home has no button that fades under the pointer, so this checks nothing.");
        // From nearly clear to nearly solid, or back, the tint of the clear one shows on the way.
        var flash = Contrast.IsOn ? [] : buttons.Where(button => Flashes(button.Background, Of(button, "PointerOver")) || Flashes(Of(button, "PointerOver"), Of(button, "Pressed")))
            .Select(AutomationProperties.GetAutomationId).ToList();
        if (flash.Count > 0) throw new InvalidOperationException($"{board}: {flash.Count} buttons flash under the pointer or when pressed: {string.Join(", ", flash.Take(5))}");

        static object? Of(Button button, string state) => button.Resources.TryGetValue($"ButtonBackground{state}", out object? brush) ? brush : null;
        static bool Flashes(object? from, object? to) => from is SolidColorBrush { Color: var a } && to is SolidColorBrush { Color: var b }
            && a.A < 128 != b.A < 128 && new[] { a.R - b.R, a.G - b.G, a.B - b.B }.Max(Math.Abs) > 40;
    }

    /// <summary>A minimised window has no room for its system buttons, and Windows says so with a number below zero.</summary>
    private static async Task CheckMinimisedAsync(Window window, FrameworkElement view)
    {
        var frame = (OverlappedPresenter)window.AppWindow.Presenter;
        var caption = window.AppWindow.TitleBar;
        var bar = (TitleBar)(view.FindName("Bar") ?? Look.Below(view).OfType<TitleBar>().First());
        double before = Room();
        frame.Minimize();
        ShellCheck.Last = $"the window is minimised, and its system buttons have {caption.RightInset}";
        await Seen(false);
        if (caption.RightInset >= 0) throw new InvalidOperationException($"The system buttons of a minimised window have {caption.RightInset}, so this checks nothing.");
        frame.Restore();
        await Seen(true);
        if (before <= 0 || Room() != before) throw new InvalidOperationException($"The system buttons had {before} of the title bar, and {Room()} after the window was minimised.");

        double Room() => ((Grid)VisualTreeHelper.GetChild(bar, 0)).ColumnDefinitions[^1].Width.Value;

        async Task Seen(bool visible)
        {
            var seen = new TaskCompletionSource();
            void Changed(object sender, WindowVisibilityChangedEventArgs e) { if (e.Visible == visible) seen.TrySetResult(); }
            window.VisibilityChanged += Changed;
            if (window.Visible == visible) seen.TrySetResult();
            await seen.Task.WaitAsync(TimeSpan.FromSeconds(5));
            window.VisibilityChanged -= Changed;
            for (int i = 0; i < 3; i++) // what the change queued, and what that queued
            {
                var done = new TaskCompletionSource();
                window.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, done.SetResult);
                await done.Task;
            }
        }
    }

    private static async Task CheckCaptionAsync(Window window, ShellView view, bool dark)
    {
        if (!Microsoft.UI.Windowing.AppWindowTitleBar.IsCustomizationSupported()) return;
        await FlushLayout();
        var caption = window.AppWindow.TitleBar;
        var search = (Button)view.FindName("SearchButton");
        var bar = (TitleBar)view.FindName("Bar");
        double scale = view.XamlRoot.RasterizationScale;
        var position = search.TransformToVisual(bar).TransformPoint(new Windows.Foundation.Point());
        double searchCenter = position.Y + search.ActualHeight / 2;
        double captionCenter = caption.Height / (2 * scale);
        double searchGap = bar.ActualWidth - (position.X + search.ActualWidth) - caption.RightInset / scale;
        if (caption.Height <= 0 || search.ActualWidth <= 0 || Math.Abs(searchCenter - captionCenter) > 1 || Math.Abs(searchGap - CaptionChrome.SearchGap) > 1)
            throw new InvalidOperationException($"Search center {searchCenter:F1}, native caption center {captionCenter:F1}, gap {searchGap:F1} at {scale}x DPI.");

        // Elsewhere on the title bar a click moves the window.
        double x = (position.X + search.ActualWidth / 2) * scale, y = searchCenter * scale;
        var clickable = Microsoft.UI.Input.InputNonClientPointerSource.GetForWindowId(window.AppWindow.Id).GetRegionRects(Microsoft.UI.Input.NonClientRegionKind.Passthrough);
        if (!clickable.Any(area => x >= area.X && x < area.X + area.Width && y >= area.Y && y < area.Y + area.Height))
            throw new InvalidOperationException($"A click on Search at {x:F0},{y:F0} moves the window: only {string.Join("; ", clickable.Select(area => $"{area.X},{area.Y} {area.Width}x{area.Height}"))} is for the page.");

        if (new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast) return;
        CheckInk(dark);
        view.ShowTheme(dark ? ShellTheme.Light : ShellTheme.Dark);
        view.UpdateLayout();
        await FlushLayout();
        CheckInk(!dark);
        view.ShowTheme(dark ? ShellTheme.Dark : ShellTheme.Light);
        view.UpdateLayout();
        await FlushLayout();
        CheckInk(dark);

        async Task FlushLayout()
        {
            var laidOut = new TaskCompletionSource();
            window.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, laidOut.SetResult);
            await laidOut.Task;
            view.UpdateLayout();
        }

        void CheckInk(bool expectedDark)
        {
            var ink = Look.Of(view).Brush("Label").Color;
            ink.A = byte.MaxValue;
            if ((view.ActualTheme == ElementTheme.Dark) != expectedDark || caption.ButtonForegroundColor != ink || caption.ButtonInactiveForegroundColor != ink)
                throw new InvalidOperationException($"The native caption buttons do not match the {view.ActualTheme} background (expected dark: {expectedDark}, ink: {ink}, active: {caption.ButtonForegroundColor}, inactive: {caption.ButtonInactiveForegroundColor}).");
        }
    }

    /// <summary>Pictures are decoded in the background and would be missing from a capture made as soon as the page is laid out.</summary>
    private static async Task ImagesAsync(DependencyObject parent)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is Image { Source: BitmapImage { PixelWidth: 0 } picture })
            {
                var decoded = new TaskCompletionSource();
                picture.ImageOpened += (_, _) => decoded.TrySetResult();
                picture.ImageFailed += (_, e) => decoded.TrySetException(new InvalidOperationException(e.ErrorMessage));
                if (picture.PixelWidth == 0) await decoded.Task.WaitAsync(TimeSpan.FromSeconds(5));
            }
            await ImagesAsync(child);
        }
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);
}
