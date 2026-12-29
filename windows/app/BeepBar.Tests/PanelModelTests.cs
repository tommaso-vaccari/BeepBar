using System.Globalization;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>What the tray panel says in each state. The expected texts are those of the Win* tray boards.</summary>
public class PanelModelTests
{
    private static readonly Dictionary<string, string> Italian =
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private static readonly PanelModelBuilder Builder = new(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());

    private static PanelModel.Source Board(string board)
    {
        using var json = typeof(PanelModelTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        var documents = new ParityFixtures(json).Documents(board);
        T Read<T>(int model) where T : IVersioned => ContractJson.Parse<T>(documents[(model, 0)]);
        return new(Read<TrayModel>(Model.Tray), Read<HomeModel>(Model.Home), Read<SyncStatusModel>(Model.SyncStatus), Read<SettingsModel>(Model.Settings),
            id => documents.TryGetValue((Model.Course, id), out var course) ? ContractJson.Parse<CourseModel>(course) : null);
    }

    private static PanelModel Panel(string board, PanelAction? undo = null) => Builder.Build(Board(board), undo);

    [Theory]
    [InlineData("WinTray", "Ok", "Tutto aggiornato", "alle 10:42 · 5 file nuovi")]
    [InlineData("WinTraySyncing", "Syncing", "Sincronizzazione in corso…", "7 di 11 file · NAML")]
    [InlineData("WinTrayPending", "Ok", "Tutto aggiornato", "alle 10:42 · 5 file nuovi")]
    [InlineData("WinTrayPolimi", "Ok", "Tutto aggiornato", "alle 10:42 · 5 file nuovi")]
    [InlineData("WinTrayWebeep", "Warning", "Accesso a WeBeep scaduto", "materiali fermi a ieri 18:20")]
    [InlineData("WinTrayOffline", "Paused", "Nessuna connessione", "riprovo appena torna la rete")]
    [InlineData("WinTraySaver", "Paused", "In pausa · Risparmio dati", "aspetto il Wi-Fi")]
    [InlineData("WinTrayIncomplete", "Warning", "Sincronizzazione incompleta", "WeBeep non risponde per NMPDE · riprovo alle 11:42")]
    [InlineData("WinTrayNoFolder", "Warning", "Sincronizzazione ferma", "manca la cartella")]
    [InlineData("WinTrayNoRec", "Ok", "Tutto aggiornato", "alle 10:42 · 5 file nuovi")]
    [InlineData("WinTrayCaughtUp", "Ok", "Tutto aggiornato", "alle 10:42 · nessuna novità")]
    [InlineData("WinTray5", "Ok", "Tutto aggiornato", "alle 10:42 · 6 file nuovi")]
    public void The_header_says_how_the_sync_stands(string board, string tone, string title, string subtitle)
    {
        var header = Panel(board).Header;
        Assert.Equal((tone, title, subtitle), (header.Tone.ToString(), header.Title, header.Subtitle));
    }

    [Fact]
    public void A_question_about_the_folder_comes_before_the_files_to_resolve()
    {
        var panel = Builder.Build(Board("WinTrayPending") with { Folder = new("Conferma la cartella", "Vuoi usarla?") }, null);
        Assert.Equal(new PanelBanner("Conferma la cartella", "Vuoi usarla?", "Gestisci", new(PanelCommand.AnswerFolder)), panel.Banner);
    }

    [Fact]
    public void Times_of_another_day_read_well()
    {
        var board = Board("WinTray");
        var old = board with { Tray = board.Tray! with { LastSyncAt = new(2026, 12, 1, 17, 20, 0, TimeSpan.Zero) } };
        Assert.Equal("ieri 18:20 · 5 file nuovi", Builder.Build(old, null).Header.Subtitle);
        board = Board("WinTrayIncomplete");
        DateTimeOffset next = new(2026, 12, 2, 23, 10, 0, TimeSpan.Zero);
        var late = board with { Tray = board.Tray! with { NextAutomaticRun = next }, Sync = board.Sync! with { NextAutomaticRun = next } };
        Assert.EndsWith("· riprovo alle 00:10", Builder.Build(late, null).Header.Subtitle);
    }

    [Theory]
    [InlineData("WinTrayPending", "3 file da risolvere", "scegli cosa tenere", "Risolvi", "Resolve")]
    [InlineData("WinTrayPolimi", "Accesso Polimi scaduto", "le lezioni restano qui", "Accedi", "SignInPolimi")]
    [InlineData("WinTrayWebeep", "Accedi di nuovo", "i materiali sono fermi", "Accedi", "SignInWeBeep")]
    [InlineData("WinTrayNoFolder", @"Non trovo Documenti\Polimi", "spostata in Esplora file?", "Scegli…", "ChooseFolder")]
    public void A_state_that_needs_the_user_has_a_banner(string board, string title, string subtitle, string button, string command) =>
        Assert.Equal(new PanelBanner(title, subtitle, button, new(Enum.Parse<PanelCommand>(command))), Panel(board).Banner);

    [Theory]
    [InlineData("WinTray")]
    [InlineData("WinTraySyncing")]
    [InlineData("WinTrayOffline")]
    [InlineData("WinTraySaver")]
    [InlineData("WinTrayIncomplete")]
    [InlineData("WinTrayNoRec")]
    [InlineData("WinTrayCaughtUp")]
    public void A_state_that_resolves_by_itself_has_no_banner(string board) => Assert.Null(Panel(board).Banner);

    [Theory]
    [InlineData("WinTray", "27 da guardare · ~43 h")]
    [InlineData("WinTray3", "17 da guardare · ~26 h")]
    [InlineData("WinTrayNoRec", "5 file nuovi")]
    [InlineData("WinTrayCaughtUp", "Tutto fatto")]
    public void The_list_header_sums_what_is_left(string board, string detail) => Assert.Equal(detail, Panel(board).CoursesDetail);

    [Fact]
    public void A_running_sync_offers_stop_and_a_stopping_one_waits()
    {
        var source = Board("WinTraySyncing");
        Assert.Equal((PanelButton.Stop, true), (Builder.Build(source).Header.Button, Builder.Build(source).Header.ButtonEnabled));

        var stopping = Builder.Build(source with { Tray = source.Tray! with { Icon = TrayIcon.Cancelling } }).Header;
        Assert.Equal((PanelButton.Stop, false, "Annullamento in corso"), (stopping.Button, stopping.ButtonEnabled, stopping.Title));
    }

    [Fact]
    public void A_sync_can_be_stopped_whatever_state_the_icon_shows()
    {
        var source = Board("WinTrayPolimi");
        var header = Builder.Build(source with { Tray = source.Tray! with { CanStop = true } }).Header;
        Assert.Equal((PanelTone.Syncing, PanelButton.Stop, true), (header.Tone, header.Button, header.ButtonEnabled));
    }

    [Fact]
    public void A_lesson_watched_a_little_more_is_a_new_value()
    {
        var course = Panel("WinTray").Courses[0];
        var bars = course.Histogram.ToArray();
        bars[^2] = bars[^2] with { Watched = .5 };
        Assert.Equal(course, course with { Histogram = [.. course.Histogram] });
        Assert.NotEqual(course, course with { Histogram = bars });
    }

    [Fact]
    public void The_hero_resumes_the_next_lesson()
    {
        var hero = Assert.IsType<PanelLesson>(Panel("WinTray").Hero);
        Assert.Equal(("Riprendi", "NAML", "L15 · Gradient descent and momentum", "62% · 36 min rimasti", 0.62),
            (hero.Eyebrow, hero.Course, hero.Title, hero.Subtitle, hero.Fraction));
        Assert.Equal(new PanelAction(PanelCommand.Play, 101, "l101-15"), hero.Play.Action);
        Assert.Equal(("Fatta", new PanelAction(PanelCommand.MarkDone, 101, "l101-15")), (hero.Mark!.Text, hero.Mark.Action));
    }

    [Fact]
    public void An_untouched_lesson_is_next_not_resumed()
    {
        var source = Board("WinTray");
        var hero = Assert.IsType<PanelLesson>(Builder.Build(source with
        {
            Tray = source.Tray! with { NextLesson = source.Tray.NextLesson! with { CourseId = 103, LessonId = "l103-21", Number = 21, Title = "CUDA streams" } },
        }).Hero);
        Assert.Equal(("Prossima lezione", "Da iniziare · 1 h 31", 0.0), (hero.Eyebrow, hero.Subtitle, hero.Fraction));
    }

    [Fact]
    public void An_expired_polimi_sign_in_replaces_play_and_hides_the_bar_and_done()
    {
        var hero = Assert.IsType<PanelLesson>(Panel("WinTrayPolimi").Hero);
        Assert.Equal(("Accedi con Polimi per riprodurre", null, null), (hero.Subtitle, hero.Fraction, hero.Mark));
        Assert.Equal(PanelCommand.SignInPolimi, hero.Play.Action.Command);
    }

    [Fact]
    public void Without_lessons_the_hero_is_about_files()
    {
        Assert.Equal(new PanelSummary(true, "5 file nuovi", "in 3 corsi · ultimo: Lecture 24 - Graph neural networks.pdf"), Panel("WinTrayNoRec").Hero);
        Assert.Equal(["3 file nuovi", "1 file nuovo", "Nessuna novità", "1 file nuovo"], Panel("WinTrayNoRec").Courses.Select(course => course.Meta));
        Assert.All(Panel("WinTrayNoRec").Courses, course => Assert.Empty(course.Histogram));
    }

    [Fact]
    public void When_everything_is_done_the_hero_and_the_rows_say_so()
    {
        var panel = Panel("WinTrayCaughtUp");
        Assert.Equal(new PanelSummary(false, "Tutto in pari", "Hai visto tutte le lezioni · nessuna novità"), panel.Hero);
        Assert.All(panel.Courses, course => Assert.Equal(("Tutte fatte", "In pari", true), (course.Meta, course.StatusText, course.OpensPage)));
    }

    [Fact]
    public void A_course_row_shows_title_amount_and_status()
    {
        var courses = Panel("WinTray").Courses;
        Assert.Equal(["NAML", "AMSC", "Parallel Computing", "NMPDE"], courses.Select(course => course.Title));
        Assert.Equal(["10 da guardare", "5 da guardare", "2 da guardare", "10 da guardare"], courses.Select(course => course.Meta));
        Assert.Equal(["Un po' indietro", "Un po' indietro", "Quasi in pari", "Indietro"], courses.Select(course => course.StatusText));
        Assert.Equal(("1 nuova", 4L, 14L, 24L, "14 di 24 lezioni fatte, 1 lezione nuova"),
            (courses[0].New, courses[0].Updates, courses[0].Done, courses[0].Total, courses[0].ProgressLabel));
        Assert.Null(courses[2].New);
    }

    [Theory]
    [InlineData("054321 - PARALLEL COMPUTING (SMITH J.)", "PARALLEL COMPUTING")]
    [InlineData("Analisi e geometria", "Analisi e geometria")]
    [InlineData("Advanced methods for scientific computing", "PC")]
    [InlineData("(2026)", "PC")]
    public void Only_a_short_name_is_written_in_full(string name, string title)
    {
        var source = Board("WinTray");
        var card = source.Home!.Cards[2] with { Name = name };
        Assert.Equal(title, Builder.Build(source with { Home = source.Home with { Cards = [card] } }).Courses[0].Title);
    }

    [Fact]
    public void An_open_course_offers_its_lesson_class_attendance_files_and_page()
    {
        var detail = Builder.Detail(Board("WinTray"), 102)!;
        Assert.Equal("15 di 20 lezioni fatte · ~8 h ancora da guardare", detail.Status);
        Assert.Equal(("L17 · MPI collective operations", "38%", new PanelAction(PanelCommand.Play, 102, "l102-17")), (detail.Main!.Text, detail.Amount, detail.Main.Action));
        Assert.Equal(("In aula", new PanelAction(PanelCommand.MarkDone, 102, "l102-20")), (detail.Mark!.Text, detail.Mark.Action));
        Assert.Equal(("1 file nuovo", "Mostra il file nuovo"), (detail.Files!.Text, detail.Files.Label));
        Assert.Equal(new PanelAction(PanelCommand.OpenCourse, 102), detail.Open.Action);
        Assert.Equal("1 h 42", Builder.Detail(Board("WinTray"), 104)!.Amount);
    }

    [Fact]
    public void An_open_course_without_lessons_offers_only_files()
    {
        Assert.Equal("3 file nuovi", Builder.Detail(Board("WinTrayNoRec"), 101)!.Main!.Text);
        var quiet = Builder.Detail(Board("WinTrayNoRec"), 103)!;
        Assert.Equal((null, "Niente di nuovo dall'ultima sincronizzazione"), (quiet.Main, quiet.Note));
    }

    [Fact]
    public void A_mark_can_be_undone_in_its_own_course_only()
    {
        var undo = new PanelAction(PanelCommand.Undo, 101);
        var hero = Assert.IsType<PanelLesson>(Panel("WinTray", undo).Hero);
        Assert.Equal(("Annulla", undo), (hero.Mark!.Text, hero.Mark.Action));
        Assert.True(Builder.Detail(Board("WinTray"), 101, undo)!.IsUndo);
        Assert.False(Builder.Detail(Board("WinTray"), 102, undo)!.IsUndo);
        // Marking the last lesson left must not take the course's undo away.
        Assert.False(Panel("WinTrayCaughtUp", undo).Courses[0].OpensPage);
    }

    [Fact]
    public void A_course_that_left_the_panel_has_no_actions() => Assert.Null(Builder.Detail(Board("WinTray"), 999));

    [Fact]
    public void Without_the_models_the_panel_still_opens()
    {
        var panel = Builder.Build(new(null, null, null, null, _ => null));
        Assert.Equal(new PanelHeader(PanelTone.None, "BeepBar", "", PanelButton.Sync, false), panel.Header);
        Assert.Equal((null, null, "", false), (panel.Banner, panel.Hero, panel.CoursesDetail, panel.CanOpenFolder));
        Assert.Empty(panel.Courses);
    }

    [Fact]
    public void A_first_sync_that_never_ran_says_so()
    {
        var source = Board("WinTray");
        Assert.Equal("Non ancora sincronizzato", Builder.Build(source with { Tray = source.Tray! with { LastSyncAt = null } }).Header.Subtitle);
    }

    /// <summary>The view rebuilds only the sections whose values changed: equal state must give equal values.</summary>
    [Fact]
    public void The_same_state_gives_equal_values()
    {
        var (first, second) = (Panel("WinTray"), Panel("WinTray"));
        Assert.Equal((first.Header, first.Banner, first.Hero), (second.Header, second.Banner, second.Hero));
        Assert.Equal(first.Courses, second.Courses);
        Assert.NotEqual(first.Courses[0], second.Courses[0] with { Histogram = [] });
    }
}
