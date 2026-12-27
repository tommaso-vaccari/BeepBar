using System.Diagnostics;
using System.Globalization;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop.Contract;
using Xunit.Abstractions;

namespace BeepBar.Tests;

/// <summary>Skipped unless BEEPBAR_READMODEL_BENCHMARK is set, as in the Core: the suite has no timing check.</summary>
public sealed class FactBenchmarkAttribute : FactAttribute
{
    public FactBenchmarkAttribute()
    {
        if (Environment.GetEnvironmentVariable("BEEPBAR_READMODEL_BENCHMARK") != "1") Skip = "BEEPBAR_READMODEL_BENCHMARK=1 runs it (docs/benchmarks.md)";
    }
}

public class ReadModelBenchmarkTests(ITestOutputHelper output)
{
    /// <summary>HOME carries every lesson of every card (#810). The sizes are those of homeModelEncodeBenchmark in the Core.</summary>
    [FactBenchmark]
    public void Parsing_home_with_every_lesson()
    {
        foreach (var (courses, lessons) in new[] { (6, 60), (20, 150) })
        {
            string json = Home(courses, lessons);
            var first = Time(json); // of the process, in the first round: the converters and the constructors are made then
            for (int i = 0; i < 100; i++) Time(json); // until the runtime has optimized the code
            var times = Enumerable.Range(0, 101).Select(_ => Time(json)).Order().ToArray();
            output.WriteLine(string.Create(CultureInfo.InvariantCulture,
                $"READMODEL-PARSE home({courses} courses x {lessons} lessons): {json.Length} characters, parse median {times[50]:F2} ms, p95 {times[95]:F2} ms, first {first:F2} ms"));
        }
    }

    private static double Time(string json)
    {
        long started = Stopwatch.GetTimestamp();
        var model = ContractJson.ParseReadModel<HomeModel>(json);
        double time = Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        Assert.NotEmpty(model.Cards);
        return time;
    }

    private static string Home(int courses, int lessons)
    {
        var home = JsonNode.Parse(ContractTests.Fixture("home", "Home"))!;
        var card = home["cards"]![0]!;
        var (lesson, bar) = (card["lessons"]![0]!, card["histogram"]![0]!);
        card["lessons"] = new JsonArray([.. Enumerable.Range(1, lessons).Select(number =>
        {
            var copy = lesson.DeepClone();
            (copy["id"], copy["number"]) = ($"lesson-{number}", number);
            return copy;
        })]);
        card["histogram"] = new JsonArray([.. Enumerable.Range(0, lessons).Select(_ => bar.DeepClone())]);
        home["cards"] = new JsonArray([.. Enumerable.Range(0, courses).Select(_ => card.DeepClone())]);
        return home.ToJsonString();
    }
}
