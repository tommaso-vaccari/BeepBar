using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;

namespace BeepBar.App;

/// <summary>
/// The engine's <c>beepbar_cli_execute</c> as the pipe sees it. It can only run a command: confirming or denying an
/// operation is a call of the shell's own screens and has no way through here.
/// </summary>
internal interface ICliEngine
{
    /// <summary>False when the engine takes no more commands, and then <paramref name="completion"/> is never called.</summary>
    bool Execute(string argumentsJson, Action<int, string> completion);
}

/// <summary>
/// Relays commands from <c>beepbar-cli.exe</c> to the engine (#595). Waits on the pipe only: nothing runs while no
/// client is connected.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class CliServer : IAsyncDisposable
{
    /// <summary>A client that connects and does not send its request gives its place back after this.</summary>
    internal static readonly TimeSpan RequestLimit = TimeSpan.FromSeconds(10);

    /// <summary>For the answers on their way when BeepBar quits.</summary>
    internal static readonly TimeSpan DrainLimit = TimeSpan.FromSeconds(2);

    private readonly ICliEngine _engine;
    private readonly TimeProvider _time;
    private readonly string _name;
    /// <summary>No new clients.</summary>
    private readonly CancellationTokenSource _stop = new();
    /// <summary>The ones being served are let go.</summary>
    private readonly CancellationTokenSource _drop;
    private readonly Task _accepting;

    private CliServer(ICliEngine engine, TimeProvider time, string name, NamedPipeServerStream first)
    {
        _engine = engine;
        _time = time;
        _drop = new(Timeout.InfiniteTimeSpan, time);
        _name = name;
        _accepting = Task.Run(() => AcceptAsync(first));
    }

    /// <summary>Null when the pipe cannot be made, such as when another process holds the name: BeepBar runs without the CLI.</summary>
    public static CliServer? Start(string name, ICliEngine engine, TimeProvider time)
    {
        try { return new(engine, time, name, Create(name, first: true)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Trace.WriteLine($"The CLI pipe is not available: {error.Message}"); return null; }
    }

    /// <summary>For this user alone, and never over the network.</summary>
    private static NamedPipeServerStream Create(string name, bool first)
    {
        var security = new PipeSecurity();
        using var me = WindowsIdentity.GetCurrent();
        security.AddAccessRule(new(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
        security.AddAccessRule(new(me.User!, PipeAccessRights.FullControl, AccessControlType.Allow));
        var options = PipeOptions.Asynchronous | (first ? PipeOptions.FirstPipeInstance : PipeOptions.None);
        return NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, CliWire.MaxClients, PipeTransmissionMode.Byte, options, 0, 0, security);
    }

    private async Task AcceptAsync(NamedPipeServerStream first)
    {
        // A place is taken before the next instance is made: Windows refuses an instance over the maximum.
        using var places = new SemaphoreSlim(CliWire.MaxClients);
        var clients = new HashSet<Task>();
        NamedPipeServerStream? next = first;
        try
        {
            while (true)
            {
                await places.WaitAsync(_stop.Token).ConfigureAwait(false);
                next ??= Create(_name, first: false);
                try { await next.WaitForConnectionAsync(_stop.Token).ConfigureAwait(false); }
                catch (IOException)
                {
                    // A client that connected and left before the wait: that instance is spent, the server is not.
                    var spent = next;
                    next = null;
                    // Made before the old one goes, so the name is never free; unless every other instance is taken.
                    if (places.CurrentCount > 0) next = Create(_name, first: false);
                    await spent.DisposeAsync().ConfigureAwait(false);
                    places.Release();
                    continue;
                }
                var connected = next;
                next = null;
                clients.RemoveWhere(task => task.IsCompleted);
                clients.Add(ServeAsync(connected, places));
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Trace.WriteLine($"The CLI pipe stopped: {error.Message}"); }
        finally
        {
            next?.Dispose();
            await Task.WhenAll(clients).ConfigureAwait(false);
        }
    }

    private async Task ServeAsync(NamedPipeServerStream pipe, SemaphoreSlim places)
    {
        try
        {
            await using var _ = pipe.ConfigureAwait(false);
            await CliExchange.ServeAsync(pipe, _engine, _time, RequestLimit, _stop.Token, _drop.Token).ConfigureAwait(false);
        }
        catch (Exception error) when (error is IOException or OperationCanceledException or ObjectDisposedException) { } // the client went, or BeepBar is quitting
        finally { places.Release(); }
    }

    /// <summary>
    /// Stops listening, lets the commands already answered reach their clients, at most <see cref="DrainLimit"/>, and
    /// drops the rest. Call it after the engine was asked to stop: it then answers <c>cancelled</c> to each command.
    /// </summary>
    public ValueTask DisposeAsync() => new(_stopping ??= StopAsync());

    /// <summary>Quitting and the end of the Windows session can both ask, one while the other waits.</summary>
    private Task? _stopping;

    private async Task StopAsync()
    {
        _stop.Cancel();
        _drop.CancelAfter(DrainLimit);
        await _accepting.ConfigureAwait(false);
        _stop.Dispose();
        _drop.Dispose();
    }
}
