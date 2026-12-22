using System.Security.Cryptography;
using System.Text;

namespace BeepBar.App;

/// <summary>
/// One process per data folder. AppInstance alone does not give that: without a package its key belongs to the path
/// of the .exe, so an installed copy and a second one would run two engines on the same data. Windows frees it when the
/// process ends, however it ends, which is also when the old engine has certainly let go of its files.
/// </summary>
internal sealed class DataFolderLock : IDisposable
{
    private readonly Mutex _mutex;

    private DataFolderLock(Mutex mutex) => _mutex = mutex;

    /// <summary>Null when another process still has the folder after <paramref name="wait"/>. Belongs to the calling thread.</summary>
    public static DataFolderLock? Take(string folder, TimeSpan wait)
    {
        string name = Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder)).ToUpperInvariant();
        Mutex mutex;
        // Global: the folder is the same in every session of the user.
        try { mutex = new Mutex(false, @"Global\BeepBar-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(name)))); }
        catch (UnauthorizedAccessException) { return null; } // held by a copy that runs as administrator
        try
        {
            if (mutex.WaitOne(wait)) return new(mutex);
        }
        catch (AbandonedMutexException) { return new(mutex); } // the last owner ended without releasing it: ours now
        mutex.Dispose();
        return null;
    }

    public void Dispose()
    {
        _mutex.ReleaseMutex();
        _mutex.Dispose();
    }
}
