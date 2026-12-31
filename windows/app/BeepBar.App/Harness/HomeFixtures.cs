using System.Globalization;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>
/// The HOME of a board with every lesson of its courses, which Fixtures.json leaves out for all but two: each course has
/// its days of the week, and the lessons go back from 1 December 2026, the day before <see cref="ParityClock"/>.
/// </summary>
internal static class HomeFixtures
{
    private static readonly DateOnly Latest = new(2026, 12, 1);
    private static readonly DayOfWeek[][] Weekdays =
    [
        [DayOfWeek.Tuesday, DayOfWeek.Thursday], [DayOfWeek.Monday, DayOfWeek.Wednesday], [DayOfWeek.Tuesday, DayOfWeek.Friday], [DayOfWeek.Monday, DayOfWeek.Thursday],
        [DayOfWeek.Wednesday, DayOfWeek.Friday], [DayOfWeek.Monday, DayOfWeek.Friday], [DayOfWeek.Tuesday, DayOfWeek.Wednesday],
    ];
    private static readonly (string Short, string Name)[] More = [("QP", "Quantum Physics"), ("SE", "Software Engineering 2"), ("DB", "Data Bases 2")];

    /// <param name="courses">Those of the board, then up to three more.</param>
    /// <param name="perCourse">Null for as many lessons as the board says.</param>
    /// <summary>What the engine publishes when a tick or an «Annulla» ends (#918): TICKS, and a saved one in HOME too.</summary>
    /// <param name="done">What a saved command made of the lesson.</param>
    public static void Ticked(IDictionary<(int Model, long Argument), string> documents, string lesson, bool saved = true, bool canUndo = true, bool done = true)
    {
        var ticks = JsonNode.Parse(documents.TryGetValue((Model.Ticks, 0), out string? known) ? known : FixtureNative.NoTicks)!.AsObject();
        long serial = (long)ticks["last"]! + 1;
        var lessons = ticks["lessons"]!.AsArray();
        if (lessons.FirstOrDefault(item => (string?)item!["lessonId"] == lesson) is { } old) lessons.Remove(old);
        lessons.Add(new JsonObject { ["lessonId"] = lesson, ["serial"] = serial, ["saved"] = saved, ["canUndo"] = canUndo });
        ticks["last"] = serial;
        documents[(Model.Ticks, 0)] = ticks.ToJsonString();
        if (!saved || !documents.TryGetValue((Model.Home, 0), out string? document)) return;
        var home = JsonNode.Parse(document)!;
        foreach (var item in home["cards"]!.AsArray().SelectMany(card => card!["lessons"]!.AsArray()).Where(item => (string?)item!["id"] == lesson)) item!["isDone"] = done;
        documents[(Model.Home, 0)] = home.ToJsonString();
    }

    public static void Fill(Dictionary<(int Model, long Argument), string> documents, int courses = 4, int? perCourse = null, bool caughtUp = false, bool recordings = true)
    {
        var home = JsonNode.Parse(documents[(Model.Home, 0)])!.AsObject();
        var cards = home["cards"]!.AsArray();
        for (int i = cards.Count; i < courses; i++)
        {
            var card = cards[i % 4]!.DeepClone().AsObject();
            (card["courseId"], card["shortName"], card["name"], card["hueIndex"], card["newLessons"], card["newFiles"]) = (101L + i, More[i - 4].Short, More[i - 4].Name, i, 0, 0);
            card["lessons"] = new JsonArray();
            cards.Add(card);
        }
        while (cards.Count > courses) cards.RemoveAt(cards.Count - 1);
        var known = home["lessonRows"]!.AsArray().Concat(cards.SelectMany(card => card!["lessons"]!.AsArray()))
            .GroupBy(lesson => (string)lesson!["id"]!).ToDictionary(group => group.Key, group => group.First()!.DeepClone().AsObject());
        for (int i = 0; i < cards.Count; i++) Fill(cards[i]!.AsObject(), Weekdays[i], known, perCourse, caughtUp);

        var left = cards.SelectMany(card => card!["lessons"]!.AsArray()).Where(lesson => !(bool)lesson!["isDone"]!)
            .OrderByDescending(lesson => (string)lesson!["date"]!, StringComparer.Ordinal).ToArray();
        (home["lessonRows"], home["moreLessons"]) = (new JsonArray([.. left.Take(8).Select(lesson => lesson!.DeepClone())]), Math.Max(0L, left.Length - 8));
        (home["toWatchTotal"], home["hoursTotal"]) = (cards.Sum(card => (long)card!["toWatch"]!), cards.Sum(card => (long)card!["hoursLeft"]!));
        documents[(Model.Home, 0)] = home.ToJsonString();
        if (recordings) return;
        var tray = JsonNode.Parse(documents[(Model.Tray, 0)])!;
        tray["shellState"] = "norec";
        documents[(Model.Tray, 0)] = tray.ToJsonString();
    }

    public static void LongNames(Dictionary<(int Model, long Argument), string> documents)
    {
        foreach (var key in documents.Keys.ToArray())
            documents[key] = documents[key].Replace("Numerical Analysis for Machine Learning", "055697 - NUMERICAL ANALYSIS FOR MACHINE LEARNING (EDIE MIGLIO, FRANCESCO REGAZZONI) [2025-26]", StringComparison.Ordinal)
                .Replace("\"AMSC\"", "\"Advanced Methods for Scientific Computing\"", StringComparison.Ordinal);
    }

    /// <summary>The engine has read the folder of the first course: Home can change its files.</summary>
    public static void Files(Dictionary<(int Model, long Argument), string> documents)
    {
        var rows = JsonNode.Parse(documents[(Model.Home, 0)])!["fileRows"]!.AsArray();
        var course = JsonNode.Parse(documents[(Model.Course, 101)])!;
        course["files"] = new JsonArray([.. rows.Where(row => (long)row!["courseId"]! == 101).Select(row => row!["file"]!.DeepClone())]);
        course["materials"]!["isLoaded"] = true;
        documents[(Model.Course, 101)] = course.ToJsonString();
    }

    public static void ExcludedUpdates(Dictionary<(int Model, long Argument), string> documents)
    {
        var course = JsonNode.Parse(documents[(Model.Course, 101)])!.AsObject();
        course["materials"]!["excludedUpdates"] = new JsonArray([.. Enumerable.Range(1, 5).Select(i => new JsonObject
        {
            ["id"] = $"excluded{i}", ["name"] = i == 1 ? "Dispense complete del corso con esercizi svolti e soluzioni, versione aggiornata.pdf" : $"Lezione {i}.pdf",
            ["revision"] = "v2", ["isPending"] = true,
        })]);
        documents[(Model.Course, 101)] = course.ToJsonString();
    }

    public static void Empty(Dictionary<(int Model, long Argument), string> documents)
    {
        var home = JsonNode.Parse(documents[(Model.Home, 0)])!.AsObject();
        foreach (string list in new[] { "cards", "lessonRows", "fileRows", "otherFileRows" }) home[list] = new JsonArray();
        (home["toResolve"], home["moreLessons"], home["toWatchTotal"], home["hoursTotal"], home["newFilesTotal"]) = (0, 0, 0, 0, 0);
        documents[(Model.Home, 0)] = home.ToJsonString();
    }

    private static void Fill(JsonObject card, DayOfWeek[] weekdays, Dictionary<string, JsonObject> known, int? count, bool caughtUp)
    {
        long id = (long)card["courseId"]!;
        var bars = card["histogram"]!.AsArray();
        int total = count ?? bars.Count;
        var lessons = new JsonObject[total];
        var day = Latest;
        for (int i = total - 1; i >= 0; i--, day = day.AddDays(-1))
        {
            while (!weekdays.Contains(day.DayOfWeek)) day = day.AddDays(-1);
            double watched = caughtUp ? 1 : (double)bars[i * bars.Count / total]!["watched"]!;
            string name = $"l{id}-{i + 1}";
            var lesson = known.GetValueOrDefault(name) ?? new JsonObject
            {
                ["id"] = name, ["courseId"] = id, ["number"] = i + 1, ["title"] = $"Topic {i + 1}", ["kind"] = "Lezione", ["minutes"] = 90L + i * 7 % 20,
                ["checkboxVisible"] = true, ["checkboxEnabled"] = true, ["inWatchlist"] = false, ["isAdded"] = false,
            };
            lesson["date"] = day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + "T08:15:00Z";
            (lesson["fraction"], lesson["progress"], lesson["isDone"]) = (watched, watched is > 0 and < 1 ? watched : null, watched >= 1);
            lesson["isNew"] = !caughtUp && (bool)bars[i * bars.Count / total]!["isNew"]! && i == total - 1;
            lessons[i] = lesson;
        }
        var left = lessons.Where(lesson => !(bool)lesson["isDone"]!).ToArray();
        var next = left.FirstOrDefault(lesson => (double)lesson["fraction"]! > 0) ?? left.FirstOrDefault();
        double minutes = left.Sum(lesson => (long)lesson["minutes"]! * (1 - (double)lesson["fraction"]!));
        (card["total"], card["toWatch"], card["hoursLeft"]) = ((long)total, (long)left.Length, (long)Math.Round(minutes / 60));
        (card["nextLessonId"], card["markTargetLessonId"]) = ((string?)next?["id"], (string?)left.LastOrDefault()?["id"]);
        if (caughtUp) (card["status"], card["newLessons"]) = ("caughtUp", 0);
        card["histogram"] = new JsonArray([.. lessons.Select(lesson => new JsonObject { ["watched"] = (double)lesson["fraction"]!, ["isNew"] = (bool)lesson["isNew"]! })]);
        card["lessons"] = new JsonArray([.. lessons]);
    }
}
