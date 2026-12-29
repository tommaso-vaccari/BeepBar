using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A place in a box, in its units or as shares of it.</summary>
internal readonly record struct HomeFrame(double X, double Y, double Width, double Height);

/// <summary>How much a tile of the mosaic can say.</summary>
internal enum HomeTileSize { Small, Medium, Large, ExtraLarge }

/// <summary>The rules of Home's layouts that need no words: a port of the Mac's HomeLayoutMath, which the tests pin.</summary>
internal static class HomeLayoutMath
{
    public const int MostBars = 30;

    public static DateOnly Monday(DateOnly day) => day.AddDays(-(((int)day.DayOfWeek + 6) % 7));

    /// <summary>There is no timetable: the days with at least a fifth of the last 16 lessons are those of the course, so one that was moved adds none.</summary>
    /// <param name="days">Oldest first.</param>
    public static HashSet<DayOfWeek> LectureWeekdays(ReadOnlySpan<DateOnly> days)
    {
        var recent = days[Math.Max(0, days.Length - 16)..];
        Span<int> counts = stackalloc int[7];
        foreach (var day in recent) counts[(int)day.DayOfWeek]++;
        var usual = new HashSet<DayOfWeek>();
        for (int i = 0; i < counts.Length; i++)
            if (counts[i] > 0 && counts[i] * 5 >= recent.Length) usual.Add((DayOfWeek)i);
        return usual;
    }

    /// <summary>The squarified treemap (Bruls, Huizing, van Wijk). Rows go along the shorter side and an equal ratio lets a row grow, or tiles land elsewhere than on the Mac.</summary>
    /// <param name="weights">In descending order.</param>
    public static HomeFrame[] Squarify(ReadOnlySpan<double> weights, double width, double height)
    {
        double total = 0;
        foreach (double weight in weights) total += weight;
        if (width <= 0 || height <= 0 || total <= 0) return [];
        var areas = new double[weights.Length];
        for (int i = 0; i < areas.Length; i++) areas[i] = weights[i] / total * width * height;

        var frames = new HomeFrame[areas.Length];
        double x = 0, y = 0;
        for (int start = 0; start < areas.Length;)
        {
            double side = Math.Min(width, height);
            int end = start + 1;
            while (end < areas.Length && Worst(areas.AsSpan(start, end + 1 - start), side) <= Worst(areas.AsSpan(start, end - start), side)) end++;
            double sum = Sum(areas.AsSpan(start, end - start));
            if (width >= height)
            {
                double column = sum / height, top = y;
                for (int i = start; i < end; i++, top += areas[i - 1] / column) frames[i] = new(x, top, column, areas[i] / column);
                (x, width) = (x + column, width - column);
            }
            else
            {
                double row = sum / width, left = x;
                for (int i = start; i < end; i++, left += areas[i - 1] / row) frames[i] = new(left, y, areas[i] / row, row);
                (y, height) = (y + row, height - row);
            }
            start = end;
        }
        return frames;

        static double Sum(ReadOnlySpan<double> row)
        {
            double sum = 0;
            foreach (double area in row) sum += area;
            return sum;
        }

        static double Worst(ReadOnlySpan<double> row, double side)
        {
            double sum = Sum(row), most = row[0], least = row[0];
            foreach (double area in row) (most, least) = (Math.Max(most, area), Math.Min(least, area));
            return Math.Max(side * side * most / (sum * sum), sum * sum / (side * side * least));
        }
    }

    /// <summary>The share of each course, largest first and equal ones in their order. None is too small to be read.</summary>
    public static (int Index, double Weight)[] MosaicWeights(IReadOnlyList<double> values)
    {
        double sum = values.Sum(), total = sum > 0 ? sum : 1, least = Math.Min(.2, .7 / Math.Max(1, values.Count));
        return [.. values.Select((value, index) => (Index: index, Weight: Math.Max(value / total, least))).OrderByDescending(item => item.Weight)];
    }

    public static HomeTileSize TileSize(double width, double height) =>
        width >= 250 && height >= 200 ? HomeTileSize.ExtraLarge
        : width >= 140 && height >= 130 ? HomeTileSize.Large
        : width >= 100 && height >= 90 ? HomeTileSize.Medium : HomeTileSize.Small;

    /// <summary>At most <see cref="MostBars"/> bars: past that each one stands for its neighbours too.</summary>
    public static IEnumerable<(double Watched, bool IsNew)> Bars(HomeCardsItemHistogramItem[] lessons)
    {
        int count = Math.Min(lessons.Length, MostBars);
        for (int bar = 0; bar < count; bar++)
        {
            var part = lessons[(bar * lessons.Length / count)..((bar + 1) * lessons.Length / count)];
            yield return (part.Average(lesson => lesson.Watched), part.Any(lesson => lesson.IsNew));
        }
    }
}

/// <summary>A course as the layouts read it.</summary>
internal sealed class HomeCourse
{
    public HomeCardsItem Card { get; }
    /// <summary>The day of each lesson of <see cref="HomeCardsItem.Lessons"/>, which are oldest first.</summary>
    public DateOnly[] Days { get; }
    public HashSet<DayOfWeek> Weekdays { get; }
    public HomeLesson? Next { get; }
    public bool NeedsSignIn { get; }

    public HomeCourse(HomeCardsItem card, EngineText text, bool needsSignIn)
    {
        (Card, NeedsSignIn) = (card, needsSignIn);
        Days = Array.ConvertAll(card.Lessons, lesson => DateOnly.FromDateTime(text.Local(lesson.Date).DateTime));
        Weekdays = HomeLayoutMath.LectureWeekdays(Days);
        Next = card.NextLessonId is { } id ? card.Lessons.FirstOrDefault(lesson => lesson.Id == id) : null;
    }

    public long Id => Card.CourseId;
    public bool HasBacklog => Card.HasLessons && Card.ToWatch > 0;
    /// <summary>There is something to watch and the list is here.</summary>
    public bool IsLive => HasBacklog && !Card.IsPending;
    public long Hours => HasBacklog ? Card.HoursLeft : 0;

    /// <summary>How much the course needs it: how far behind it is, then the hours. -1 when nothing is left.</summary>
    public long Rank => !IsLive ? -1 : Hours + 1000 * Card.Status switch
    {
        HomeCardsItemStatus.Behind => 3,
        HomeCardsItemStatus.ABitBehind => 2,
        HomeCardsItemStatus.AlmostCaughtUp => 1,
        _ => 0,
    };

    /// <summary>How long a lesson usually is, in minutes.</summary>
    public long UsualLength
    {
        get
        {
            long[] known = [.. Card.Lessons.Select(lesson => lesson.Minutes).OfType<long>().Order()];
            return known.Length == 0 ? 90 : known[known.Length / 2];
        }
    }
}

internal enum HomeGoKind { Play, Files, Pending, CaughtUp }

/// <summary>«Parti da qui»: the course that needs it most, or why there is nothing to start.</summary>
/// <param name="Button">What a click does, null when it does nothing.</param>
internal sealed record HomeGo(HomeGoKind Kind, string Eyebrow, string? Title = null, string? Why = null, string? Button = null,
    long CourseId = 0, string ShortName = "", long Hue = 0, string? LessonId = null, bool NeedsSignIn = false);

/// <summary>Which courses are taught today and on the next day that has one.</summary>
/// <param name="Next">«Domani · NAML, NMPDE», null when no course has a day.</param>
internal sealed record HomeToday(string Today, string? Next);

internal enum HomeSlotKind { Done, Part, ToDo, Wait, Today, Next, Past }

/// <summary>A course on one of its days.</summary>
/// <param name="Line">«L24 · Fatta», empty for a day that is still to come.</param>
/// <param name="Label">With the day, which the page shows only above the column.</param>
internal sealed record HomeSlot(long CourseId, string ShortName, string CourseName, long Hue, HomeSlotKind Kind, HomeLesson? Lesson, string Line, bool IsNew, string Label);

/// <param name="Name">«LUN».</param>
internal sealed record HomeDay(DateOnly Date, string Name, bool IsToday, Values<HomeSlot> Slots);

/// <param name="Range">«30 nov – 4 dic».</param>
internal sealed record HomeWeek(string Range, Values<HomeDay> Days)
{
    public bool IsDense => Days.Any(day => day.Slots.Count > 2);
}

internal sealed record HomeOlderPart(long CourseId, string CourseName, long Hue, double Hours);

/// <summary>What is left from before the two weeks.</summary>
internal sealed record HomeOlder(string Text, Values<HomeOlderPart> Parts);

internal sealed record HomeWeekPlan(HomeWeek Current, HomeWeek Last, HomeOlder? Older);

/// <param name="Frame">As shares of the mosaic, so that another size of the window changes nothing.</param>
/// <param name="Amount">«17 h», empty when every course is caught up.</param>
internal sealed record HomeTile(long CourseId, HomeFrame Frame, HomeTileSize Size, bool IsHot, string Name, string Amount, string Unit, string Lessons);

/// <param name="CaughtUp">The courses that have no tile because nothing is left.</param>
internal sealed record HomeMosaicPlan(Values<HomeTile> Tiles, bool AllCaughtUp, string Number, string Unit, string Caption, string Detail, Values<long> CaughtUp, string Note, HomeToday Today);

internal enum HomeBoxKind { Done, Part, ToDo, Wait, Future, Plain }

/// <summary>A lesson of the semester, or a day of this week that has none yet.</summary>
/// <param name="Share">Its height, as a share of the chart.</param>
internal sealed record HomeBox(long CourseId, long Hue, HomeBoxKind Kind, double Share, double Watched, string? LessonId, bool IsNew, string Label);

internal sealed record HomeSemesterWeek(Values<HomeBox> Boxes);

/// <param name="Weeks">The last one is this week.</param>
/// <param name="Months">Where each month starts, as an index of <paramref name="Weeks"/>.</param>
internal sealed record HomeSemesterPlan(int MaxHours, Values<HomeSemesterWeek> Weeks, Values<int> Lines, Values<(string Name, int Week)> Months, string Note);

/// <summary>What each layout of Home shows: the Mac's HomeLayouts.swift. The page only draws it.</summary>
/// <param name="hasRecordings">Without them there are no lessons: the layouts speak of files and of days.</param>
internal sealed class HomePlans(EngineText text, IReadOnlyList<HomeCourse> courses, bool hasRecordings)
{
    /// <summary>The treemap is made in this box and then stretched: the size of the window does not move the tiles.</summary>
    private const double MosaicWidth = 428, MosaicHeight = 420;
    private const int MostWeeks = 14;

    private readonly DateOnly _today = DateOnly.FromDateTime(text.Local(text.Now).DateTime);

    public HomeGo Go()
    {
        var today = Today();
        if (!hasRecordings)
        {
            long files = courses.Sum(course => course.Card.NewFiles);
            return files == 0 ? new(HomeGoKind.CaughtUp, text["nothing_new_904484"], Why: today.Today)
                : new(HomeGoKind.Files, files == 1 ? text["1_new_file_to_open_5ce338"] : text.Format("new_files_to_open_8f0b2c", files), Button: text["news_184d3f"]);
        }
        var live = courses.Where(course => course.IsLive).OrderByDescending(course => course.Rank).ToArray();
        var pending = courses.FirstOrDefault(course => course.Card.IsPending);
        if (live.Length == 0 || live[0].Next is not { } lesson)
        {
            return pending is not null ? new(HomeGoKind.Pending, Pending(pending.Card)!)
                : new(HomeGoKind.CaughtUp, text["all_caught_up_9c24b6"], Why: today.Next is null ? text["you_have_watched_every_lesson_10a250"] : text.Format("next_lesson_19c6a3", today.Next));
        }
        var first = live[0];
        string why = text[pending is not null ? "available_lesson_968b1f"
            : live.Length == 1 ? "this_is_all_that_is_left_bdddbc"
            : first.Card.Status == HomeCardsItemStatus.Behind ? "furthest_behind_6d6c8c" : "most_to_catch_up_cacca1"];
        return new(HomeGoKind.Play, text.Format("start_from_219b3c", first.Card.ShortName), Named(lesson), EngineText.Join(why, $"~{first.Card.HoursLeft} h"),
            text[first.NeedsSignIn ? "sign_in_30c4f4" : lesson.Fraction > 0 ? "resume_2f25ef" : "start_3abbe1"],
            first.Id, first.Card.ShortName, first.Card.HueIndex, lesson.Id, first.NeedsSignIn);
    }

    public HomeToday Today()
    {
        string today = On(_today);
        string? next = null;
        for (int days = 1; days < 8 && next is null; days++)
        {
            var day = _today.AddDays(days);
            if (On(day) is { Length: > 0 } names) next = EngineText.Join(days == 1 ? text["tomorrow_fff4b9"] : text.Weekday(day), names);
        }
        return new(today.Length == 0 ? text["no_lectures_today_456b0c"] : text["in_class_today_349de4"] + today, next);

        string On(DateOnly day) => string.Join(", ", courses.Where(course => course.Weekdays.Contains(day.DayOfWeek)).Select(course => course.Card.ShortName));
    }

    /// <param name="featured">Gets the lessons the weeks show, which the list of what is left to watch must not repeat.</param>
    public HomeWeekPlan Week(HashSet<string> featured)
    {
        var monday = HomeLayoutMath.Monday(_today);
        var before = monday.AddDays(-7);
        var older = new List<HomeOlderPart>();
        int lessons = 0;
        foreach (var course in hasRecordings ? courses : [])
        {
            double minutes = 0;
            int left = 0;
            for (int i = 0; i < course.Days.Length && course.Days[i] < before; i++)
            {
                var lesson = course.Card.Lessons[i];
                if (lesson.IsDone) continue;
                left++;
                minutes += (lesson.Minutes ?? 0) * (1 - Math.Clamp(lesson.Fraction, 0, 1));
            }
            if (left > 0) older.Add(new(course.Id, course.Card.Name, course.Card.HueIndex, minutes / 60));
            lessons += left;
        }
        long hours = Rounded(older.Sum(part => part.Hours));
        return new(Of(monday), Of(before), lessons == 0 ? null : new(
            lessons == 1 ? text.Format("1_lesson_further_behind_h_2ef9e1", hours) : text.Format("lessons_further_behind_h_38e991", lessons, hours), new(older)));

        HomeWeek Of(DateOnly start) => new($"{text.ShortDay(start)} – {text.ShortDay(start.AddDays(4))}", new(Enumerable.Range(0, 5).Select(offset =>
        {
            var day = start.AddDays(offset);
            return new HomeDay(day, text.WeekdayName(day), day == _today, new(courses.Where(course => course.Weekdays.Contains(day.DayOfWeek)).Select(course => Slot(course, day))));
        })));

        HomeSlot Slot(HomeCourse course, DateOnly day)
        {
            int index = hasRecordings ? Array.IndexOf(course.Days, day) : -1;
            var lesson = index < 0 ? null : course.Card.Lessons[index];
            if (lesson is not null) featured.Add(lesson.Id);
            var kind = lesson is not null ? lesson.IsDone ? HomeSlotKind.Done : lesson.Fraction > 0 ? HomeSlotKind.Part : HomeSlotKind.ToDo
                : day == _today ? HomeSlotKind.Today
                : day > _today ? HomeSlotKind.Next : hasRecordings ? HomeSlotKind.Wait : HomeSlotKind.Past;
            string line = kind switch
            {
                HomeSlotKind.Done => EngineText.Join(Number(lesson!), text["done_e41fd4"]),
                HomeSlotKind.Part => EngineText.Join(Number(lesson!), $"{Rounded(lesson!.Fraction * 100)}%"),
                HomeSlotKind.ToDo => EngineText.Join(Number(lesson!), lesson!.Minutes is { } minutes ? PanelModelBuilder.Duration(minutes) : null),
                HomeSlotKind.Wait => text["coming_1ee7be"],
                HomeSlotKind.Today => text["in_class_today_947ce0"],
                _ => "",
            };
            return new(course.Id, course.Card.ShortName, course.Card.Name, course.Card.HueIndex, kind, lesson, line, lesson is { IsNew: true, IsDone: false },
                string.Join(", ", new[] { course.Card.Name, lesson?.Title.Trim() ?? "", text.Weekday(day), line }.Where(part => part.Length > 0)));
        }
    }

    public HomeMosaicPlan Mosaic(HomeGo go)
    {
        bool done = courses.Count > 0 && courses.All(course => course.Card is { ToWatch: 0, IsPending: false }), equal = done && hasRecordings;
        var shown = courses.Where(course => hasRecordings ? equal || course.HasBacklog : course.Card.NewFiles > 0).ToArray();
        var order = HomeLayoutMath.MosaicWeights([.. shown.Select(course => !hasRecordings ? course.Card.NewFiles : equal ? 1.0 : Math.Max(course.Hours, 4))]);
        var frames = HomeLayoutMath.Squarify([.. order.Select(item => item.Weight)], MosaicWidth, MosaicHeight);
        var tiles = new HomeTile[frames.Length]; // in the order of the courses, which the keyboard follows
        for (int i = 0; i < frames.Length; i++)
        {
            var (card, frame, size) = (shown[order[i].Index].Card, frames[i], HomeLayoutMath.TileSize(frames[i].Width, frames[i].Height));
            bool large = size == HomeTileSize.ExtraLarge;
            tiles[order[i].Index] = new(card.CourseId,
                new(frame.X / MosaicWidth, frame.Y / MosaicHeight, frame.Width / MosaicWidth, frame.Height / MosaicHeight), size,
                !equal && go is { Kind: HomeGoKind.Play } && go.CourseId == card.CourseId,
                large || frame.Width >= 200 ? PanelModelBuilder.Title(card) : card.ShortName,
                equal ? "" : hasRecordings ? $"{card.HoursLeft} h" : $"{card.NewFiles}",
                hasRecordings ? large && !equal ? text["to_watch_9ecf63"] : "" : size >= HomeTileSize.Large ? NewFiles(card.NewFiles) : "",
                hasRecordings && large && !equal ? card.ToWatch == 1 ? text["1_lesson_da350c"] : text.Format("lessons_52d306", card.ToWatch) : "");
        }

        var today = Today();
        long files = courses.Sum(course => course.Card.NewFiles), hours = courses.Sum(course => course.Hours), lessons = courses.Sum(course => course.HasBacklog ? course.Card.ToWatch : 0);
        string perCourse = text["hours_to_watch_per_course_e76157"];
        var caughtUp = new Values<long>(!hasRecordings || equal ? [] : courses.Where(course => course.Card is { ToWatch: 0, IsPending: false }).Select(course => course.Id));
        if (!hasRecordings)
            return new(new(tiles), false, $"{files}", NewFiles(files), text[files > 0 ? "recordings_are_off_eb773b" : "nothing_new_904484"],
                text[files > 0 ? "materials_only_a96955" : "since_the_last_sync_0edccf"], caughtUp, text["materials_only_a96955"], today);
        if (equal)
            return new(new(tiles), true, text["all_caught_up_b5f251"], "", text["you_have_watched_every_lesson_10a250"],
                today.Next is null ? "" : text.Format("next_lesson_19c6a3", today.Next), caughtUp, text["caught_up_85d1ea"], today);
        if (lessons == 0 && courses.FirstOrDefault(course => course.Card is { IsPending: true, HasLessons: false }) is { } unknown)
            return new(new(tiles), false, "—", "", Pending(unknown.Card)!, "", caughtUp, perCourse, today);

        double weekly = courses.Sum(course => course.Weekdays.Count * course.UsualLength) / 60.0, weeks = weekly > 0 ? hours / weekly : 0;
        return new(new(tiles), false, $"{hours}", "h", lessons == 1 ? text["1_lesson_to_watch_b498f1"] : text.Format("lessons_to_watch_b3e20a", lessons),
            weeks < .75 ? text["less_than_a_week_of_lectures_347229"] : Rounded(weeks) <= 1 ? text["about_a_week_of_lectures_e065df"] : text.Format("HomeWeeksOfLectures", Rounded(weeks)),
            caughtUp, perCourse, today);
    }

    public HomeSemesterPlan Semester()
    {
        var monday = HomeLayoutMath.Monday(_today);
        var first = courses.Where(course => course.Days.Length > 0).Select(course => HomeLayoutMath.Monday(course.Days[0])).Append(monday).Min();
        int count = Math.Min(MostWeeks, (monday.DayNumber - first.DayNumber) / 7 + 1);
        first = monday.AddDays(-7 * (count - 1));

        var weeks = new List<(DateOnly Day, HomeCourse Course, HomeLesson? Lesson, long Minutes)>[count];
        for (int i = 0; i < count; i++) weeks[i] = [];
        foreach (var course in courses)
        {
            long usual = course.UsualLength;
            for (int i = 0; i < course.Days.Length; i++)
                if (course.Days[i] >= first && (course.Days[i].DayNumber - first.DayNumber) / 7 is var week && week < count)
                    weeks[week].Add((course.Days[i], course, course.Card.Lessons[i], course.Card.Lessons[i].Minutes ?? usual));
            for (int i = 0; i < 5; i++)
                if (monday.AddDays(i) is var day && course.Weekdays.Contains(day.DayOfWeek) && !course.Days.Contains(day)) weeks[^1].Add((day, course, null, usual));
        }

        int most = Math.Max(5, (int)Math.Ceiling(weeks.Max(week => week.Sum(item => item.Minutes)) / 60.0 / 5) * 5), step = most <= 10 ? 2 : 5;
        var months = new List<(string, int)>();
        for (int i = 0; i < count; i++)
            if (first.AddDays(7 * i) is var start && (i == 0 || start.Month != start.AddDays(-7).Month)) months.Add((text.Month(start), i));
        long total = courses.Sum(course => course.Card.Total), left = courses.Sum(course => course.Card.ToWatch);
        return new(most, new(weeks.Select(week => new HomeSemesterWeek(new(week.OrderBy(item => item.Day).Select(item => Box(item.Day, item.Course, item.Lesson, item.Minutes)))))),
            new(Enumerable.Range(1, (most - 1) / step).Select(line => line * step)), new(months),
            hasRecordings ? text.Format("of_lessons_watched_1c6ebd", total - left, total) : text["lecture_rhythm_only_f3f21f"]);

        HomeBox Box(DateOnly day, HomeCourse course, HomeLesson? lesson, long minutes)
        {
            var kind = !hasRecordings ? HomeBoxKind.Plain
                : lesson is not null ? lesson.IsDone ? HomeBoxKind.Done : lesson.Fraction > 0 ? HomeBoxKind.Part : HomeBoxKind.ToDo
                : day < _today ? HomeBoxKind.Wait : HomeBoxKind.Future;
            string state = kind switch
            {
                HomeBoxKind.Done => text["watched_22d515"], HomeBoxKind.Part => $"{Rounded(lesson!.Fraction * 100)}%", HomeBoxKind.ToDo => text["to_watch_9ecf63"],
                HomeBoxKind.Plain => "", _ => text["coming_a480bf"],
            };
            return new(course.Id, course.Card.HueIndex, kind, minutes / 60.0 / most, lesson?.Fraction ?? 0, hasRecordings ? lesson?.Id : null, lesson is { IsNew: true, IsDone: false },
                string.Join(", ", new[] { course.Card.Name, lesson is null || !hasRecordings ? "" : Named(lesson), text.Weekday(day), state }.Where(part => part.Length > 0)));
        }
    }

    /// <summary>Why the numbers of a course are the saved ones, null when they are not.</summary>
    private string? Pending(HomeCardsItem card) => HomeBuilder.Pending(text, card);
    private string NewFiles(long count) => text[count == 1 ? "new_file_a4d5ab" : "new_files_d88e1e"];
    private static string? Number(HomeLesson lesson) => lesson.Number is { } number ? $"L{number}" : null;
    private static string Named(HomeLesson lesson) => EngineText.Join(Number(lesson), lesson.Title.Trim());
    private static long Rounded(double value) => (long)Math.Round(value, MidpointRounding.AwayFromZero);
}

/// <summary>How the two lists of Home share their column, so that each ends after a whole row.</summary>
internal static class HomeSplit
{
    /// <summary>The space after each row, as in a list that has no height to fill.</summary>
    public const double Space = 2;

    /// <param name="height">For both lists, without what is around them.</param>
    /// <param name="weight">The part of the first one, when the second has 1.</param>
    /// <returns>The height of the first list and the space after each row. What is left over a whole number of rows goes between them.</returns>
    public static (double First, double Space) Of(double height, double weight, IReadOnlyList<double> first, IReadOnlyList<double> second)
    {
        double share = height * weight / (weight + 1), all = Tall(first, first.Count), others = Tall(second, second.Count);
        if (all + others <= height) return (Math.Clamp(share, all, height - others), Space);
        int one = 0, two = 0;
        double left = height;
        while (true)
        {
            bool fits = one < first.Count && first[one] + Space <= left, other = two < second.Count && second[two] + Space <= left;
            if (!fits && !other) break;
            // The list that is further behind its part has the next row.
            if (fits && (!other || Tall(first, one + 1) / weight <= Tall(second, two + 1))) left -= first[one++] + Space;
            else left -= second[two++] + Space;
        }
        if (one + two == 0) return (share, Space);
        double more = left / (one + two);
        return (Tall(first, one) + more * one, Space + more);
    }

    private static double Tall(IReadOnlyList<double> rows, int count) => rows.Take(count).Sum() + Space * count;
}
