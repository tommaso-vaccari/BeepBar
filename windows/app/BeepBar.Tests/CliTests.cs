using System.Buffers.Binary;
using System.Globalization;
using System.IO.Pipes;
using System.Runtime.Versioning;
using System.Text;
using System.Text.Json;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>Both ends of <c>beepbar-cli.exe</c>, without the engine and, but for the last tests, without a pipe.</summary>
public sealed class CliTests
{
    private const string Courses = """{"courses":["Analisi \"1\""],"schemaVersion":1}""";

    private sealed class FakeEngine : ICliEngine
    {
        public List<string> Requests { get; } = [];
        public bool Closed;
        /// <summary>Null keeps the command running.</summary>
        public CliAnswer? Answer = new(0, Courses);

        public bool Execute(string argumentsJson, Action<int, string> completion)
        {
            if (Closed) return false;
            Requests.Add(argumentsJson);
            if (Answer is { } answer) completion(answer.ExitCode, answer.Json);
            return true;
        }
    }

    /// <summary>What the client writes is kept; what it reads was set before.</summary>
    private sealed class Duplex(byte[] incoming) : Stream
    {
        private readonly MemoryStream _in = new(incoming);
        public MemoryStream Out { get; } = new();
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancel = default) => _in.ReadAsync(buffer, cancel);
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancel = default) => Out.WriteAsync(buffer, cancel);
        public override Task FlushAsync(CancellationToken cancel) => Task.CompletedTask;
        public override int Read(byte[] buffer, int offset, int count) => _in.Read(buffer, offset, count);
        public override void Write(byte[] buffer, int offset, int count) => Out.Write(buffer, offset, count);
        public override void Flush() { }
        public override bool CanRead => true;
        public override bool CanWrite => true;
        public override bool CanSeek => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }

    private sealed class Platform : ICliPlatform
    {
        public bool Running = true, Allowed = true, Starts = true, Trusted = true;
        public Duplex? Connection = new(Frame(CliWire.Response(0, Courses)));
        public int Started;
        public bool IsAppRunning() => Running;
        public bool IsAgentAccessSaved() => Allowed;
        public bool StartApp() { Started++; return Starts; }
        public Task<Stream?> ConnectAsync(TimeSpan wait, CancellationToken cancel) => Task.FromResult<Stream?>(Connection);
        public bool IsServerTrusted(Stream connection) => Trusted;
    }

    private static byte[] Frame(byte[] payload)
    {
        var frame = new byte[4 + payload.Length];
        BinaryPrimitives.WriteInt32LittleEndian(frame, payload.Length);
        payload.CopyTo(frame, 4);
        return frame;
    }

    private static string Code(CliAnswer answer)
    {
        using var json = JsonDocument.Parse(answer.Json);
        return json.RootElement.GetProperty("error").GetProperty("code").GetString()!;
    }

    private static Task<CliAnswer> Run(Platform platform, params string[] arguments) => CliClient.RunAsync(platform, arguments);

    [Fact]
    public async Task TheArgumentsGoAsAnArrayAndTheDocumentComesBackUnchanged()
    {
        var platform = new Platform();
        var answer = await Run(platform, "courses", "search", "a \"b\"");
        Assert.Equal(new CliAnswer(0, Courses), answer);
        var sent = platform.Connection!.Out.ToArray();
        Assert.Equal(sent.Length - 4, BinaryPrimitives.ReadInt32LittleEndian(sent));
        Assert.Equal(["courses", "search", "a \"b\""], JsonSerializer.Deserialize<string[]>(sent.AsSpan(4))!);
        Assert.Equal(0, platform.Started);
    }

    [Fact]
    public async Task AClosedAppWithAgentsOffIsNotStarted()
    {
        var platform = new Platform { Running = false, Allowed = false };
        Assert.Equal("agent_access_disabled", Code(await Run(platform, "courses")));
        Assert.Equal(0, platform.Started);
        Assert.Empty(platform.Connection!.Out.ToArray());
    }

    [Fact]
    public async Task AClosedAppIsStartedOnce()
    {
        var platform = new Platform { Running = false };
        Assert.Equal(0, (await Run(platform, "courses")).ExitCode);
        Assert.Equal(1, platform.Started);
    }

    [Fact]
    public async Task AnAppThatDoesNotStartOrAnswerIsNotRunning()
    {
        Assert.Equal("app_not_running", Code(await Run(new Platform { Running = false, Starts = false }, "courses")));
        Assert.Equal("app_not_running", Code(await Run(new Platform { Connection = null }, "courses")));
    }

    [Fact]
    public async Task AnotherUsersServerReceivesNothing()
    {
        var platform = new Platform { Trusted = false };
        Assert.Equal("server_untrusted", Code(await Run(platform, "courses")));
        Assert.Empty(platform.Connection!.Out.ToArray());
    }

    [Fact]
    public async Task ALinkLostAfterSendingIsAnUnknownOutcome()
    {
        foreach (var incoming in new[] { Array.Empty<byte>(), Frame(CliWire.Response(0, Courses))[..9], Frame("not json"u8.ToArray()) })
        {
            var platform = new Platform { Connection = new(incoming) };
            var answer = await Run(platform, "download", "x");
            Assert.Equal((1, "outcome_unknown"), (answer.ExitCode, Code(answer)));
            // Sent once: never again.
            Assert.Equal(4 + CliWire.Request(["download", "x"]).Length, platform.Connection.Out.Length);
        }
    }

    [Fact]
    public async Task TooManyArgumentsAreRefusedBeforeAnything()
    {
        var platform = new Platform { Running = false };
        var answer = await Run(platform, new string('x', CliWire.MaxRequest));
        Assert.Equal((2, "limit_exceeded"), (answer.ExitCode, Code(answer)));
        Assert.Equal(0, platform.Started);
    }

    [Fact]
    public async Task HalfASurrogatePairIsAnArgumentError()
    {
        var platform = new Platform();
        var answer = await Run(platform, "courses", "a\ud800");
        Assert.Equal((2, "invalid_arguments"), (answer.ExitCode, Code(answer)));
        Assert.Empty(platform.Connection!.Out.ToArray());
        Assert.Equal(0, (await Run(platform, "\U0001F600 \uFFFD")).ExitCode);
    }

    [Fact]
    public void TheAdapterCallsTheCoreOnTheUiThreadAndAnswersOnce()
    {
        var native = new FakeBeepbarNative();
        var ui = new FakeDispatcher();
        using var engine = Engine.Create(native, ui, TimeProvider.System, "{}", out _)!;
        var answers = new List<CliAnswer>();
        var adapter = new CliEngine(engine, ui);
        void Take(int exitCode, string json) => answers.Add(new(exitCode, json));

        Assert.True(adapter.Execute("""["courses"]""", Take));
        Assert.Empty(native.CliRequests); // not from the pipe's thread
        ui.Pump();
        Assert.Equal(["""["courses"]"""], native.CliRequests);
        native.AnswerCli(0, Courses);
        Assert.Equal([new CliAnswer(0, Courses)], answers);

        native.CliStatus = Status.State; // shut down: the Core calls nothing
        Assert.True(adapter.Execute("[]", Take));
        ui.Pump();
        Assert.Equal((4, "cancelled"), (answers[1].ExitCode, Code(answers[1])));
    }

    /// <summary>An update must not install itself under an agent's download (#865).</summary>
    [Fact]
    public void BeepBarIsInUseUntilEveryCommandIsAnswered()
    {
        var native = new FakeBeepbarNative();
        var ui = new FakeDispatcher();
        using var engine = Engine.Create(native, ui, TimeProvider.System, "{}", out _)!;
        var adapter = new CliEngine(engine, ui);
        void Take(int exitCode, string json) { }

        Assert.False(adapter.IsBusy);
        adapter.Execute("[]", Take);
        adapter.Execute("[]", Take);
        ui.Pump();
        native.AnswerCli(0, Courses);
        Assert.True(adapter.IsBusy);
        native.AnswerCli(0, Courses);
        Assert.False(adapter.IsBusy);

        native.CliStatus = Status.State; // the Core took nothing
        adapter.Execute("[]", Take);
        ui.Pump();
        Assert.False(adapter.IsBusy);

        adapter.Execute("[]", Take);
        adapter.Close();
        Assert.False(adapter.IsBusy);
        adapter.Execute("[]", Take);
        Assert.False(adapter.IsBusy);
    }

    /// <summary>The end of the Windows session holds the UI thread, so a command that waits for it would never be answered.</summary>
    [Fact]
    public void ACommandThatWaitsIsAnsweredWhenTheSessionEnds()
    {
        var native = new FakeBeepbarNative();
        var ui = new FakeDispatcher();
        using var engine = Engine.Create(native, ui, TimeProvider.System, "{}", out _)!;
        var answers = new List<CliAnswer>();
        var adapter = new CliEngine(engine, ui);
        void Take(int exitCode, string json) => answers.Add(new(exitCode, json));

        Assert.True(adapter.Execute("[]", Take));
        Assert.True(adapter.Execute("[]", Take));
        adapter.Close();
        Assert.Equal(["cancelled", "cancelled"], answers.Select(Code));
        Assert.False(adapter.Execute("[]", Take));
        ui.Pump();
        Assert.Equal((2, 0), (answers.Count, native.CliRequests.Count));
    }

    [Fact]
    public void TheSavedChoiceIsReadWithoutTheEngine()
    {
        string folder = Directory.CreateTempSubdirectory().FullName;
        try
        {
            Assert.False(CliClient.ReadsAgentAccess(folder));
            string file = Path.Combine(folder, "settings.json");
            foreach (var (text, allowed) in new[]
            {
                ("""{"io.github.tvaccari.beepbar.agent-access.v1":true}""", true),
                ("""{"io.github.tvaccari.beepbar.agent-access.v1":false}""", false),
                ("""{"io.github.tvaccari.beepbar.agent-access.v1":"true"}""", false),
                ("[]", false),
                ("{", false),
            })
            {
                File.WriteAllText(file, text);
                Assert.Equal(allowed, CliClient.ReadsAgentAccess(folder));
            }
        }
        finally { Directory.Delete(folder, recursive: true); }
    }

    private static CliAnswer? Local(string[] arguments, bool allowed = false, string language = "en") =>
        CliHelp.Answer(arguments, "4.1.2", () => allowed, CultureInfo.GetCultureInfo(language));

    private static JsonElement Resource(string name)
    {
        using var stream = typeof(CliTests).Assembly.GetManifestResourceStream(name)!;
        using var json = JsonDocument.Parse(stream);
        return json.RootElement.Clone();
    }

    /// <summary>The Swift grammar tests read the same requests (#985).</summary>
    [Fact]
    public void HelpIsAnsweredForTheRequestsTheMacAnswers()
    {
        var topics = Resource("BeepBar.Cli.Help.json").GetProperty("en").GetProperty("topics");
        foreach (var request in Resource("BeepBar.Cli.HelpRequests.json").EnumerateArray())
        {
            var arguments = request.GetProperty("arguments").Deserialize<string[]>()!;
            string shown = string.Join(' ', arguments);
            if (arguments is ["capabilities"]) continue; // answered here too, below
            var answer = Local(arguments);
            if (request.GetProperty("topic").GetString() is not { } topic)
            {
                Assert.True(answer is null, shown);
                continue;
            }
            Assert.True(answer is not null, shown);
            var given = answer!.Value;
            if (!topics.TryGetProperty(topic, out var expected))
            {
                Assert.Equal((2, "invalid_arguments"), (given.ExitCode, Code(given)));
                continue;
            }
            Assert.Equal(0, given.ExitCode);
            using var json = JsonDocument.Parse(given.Json);
            Assert.True(JsonElement.DeepEquals(expected, json.RootElement), shown);
        }
    }

    [Fact]
    public void HelpFollowsTheLanguageAndIsOneLineOfPlainText()
    {
        string italian = Local(["help"], language: "it")!.Value.Json, english = Local(["help"], language: "fr")!.Value.Json;
        Assert.Contains("Impostazioni › Agenti AI", italian);
        Assert.Contains("Settings › AI agents", english);
        Assert.DoesNotContain('\n', italian);
        Assert.Null(Local(["a\ud800", "--help"])); // half a character: CliClient refuses it
    }

    [Fact]
    public void CapabilitiesNeedNoEngine()
    {
        foreach (bool allowed in new[] { false, true })
        {
            var answer = Local(["capabilities", "--json"], allowed)!.Value;
            Assert.Equal(0, answer.ExitCode);
            using var json = JsonDocument.Parse(answer.Json);
            var root = json.RootElement;
            Assert.Equal(allowed, root.GetProperty("agentAccess").GetBoolean());
            Assert.Equal("4.1.2", root.GetProperty("version").GetString());
            Assert.Equal(1, root.GetProperty("schemaVersion").GetInt32());
            Assert.Equal((50, 200), (root.GetProperty("defaultLimit").GetInt32(), root.GetProperty("maximumLimit").GetInt32()));
            Assert.Contains("courses info COURSE_ID", root.GetProperty("agentCommands").EnumerateArray().Select(command => command.GetString()));
        }
        var refused = Local(["capabilities", "extra"])!.Value;
        Assert.Equal((2, "invalid_arguments"), (refused.ExitCode, Code(refused)));
    }

    private static async Task<(CliAnswer? Answer, Duplex Stream)> Serve(FakeEngine engine, byte[] incoming)
    {
        var stream = new Duplex(incoming);
        await CliExchange.ServeAsync(stream, engine, new FakeTimeProvider(), TimeSpan.FromSeconds(1), CancellationToken.None, CancellationToken.None);
        var sent = stream.Out.ToArray();
        return (sent.Length == 0 ? null : CliWire.ParseResponse(sent[4..]), stream);
    }

    [Fact]
    public async Task TheServerRelaysOneCommand()
    {
        var engine = new FakeEngine();
        var (answer, _) = await Serve(engine, Frame(CliWire.Request(["courses"])));
        Assert.Equal(new CliAnswer(0, Courses), answer);
        Assert.Equal(["""["courses"]"""], engine.Requests);
    }

    [Fact]
    public async Task AnOversizedOrCutRequestReachesNoEngine()
    {
        var engine = new FakeEngine();
        var tooLong = new byte[4];
        BinaryPrimitives.WriteInt32LittleEndian(tooLong, CliWire.MaxRequest + 1);
        foreach (var incoming in new[] { tooLong, [1, 0], Frame("[]"u8.ToArray())[..5] })
            Assert.Null((await Serve(engine, incoming)).Answer);
        Assert.Empty(engine.Requests);
    }

    [Fact]
    public async Task AClosingEngineAndAnOversizedAnswerStayInTheEnvelope()
    {
        var request = Frame(CliWire.Request(["courses"]));
        Assert.Equal("cancelled", Code((await Serve(new FakeEngine { Closed = true }, request)).Answer!.Value));
        var large = new FakeEngine { Answer = new(0, $"\"{new string('x', CliWire.MaxResponse)}\"") };
        Assert.Equal("limit_exceeded", Code((await Serve(large, request)).Answer!.Value));
    }

    /// <summary>The real pipe: its name can be held by one server, and a command crosses it.</summary>
    [Fact]
    [SupportedOSPlatform("windows")]
    public async Task APipeCarriesACommandAndItsNameIsTakenOnce()
    {
        if (!OperatingSystem.IsWindows()) return;
        string name = "BeepBar.Cli.test." + Guid.NewGuid().ToString("N");
        var engine = new FakeEngine();
        await using var server = CliServer.Start(name, engine, TimeProvider.System);
        Assert.NotNull(server);
        Assert.Null(CliServer.Start(name, engine, TimeProvider.System));
        for (int i = 0; i < 2; i++) // the next instance is listening once a client has been taken
        {
            await using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
            await client.ConnectAsync();
            await CliWire.WriteAsync(client, CliWire.Request(["courses"]), default);
            var answer = CliWire.ParseResponse((await CliWire.ReadAsync(client, CliWire.MaxResponse, default))!);
            Assert.Equal(new CliAnswer(0, Courses), answer);
        }
    }

    [Fact]
    [SupportedOSPlatform("windows")]
    public async Task AClientThatOpensAndLeavesDoesNotStopTheServer()
    {
        if (!OperatingSystem.IsWindows()) return;
        string name = "BeepBar.Cli.test." + Guid.NewGuid().ToString("N");
        await using var server = CliServer.Start(name, new FakeEngine(), TimeProvider.System)!;
        for (int i = 0; i < CliWire.MaxClients + 2; i++)
        {
            await using var gone = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
            await gone.ConnectAsync();
        }
        await using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        await client.ConnectAsync();
        await CliWire.WriteAsync(client, CliWire.Request(["courses"]), default);
        Assert.Equal(new CliAnswer(0, Courses), CliWire.ParseResponse((await CliWire.ReadAsync(client, CliWire.MaxResponse, default))!));
    }

    /// <summary>What the engine answers while BeepBar quits still reaches the client.</summary>
    [Fact]
    [SupportedOSPlatform("windows")]
    public async Task AnAnswerGivenWhileStoppingIsWritten()
    {
        if (!OperatingSystem.IsWindows()) return;
        string name = "BeepBar.Cli.test." + Guid.NewGuid().ToString("N");
        var engine = new Held();
        var server = CliServer.Start(name, engine, TimeProvider.System)!;
        await using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        await client.ConnectAsync();
        await CliWire.WriteAsync(client, CliWire.Request(["operations", "--wait"]), default);
        var completion = await engine.Started.Task;
        var stopped = server.DisposeAsync();
        var again = server.DisposeAsync(); // the session ends while BeepBar quits
        completion(4, Courses);
        var answer = await CliWire.ReadAsync(client, CliWire.MaxResponse, default);
        await stopped;
        await again;
        await server.DisposeAsync();
        Assert.Equal(new CliAnswer(4, Courses), CliWire.ParseResponse(answer!));
    }

    private sealed class Held : ICliEngine
    {
        public TaskCompletionSource<Action<int, string>> Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public bool Execute(string argumentsJson, Action<int, string> completion)
        {
            Started.SetResult(completion);
            return true;
        }
    }

    [Fact]
    [SupportedOSPlatform("windows")]
    public async Task StoppingLetsGoOfAClientWhoseCommandStillRuns()
    {
        if (!OperatingSystem.IsWindows()) return;
        string name = "BeepBar.Cli.test." + Guid.NewGuid().ToString("N");
        var started = new TaskCompletionSource();
        var time = new FakeTimeProvider();
        var server = CliServer.Start(name, new Running(started), time)!;
        await using var client = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        await client.ConnectAsync();
        await CliWire.WriteAsync(client, CliWire.Request(["operations", "--wait"]), default);
        await started.Task;
        var stopped = server.DisposeAsync();
        time.Advance(CliServer.DrainLimit);
        await stopped;
        Assert.Null(await CliWire.ReadAsync(client, CliWire.MaxResponse, default));
    }

    private sealed class Running(TaskCompletionSource started) : ICliEngine
    {
        public bool Execute(string argumentsJson, Action<int, string> completion)
        {
            started.TrySetResult();
            return true;
        }
    }
}
