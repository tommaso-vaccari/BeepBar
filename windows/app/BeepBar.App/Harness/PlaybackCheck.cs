using System.Diagnostics;
using System.Globalization;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>Plays a real stream on the real page and says how long each step took: scripts/windows/measure-playback.py runs it.</summary>
internal sealed class PlaybackCheck(ShellView view, LectureSession session, LecturePlayer player, ParityContext context)
{
    internal const string Stream = "BEEPBAR_TEST_STREAM";
    private const int StartAt = 60;

    /// <summary>The page opens while the engine still looks for the stream.</summary>
    public static void Prepare(ParityContext context) => Publish(context, "opening", null);

    private static void Publish(ParityContext context, string phase, string? stream, int number = 1, double startAt = StartAt)
    {
        var model = JsonNode.Parse(context.Documents[(Model.Playback, 0)])!;
        var playback = model["playback"]!;
        (playback["phase"], playback["streamId"], playback["streamUrl"], playback["startAt"], playback["duration"]) = (phase, number, stream, startAt, null);
        context.Documents[(Model.Playback, 0)] = model.ToJsonString();
    }

    public async Task RunAsync()
    {
        var asked = new List<string>();
        context.Folders = (name, arguments) => { asked.Add(string.Create(CultureInfo.InvariantCulture, $"{name} {string.Join(' ', arguments.Select(each => Convert.ToString(each, CultureInfo.InvariantCulture)))}")); return Status.Ok; };
        var step = Stopwatch.StartNew();
        Publish(context, "ready", Environment.GetEnvironmentVariable(Stream));
        session.Published(EngineEventKind.Recordings);
        await Until(() => session.Clock.IsPlaying && player.Position > StartAt, "it plays from where it was left");
        Say("first-frame", step.ElapsedMilliseconds);
        Expect(player.Duration > 100 && session.Clock.CanSeek, $"it knows how long it is: {player.Duration}");
        Expect(asked.Any(each => each.StartsWith("PlaybackReport 1 0 6", StringComparison.Ordinal)), $"the engine hears of it: {string.Join(", ", asked)}");

        step.Restart();
        session.Seek(90);
        await Until(() => session.Clock.IsPlaying && player.Position > 90.2, "a seek plays on");
        Say("seek", step.ElapsedMilliseconds);
        session.SetSpeed(2);
        step.Restart();
        double from = player.Position;
        await Until(() => player.Position > from + 4, "twice as fast");
        Expect(step.ElapsedMilliseconds < 3500, $"four seconds at 2×: {step.ElapsedMilliseconds} ms");
        Say("fastest", (long)(100 * session.Speeds.Last()));

        session.SetSpeed(1);
        using var own = Process.GetCurrentProcess();
        var used = own.TotalProcessorTime;
        step.Restart();
        from = player.Position;
        await Until(() => player.Position > from + 8, "and at its own speed", every: 500); // looking more often would be most of the work
        own.Refresh();
        Say("cpu-percent", (long)Math.Round(100 * (own.TotalProcessorTime - used) / step.Elapsed));

        view.ResizeLecture(LectureSize.Full);
        from = player.Position;
        await Until(() => player.Position > from + 1, "it plays on over the whole screen");
        view.ResizeLecture(LectureSize.Mini);
        from = player.Position;
        await Until(() => player.Position > from + 1, "and in the small window");
        view.ResizeLecture(LectureSize.Page);
        from = player.Position;
        await Until(() => player.Position > from + 1, "and back in the page");
        session.PlayOrPause();
        await Until(() => !session.Clock.IsPlaying, "it pauses");

        // Its address is over while it plays, and then the next one from the start.
        string good = Environment.GetEnvironmentVariable(Stream)!;
        // Windows reads far ahead, and gives up at the first segment that is refused.
        Next(2, good.Replace("/lecture", "/soon/lecture"), StartAt);
        session.PlayOrPause();
        await Until(() => asked.Any(each => each.StartsWith("PlaybackFailed 2 1 60", StringComparison.Ordinal)), "the engine hears that the address is over, and where");
        Next(3, good.Replace("/lecture", "/over/lecture"), 150);
        await Until(() => asked.Any(each => each.StartsWith("PlaybackFailed 3 1 150", StringComparison.Ordinal)), "also when it never played");
        Next(4, good, 150);
        await Until(() => session.Clock.IsPlaying && player.Position > 150, "and goes on where it was, by itself");
        Expect(asked.Count(each => each.StartsWith("PlaybackFailed", StringComparison.Ordinal)) == 2, $"it hears it once for each stream: {string.Join(", ", asked)}");

        // Paused before it is open, it stays so.
        Next(5, good, 30);
        session.PlayOrPause();
        await Until(() => session.Clock.CanSeek && player.Position >= 30, "it opens");
        await Until(() => !session.Clock.IsLoading, "and waits");
        Expect(!session.Clock.IsPlaying, "without playing");
        session.PlayOrPause();
        await Until(() => session.Clock.IsPlaying && player.Position > 30.2, "until it is asked to");
        session.PlayOrPause();
        for (int i = 0; i < 3; i++)
        {
            step.Restart();
            player.Load(new Uri(Environment.GetEnvironmentVariable(Stream)!), StartAt, 1, true, true, "", "");
            await Until(() => player.Position > StartAt && player.Position < 70, "again");
            Say("warm", step.ElapsedMilliseconds);
        }
        Console.WriteLine("playback-check passed");

        void Next(int number, string stream, double startAt)
        {
            Publish(context, "ready", stream, number, startAt);
            session.Published(EngineEventKind.Recordings);
        }
        static void Say(string what, long value) => Console.WriteLine($"{what} {value}");
        static void Expect(bool condition, string what)
        {
            if (!condition) throw new InvalidOperationException($"FAILED: {what}");
        }
        async Task Until(Func<bool> done, string what, int every = 5)
        {
            long limit = Environment.TickCount64 + 20_000;
            while (!done())
            {
                if (Environment.TickCount64 > limit) throw new InvalidOperationException($"FAILED: {what}. {session.Clock} {string.Join(", ", asked)}");
                await Task.Delay(every); // a real player has a real clock
            }
        }
    }
}
