using System.Globalization;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>What Home's week, mosaic and semester show: the Mac's HomeLayoutsTests, with its numbers. Now is Wednesday 2 December 2026, 10:43.</summary>
public sealed class HomeLayoutTests
{
    private static readonly Dictionary<string, string> Texts = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
        .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
    private static readonly EngineText Text = new(key => Texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());

    private static DateTimeOffset Day(int month, int day, int hour = 17) => new(2026, month, day, hour, 0, 0, TimeSpan.Zero);

    [Fact]
    public void The_lists_end_after_a_whole_row()
    {
        double[] lessons = [.. Enumerable.Repeat(48d, 12)], files = [40, .. Enumerable.Repeat(48d, 9)];
        for (double height = 200; height <= 1100; height += 7)
        {
            var (first, space) = HomeSplit.Of(height, 1.2, lessons, files);
            Assert.InRange(space, HomeSplit.Space, HomeSplit.Space + 17); // under a row, for three of them or more
            Assert.True(EndsARow(lessons, first, space), $"the lessons at {height}: {first}");
            Assert.True(EndsARow(files, height - first, space) || height - first >= files.Sum() + files.Length * space, $"the files at {height}: {height - first}");
        }

        static bool EndsARow(double[] rows, double height, double space)
        {
            double end = 0;
            return rows.Any(row => Math.Abs((end += row + space) - height) < .01);
        }
    }

    [Fact]
    public void Lists_that_fit_keep_their_parts()
    {
        var (first, space) = HomeSplit.Of(605, 1.2, [48, 48], [48]);
        Assert.Equal((330, HomeSplit.Space), (Math.Round(first, 6), space));
        Assert.Equal((550, HomeSplit.Space), HomeSplit.Of(605, 1.2, [.. Enumerable.Repeat(48d, 11)], [48]));
    }

    private static HomeLesson Lesson(long course, int number, DateTimeOffset when, bool done = false, double fraction = 0, long? minutes = 90, bool isNew = false) =>
        new($"{course}:{number}", course, number, $"T{number}", "Lezione", when, minutes, done ? 1 : fraction, done, isNew, true, true, false, false, null);

    private static HomeCourse Course(long id, HomeLesson[] lessons, HomeCardsItemStatus status = HomeCardsItemStatus.ABitBehind, long files = 0, bool signIn = false)
    {
        var left = lessons.Where(lesson => !lesson.IsDone).ToArray();
        long hours = (long)Math.Round(left.Sum(lesson => (lesson.Minutes ?? 0) * (1 - lesson.Fraction)) / 60, MidpointRounding.AwayFromZero);
        return new(new(id, $"C{id}", $"Course {id}", id, lessons.Length, left.Length, hours, 0, files, left.Length == 0 ? HomeCardsItemStatus.CaughtUp : status,
            (left.FirstOrDefault(lesson => lesson.Fraction > 0) ?? left.FirstOrDefault())?.Id, left.LastOrDefault()?.Id, lessons.Length > 0, null, [], HomeCardsItemLessonsState.Loaded, false, false, null, lessons), Text, signIn);
    }

    /// <summary>The numbers of the last time, while the list is not here.</summary>
    private static HomeCourse Pending(long id, HomeCardsItemLessonsState state, int total = 0, int toWatch = 0, long hours = 0) =>
        new(new(id, $"C{id}", $"Course {id}", id, total, toWatch, hours, 0, 0, HomeCardsItemStatus.Behind, null, null, total > 0, null, [], state, true, false, null, []), Text, false);

    private static HomePlans Plans(params HomeCourse[] courses) => new(Text, courses, hasRecordings: true);
    private static HomePlans Files(params HomeCourse[] courses) => new(Text, courses, hasRecordings: false);

    // ----- Treemap -----

    [Fact]
    public void Tiles_fill_the_box_in_proportion_without_overlapping()
    {
        double[] weights = [.3, .2, .2, .15, .1, .05];
        var frames = HomeLayoutMath.Squarify(weights, 428, 420);
        Assert.Equal(6, frames.Length);
        for (int i = 0; i < frames.Length; i++)
        {
            var a = frames[i];
            Assert.Equal(weights[i], a.Width * a.Height / (428 * 420), 4);
            Assert.True(a.X >= -.001 && a.Y >= -.001 && a.X + a.Width <= 428.001 && a.Y + a.Height <= 420.001);
            foreach (var b in frames[(i + 1)..])
                Assert.True(Math.Min(a.X + a.Width, b.X + b.Width) - Math.Max(a.X, b.X) <= .001 || Math.Min(a.Y + a.Height, b.Y + b.Height) - Math.Max(a.Y, b.Y) <= .001);
        }
    }

    [Fact]
    public void Tiles_land_where_the_macs_do()
    {
        var order = HomeLayoutMath.MosaicWeights([15, 8, 4, 17]);
        Assert.Equal([3, 0, 1, 2], order.Select(item => item.Index));
        var frames = HomeLayoutMath.Squarify([.. order.Select(item => item.Weight)], 428, 420);
        Assert.Equal((0, 0), (frames[0].X, frames[0].Y));
        Assert.Equal(frames[0].X, frames[1].X); // the first two share the left column
        Assert.True(frames[2].X > 0 && frames[0].Width > frames[3].Width);
    }

    [Fact]
    public void Nothing_to_show_makes_no_tiles()
    {
        Assert.Empty(HomeLayoutMath.Squarify([], 10, 10));
        Assert.Empty(HomeLayoutMath.Squarify([1], 0, 10));
        Assert.Empty(HomeLayoutMath.Squarify([0, 0], 10, 10));
        Assert.Equal(2, HomeLayoutMath.MosaicWeights([0, 0]).Length);
    }

    [Fact]
    public void No_course_gets_too_small_and_equal_ones_keep_their_order()
    {
        Assert.All(HomeLayoutMath.MosaicWeights([100, 1, 1, 1, 1, 1, 1]), item => Assert.True(item.Weight >= .1 - 1e-9));
        Assert.Equal([0, 1, 2, 3], HomeLayoutMath.MosaicWeights([1, 1, 1, 1]).Select(item => item.Index));
    }

    [Theory]
    [InlineData(250, 200, HomeTileSize.ExtraLarge)]
    [InlineData(249, 200, HomeTileSize.Large)]
    [InlineData(140, 130, HomeTileSize.Large)]
    [InlineData(139, 130, HomeTileSize.Medium)]
    [InlineData(100, 90, HomeTileSize.Medium)]
    [InlineData(100, 89, HomeTileSize.Small)]
    public void The_size_of_a_tile_says_how_much_fits(double width, double height, object size) => Assert.Equal((HomeTileSize)size, HomeLayoutMath.TileSize(width, height));

    // ----- Column -----

    [Fact]
    public void Past_thirty_lessons_a_bar_stands_for_its_neighbours()
    {
        var lessons = Enumerable.Range(0, 60).Select(i => new HomeCardsItemHistogramItem(i % 2, i == 59)).ToArray();
        var bars = HomeLayoutMath.Bars(lessons).ToArray();
        Assert.Equal(30, bars.Length);
        Assert.All(bars, bar => Assert.Equal(.5, bar.Watched));
        Assert.Equal([29], Enumerable.Range(0, 30).Where(i => bars[i].IsNew));
        Assert.Equal(lessons[..30].Select(lesson => (lesson.Watched, lesson.IsNew)), HomeLayoutMath.Bars(lessons[..30]));
        Assert.Equal(30, HomeLayoutMath.Bars(lessons[..31]).Count());
        Assert.Empty(HomeLayoutMath.Bars([]));
    }

    // ----- Weeks -----

    [Theory]
    [InlineData(2026, 12, 2)]
    [InlineData(2026, 12, 6)] // a Sunday ends its week
    [InlineData(2026, 11, 30)]
    public void A_week_starts_on_Monday(int year, int month, int day) => Assert.Equal(new DateOnly(2026, 11, 30), HomeLayoutMath.Monday(new(year, month, day)));

    [Fact]
    public void A_moved_lesson_does_not_add_a_day()
    {
        var days = new List<DateOnly>();
        for (int week = 0; week < 8; week++) days.AddRange([new DateOnly(2026, 11, 3).AddDays(7 * week), new DateOnly(2026, 11, 5).AddDays(7 * week)]);
        days.Add(new(2026, 11, 13));
        Assert.Equal([DayOfWeek.Tuesday, DayOfWeek.Thursday], HomeLayoutMath.LectureWeekdays([.. days.Order()]).Order());
        Assert.Empty(HomeLayoutMath.LectureWeekdays([]));
    }

    /// <summary>Mondays and Wednesdays.</summary>
    private static HomeLesson[] TwoAWeek() =>
        [Lesson(1, 1, Day(11, 16), done: true), Lesson(1, 2, Day(11, 18), done: true), Lesson(1, 3, Day(11, 23), done: true), Lesson(1, 4, Day(11, 25), fraction: .5), Lesson(1, 5, Day(11, 30), isNew: true)];

    [Fact]
    public void The_week_has_each_course_on_its_days()
    {
        var featured = new HashSet<string>();
        var plan = Plans(Course(1, TwoAWeek())).Week(featured);
        Assert.Equal(("30 nov – 4 dic", "23 nov – 27 nov"), (plan.Current.Range, plan.Last.Range));
        Assert.Equal(["LUN 30 False ToDo L5 · 1 h 30 True", "MAR 1 False", "MER 2 True Today Oggi in aula False", "GIO 3 False", "VEN 4 False"], Lines(plan.Current));
        Assert.Equal(["LUN 23 False Done L3 · Fatta False", "MAR 24 False", "MER 25 False Part L4 · 50% False", "GIO 26 False", "VEN 27 False"], Lines(plan.Last));
        Assert.Equal(["1:3", "1:4", "1:5"], featured.Order());
        Assert.Null(plan.Older);

        static IEnumerable<string> Lines(HomeWeek week) => week.Days.Select(day => string.Join(' ', day.Slots.Select(slot => $"{slot.Kind} {slot.Line} {slot.IsNew}").Prepend($"{day.Name} {day.Date.Day} {day.IsToday}")));
    }

    [Fact]
    public void A_day_without_its_recording_says_whether_it_is_past()
    {
        // Tuesdays and Fridays, with nothing yet for yesterday.
        var course = Course(1, [Lesson(1, 1, Day(11, 17)), Lesson(1, 2, Day(11, 20)), Lesson(1, 3, Day(11, 24)), Lesson(1, 4, Day(11, 27))]);
        Assert.Equal([(HomeSlotKind.Wait, "In arrivo"), (HomeSlotKind.Next, "")], Plans(course).Week([]).Current.Days.SelectMany(day => day.Slots).Select(slot => (slot.Kind, slot.Line)));
        var featured = new HashSet<string>();
        var off = Files(course).Week(featured);
        Assert.Equal([HomeSlotKind.Past, HomeSlotKind.Next], off.Current.Days.SelectMany(day => day.Slots).Select(slot => slot.Kind));
        Assert.Empty(featured);
        Assert.Null(off.Older);
    }

    [Fact]
    public void A_week_is_dense_with_three_courses_on_a_day()
    {
        Assert.True(Plans([.. Enumerable.Range(1, 3).Select(id => Course(id, TwoAWeek()))]).Week([]).Current.IsDense);
        Assert.False(Plans([.. Enumerable.Range(1, 2).Select(id => Course(id, TwoAWeek()))]).Week([]).Current.IsDense);
    }

    [Fact]
    public void What_is_left_from_before_last_week_is_one_bar()
    {
        var older = Plans(Course(1, [Lesson(1, 1, Day(11, 9), minutes: 60), Lesson(1, 2, Day(11, 11), done: true), Lesson(1, 3, Day(11, 16), minutes: 120), Lesson(1, 4, Day(11, 25))])).Week([]).Older!;
        Assert.Equal("2 lezioni più indietro · ~3 h", older.Text);
        Assert.Equal(3, Assert.Single(older.Parts).Hours);
        Assert.Equal("1 lezione più indietro · ~1 h", Plans(Course(1, [Lesson(1, 1, Day(11, 9), minutes: 60)])).Week([]).Older!.Text);
    }

    [Fact]
    public void A_slot_says_its_day()
    {
        var slots = Plans(Course(1, TwoAWeek())).Week([]).Current.Days.SelectMany(day => day.Slots);
        Assert.Equal(["Course 1, T5, lun 30 nov, L5 · 1 h 30", "Course 1, mer 2 dic, Oggi in aula"], slots.Select(slot => slot.Label));
    }

    /// <summary>What the grid has no place for stays in the list on the right.</summary>
    [Fact]
    public void Only_the_lessons_in_the_grid_leave_the_list()
    {
        var featured = new HashSet<string>();
        var plan = Plans(Course(1, [Lesson(1, 1, Day(11, 30)), Lesson(1, 2, Day(11, 30, 18)), Lesson(1, 3, Day(12, 5))])).Week(featured);
        Assert.Equal(["1:1"], featured);
        Assert.Equal(["1:1"], plan.Current.Days.SelectMany(day => day.Slots).Select(slot => slot.Lesson?.Id).OfType<string>());
    }

    // ----- Semester -----

    [Fact]
    public void The_weekend_counts_and_the_weeks_to_come_do_not()
    {
        var plan = Plans(Course(1, [Lesson(1, 1, Day(12, 1)), Lesson(1, 2, Day(12, 5), minutes: null), Lesson(1, 3, Day(12, 7))])).Semester();
        Assert.Equal(["1:1", "1:2"], Assert.Single(plan.Weeks).Boxes.Select(box => box.LessonId).OfType<string>());
        Assert.Equal(1.5 / plan.MaxHours, plan.Weeks[0].Boxes[^1].Share, 3); // as long as the others when nobody knows
    }

    [Fact]
    public void The_chart_ends_at_the_next_five_hours()
    {
        var plan = Plans(Course(1, [Lesson(1, 1, Day(11, 30), minutes: 180), Lesson(1, 2, Day(12, 1), minutes: 180)])).Semester();
        Assert.Equal(10, plan.MaxHours);
        Assert.Equal(.6, plan.Weeks[^1].Boxes.Sum(box => box.Share), 3);
        Assert.Equal([2, 4, 6, 8], plan.Lines);
        Assert.Equal(5, Plans(Course(1, [Lesson(1, 1, Day(12, 1), minutes: 30)])).Semester().MaxHours);
        Assert.Equal([2, 4], Plans(Course(1, [Lesson(1, 1, Day(12, 1), minutes: 30)])).Semester().Lines);
        Assert.Equal([5, 10], Plans(Course(1, [Lesson(1, 1, Day(12, 1), minutes: 660)])).Semester().Lines);
    }

    [Fact]
    public void Only_the_latest_fourteen_weeks_fit()
    {
        var plan = Plans(Course(1, [.. Enumerable.Range(0, 20).Select(i => Lesson(1, i + 1, Day(12, 2).AddDays(-7 * (19 - i))))])).Semester();
        Assert.Equal(14, plan.Weeks.Count);
        Assert.Equal("1:20", Assert.Single(plan.Weeks[^1].Boxes).LessonId);
        Assert.Equal("1:7", Assert.Single(plan.Weeks[0].Boxes).LessonId);
        Assert.Equal([("ago", 0), ("set", 1), ("ott", 5), ("nov", 9)], plan.Months); // 31 August, 7 September, 5 October, 2 November
    }

    [Fact]
    public void This_week_also_has_the_days_to_come()
    {
        var plan = Plans(Course(1, TwoAWeek())).Semester();
        Assert.Equal([HomeBoxKind.Done, HomeBoxKind.Done], plan.Weeks[0].Boxes.Select(box => box.Kind));
        Assert.Equal([HomeBoxKind.Done, HomeBoxKind.Part], plan.Weeks[1].Boxes.Select(box => box.Kind));
        Assert.Equal([(HomeBoxKind.ToDo, "Course 1, L5 · T5, lun 30 nov, da guardare"), (HomeBoxKind.Future, "Course 1, mer 2 dic, in arrivo")], plan.Weeks[2].Boxes.Select(box => (box.Kind, box.Label)));
        Assert.Equal("3 di 5 lezioni viste", plan.Note);
        var off = Files(Course(1, TwoAWeek())).Semester();
        Assert.All(off.Weeks.SelectMany(week => week.Boxes), box => Assert.Equal((HomeBoxKind.Plain, null), (box.Kind, box.LessonId)));
        Assert.Equal("solo il ritmo delle lezioni", off.Note);
    }

    // ----- Start here -----

    [Fact]
    public void The_course_furthest_behind_comes_first()
    {
        var almost = Course(2, [.. Enumerable.Range(1, 10).Select(i => Lesson(2, i, Day(11, i + 1), done: i <= 9))], HomeCardsItemStatus.AlmostCaughtUp);
        var behind = Course(1, [.. Enumerable.Range(1, 10).Select(i => Lesson(1, i, Day(11, i + 1), done: i <= 2))], HomeCardsItemStatus.Behind);
        Assert.Equal(new HomeGo(HomeGoKind.Play, "Parti da C1", "L3 · T3", "Il più indietro · ~12 h", "Inizia", 1, "C1", 1, "1:3"), Plans(almost, behind).Go());
        Assert.Equal("Ti resta solo questo · ~2 h", Plans(almost).Go().Why);
        Assert.Equal("Il più da recuperare · ~2 h", Plans(almost, Course(3, [Lesson(3, 1, Day(11, 2), minutes: 60)], HomeCardsItemStatus.AlmostCaughtUp)).Go().Why);
    }

    [Fact]
    public void The_button_says_what_happens()
    {
        Assert.Equal("Riprendi", Plans(Course(1, TwoAWeek())).Go().Button);
        Assert.Equal(("Accedi", true), (Plans(Course(1, TwoAWeek(), signIn: true)).Go().Button, Plans(Course(1, TwoAWeek(), signIn: true)).Go().NeedsSignIn));
    }

    [Fact]
    public void Without_anything_to_start_it_says_why()
    {
        var done = Course(1, [Lesson(1, 1, Day(11, 23), done: true), Lesson(1, 2, Day(11, 30), done: true)]);
        Assert.Equal(new HomeGo(HomeGoKind.CaughtUp, "Tutto in pari", Why: "Prossima lezione · lun 7 dic · C1"), Plans(done).Go());
        Assert.Equal("Hai visto tutte le lezioni", Plans().Go().Why);
        Assert.Equal(new HomeGo(HomeGoKind.Files, "3 file nuovi da aprire", Button: "Novità"), Files(Course(1, [], files: 2), Course(2, [], files: 1)).Go());
        Assert.Equal("1 file nuovo da aprire", Files(Course(1, [], files: 1)).Go().Eyebrow);
        Assert.Equal(new HomeGo(HomeGoKind.CaughtUp, "Niente di nuovo", Why: "Oggi niente lezioni"), Files(Course(1, [])).Go());
    }

    [Fact]
    public void Today_and_the_next_day_with_lessons()
    {
        var wednesday = Course(1, [Lesson(1, 1, Day(11, 25))]);
        var thursday = Course(2, [Lesson(2, 1, Day(11, 26))]);
        Assert.Equal(new HomeToday("Oggi in aula · C1", "Domani · C2"), Plans(wednesday, thursday).Today());
        Assert.Equal(new HomeToday("Oggi niente lezioni", null), Plans().Today());
    }

    // ----- Mosaic -----

    [Fact]
    public void With_nothing_left_every_tile_is_the_same()
    {
        HomeCourse[] done = [.. Enumerable.Range(1, 2).Select(id => Course(id, [Lesson(id, 1, Day(11, 2), done: true)]))];
        var plan = Plans(done).Mosaic(Plans(done).Go());
        Assert.Equal((true, "In pari", "in pari", 2, 0), (plan.AllCaughtUp, plan.Number, plan.Note, plan.Tiles.Count, plan.CaughtUp.Count));
        Assert.Equal(plan.Tiles[0].Frame.Width * plan.Tiles[0].Frame.Height, plan.Tiles[1].Frame.Width * plan.Tiles[1].Frame.Height, 9);
        Assert.All(plan.Tiles, tile => Assert.Equal((false, ""), (tile.IsHot, tile.Amount)));
    }

    [Fact]
    public void The_hours_left_make_the_tiles_and_the_rest_are_below()
    {
        var most = Course(1, [.. Enumerable.Range(1, 10).Select(i => Lesson(1, i, Day(11, 2).AddDays(i)))], HomeCardsItemStatus.Behind);
        var some = Course(2, [Lesson(2, 1, Day(11, 25))]);
        var none = Course(3, [Lesson(3, 1, Day(11, 25), done: true)]);
        var plan = Plans(some, none, most).Mosaic(Plans(some, none, most).Go());
        Assert.Equal([2, 1], plan.Tiles.Select(tile => tile.CourseId));
        Assert.Equal([3], plan.CaughtUp);
        Assert.Equal(("17", "h", "11 lezioni da guardare", "ore da guardare, per corso"), (plan.Number, plan.Unit, plan.Caption, plan.Note));
        Assert.Equal((true, HomeTileSize.ExtraLarge, "Course 1", "15 h", "da guardare", "10 lezioni"), (plan.Tiles[1].IsHot, plan.Tiles[1].Size, plan.Tiles[1].Name, plan.Tiles[1].Amount, plan.Tiles[1].Unit, plan.Tiles[1].Lessons));
        Assert.False(plan.Tiles[0].IsHot);
    }

    [Theory]
    [InlineData(1, "meno di una settimana di lezioni")]
    [InlineData(2, "circa una settimana di lezioni")]
    [InlineData(6, "circa 3 settimane di lezioni")]
    public void The_hours_are_also_weeks_of_lectures(int lessons, string text)
    {
        // Mondays and Wednesdays, 90 minutes: 3 hours a week.
        var days = new[] { Day(11, 9), Day(11, 11), Day(11, 16), Day(11, 18), Day(11, 23), Day(11, 25) };
        var course = Course(1, [.. days.Select((day, i) => Lesson(1, i + 1, day, done: i < 6 - lessons))]);
        Assert.Equal(text, Plans(course).Mosaic(Plans(course).Go()).Detail);
    }

    [Fact]
    public void Saved_numbers_count_but_start_nothing()
    {
        var pending = Pending(1, HomeCardsItemLessonsState.Loading, total: 7, toWatch: 6, hours: 6);
        Assert.Equal(new HomeGo(HomeGoKind.Pending, "Caricamento…"), Plans(pending).Go());
        var plan = Plans(pending).Mosaic(Plans(pending).Go());
        Assert.Equal((1, "6", "6 lezioni da guardare", false), (plan.Tiles.Count, plan.Number, plan.Caption, plan.AllCaughtUp));

        var loaded = Course(2, [Lesson(2, 1, Day(11, 1), minutes: 60)]);
        Assert.Equal((2, "Lezione disponibile · ~1 h"), (Plans(pending, loaded).Go().CourseId, Plans(pending, loaded).Go().Why));
        Assert.Equal("7", Plans(pending, loaded).Mosaic(Plans(pending, loaded).Go()).Number);

        var unknown = Pending(3, HomeCardsItemLessonsState.Failed);
        foreach (var plans in new[] { Plans(unknown), Plans(Course(2, [Lesson(2, 1, Day(11, 1), done: true)]), unknown) })
            Assert.Equal(("—", "Non aggiornato", false), (plans.Mosaic(plans.Go()).Number, plans.Mosaic(plans.Go()).Caption, plans.Mosaic(plans.Go()).AllCaughtUp));
    }

    [Fact]
    public void Without_recordings_the_tiles_are_the_new_files()
    {
        var plan = Files(Course(1, [], files: 3), Course(2, []), Course(3, [], files: 1)).Mosaic(Files().Go());
        Assert.Equal([(1, "3", "file nuovi"), (3, "1", "")], plan.Tiles.Select(tile => (tile.CourseId, tile.Amount, tile.Unit)));
        Assert.Equal(("4", "file nuovi", "Registrazioni non attive", "solo materiali", 0), (plan.Number, plan.Unit, plan.Caption, plan.Detail, plan.CaughtUp.Count));
        Assert.Equal(("0", "Niente di nuovo"), (Files(Course(1, [])).Mosaic(Files().Go()).Number, Files(Course(1, [])).Mosaic(Files().Go()).Caption));
    }

    [Fact]
    public void Equal_facts_make_equal_plans()
    {
        HomePlans Same() => Plans(Course(1, TwoAWeek()), Course(2, TwoAWeek()));
        Assert.Equal(Same().Week([]), Same().Week([]));
        Assert.Equal(Same().Mosaic(Same().Go()), Same().Mosaic(Same().Go()));
        Assert.Equal(Same().Semester(), Same().Semester());
    }
}
