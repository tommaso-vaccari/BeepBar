using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using BeepBar.App;
using Microsoft.Win32.SafeHandles;

internal sealed partial class WindowsPlatform : ICliPlatform
{
    private readonly string _data = DataDirectory();

    private static string DataDirectory()
    {
#if DEBUG
        // As the app: checks of a built copy use a disposable profile.
        if (Environment.GetEnvironmentVariable("BEEPBAR_TEST_APP_DATA_DIR") is { Length: > 0 } test && Path.IsPathFullyQualified(test)) return test;
#endif
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeepBar");
    }

    public bool IsAppRunning()
    {
        try
        {
            if (!Mutex.TryOpenExisting(DataFolderLock.Name(_data), out var mutex)) return false;
            mutex.Dispose();
            return true;
        }
        catch (UnauthorizedAccessException) { return true; } // held by a copy that runs as administrator
    }

    public bool IsAgentAccessSaved() => CliClient.ReadsAgentAccess(_data);

    public bool StartApp()
    {
        // Only the one beside this program: never one found through PATH or the current folder.
        string app = Path.Combine(AppContext.BaseDirectory, "BeepBar.exe");
        if (!File.Exists(app)) return false;
        try
        {
            // Through the shell, so BeepBar does not inherit the caller's output pipes and keep them open.
            Process.Start(new ProcessStartInfo(app, "--background") { UseShellExecute = true, WorkingDirectory = AppContext.BaseDirectory })?.Dispose();
            return true;
        }
        catch (Win32Exception) { return false; }
    }

    public async Task<Stream?> ConnectAsync(TimeSpan wait, CancellationToken cancel)
    {
        // Identification only: whoever answers cannot act as this user.
        var pipe = new NamedPipeClientStream(".", CliWire.PipeName(_data), PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Identification);
        try
        {
            await pipe.ConnectAsync(wait, cancel);
            return pipe;
        }
        catch (Exception error) when (error is TimeoutException or IOException or UnauthorizedAccessException)
        {
            await pipe.DisposeAsync();
            return null;
        }
    }

    public bool IsServerTrusted(Stream connection)
    {
        const uint queryLimitedInformation = 0x1000, tokenDuplicate = 0x2, tokenQuery = 0x8;
        if (!GetNamedPipeServerProcessId(((NamedPipeClientStream)connection).SafePipeHandle, out uint id)) return false;
        using var process = OpenProcess(queryLimitedInformation, false, id);
        if (process.IsInvalid || !OpenProcessToken(process, tokenDuplicate | tokenQuery, out var token)) return false;
        using (token)
        using (var server = new WindowsIdentity(token.DangerousGetHandle()))
        using (var me = WindowsIdentity.GetCurrent())
            return server.User is { } user && me.User is { } mine && user.Equals(mine);
    }

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint processId);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    private static partial SafeProcessHandle OpenProcess(uint access, [MarshalAs(UnmanagedType.Bool)] bool inherit, uint processId);

    [LibraryImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool OpenProcessToken(SafeProcessHandle process, uint access, out SafeAccessTokenHandle token);
}
