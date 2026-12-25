using BeepBar.App;

namespace BeepBar.Tests;

public sealed class InstanceTests
{
    // ----- One process per data folder -----

    [Fact]
    public void A_data_folder_has_one_owner_at_a_time()
    {
        string folder = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        using (var first = DataFolderLock.Take(folder, TimeSpan.Zero))
        {
            Assert.NotNull(first);
            Assert.Null(OnAnotherThread(folder));
            Assert.Null(OnAnotherThread(folder.ToUpperInvariant() + Path.DirectorySeparatorChar)); // the same folder
            Assert.Equal(true, OnAnotherThread(folder + "-other"));
        }
        Assert.Equal(true, OnAnotherThread(folder));
    }

    [Fact]
    public void The_lock_counts_in_every_session_of_the_user()
    {
        string folder = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        using var owner = DataFolderLock.Take(folder, TimeSpan.Zero);
        Assert.StartsWith(@"Global\", DataFolderLock.Name(folder));
        Assert.True(Mutex.TryOpenExisting(DataFolderLock.Name(folder), out var same));
        same!.Dispose();
    }

    [Fact]
    public void An_owner_that_died_leaves_the_folder_free()
    {
        string folder = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        var owner = new Thread(() => DataFolderLock.Take(folder, TimeSpan.Zero)); // ends without releasing it
        owner.Start();
        owner.Join();
        // Windows gives the mutex up when the thread itself ends, which can be just after Join.
        using var next = DataFolderLock.Take(folder, TimeSpan.FromSeconds(10));
        Assert.NotNull(next);
    }

    /// <summary>A mutex belongs to a thread, so another thread stands for another process. True when it got the folder.</summary>
    private static bool? OnAnotherThread(string folder)
    {
        bool? taken = null;
        var thread = new Thread(() => { using var other = DataFolderLock.Take(folder, TimeSpan.Zero); if (other is not null) taken = true; });
        thread.Start();
        thread.Join();
        return taken;
    }

    // ----- Launches handed over by a second process -----

    [Fact]
    public void A_launch_that_arrives_before_the_app_listens_is_delivered_then()
    {
        var requests = new LaunchRequests();
        int opened = 0;
        requests.Arrived();
        requests.Arrived();
        requests.Listen(() => opened++);
        Assert.Equal(1, opened);
        requests.Arrived();
        Assert.Equal(2, opened);
    }

    [Fact]
    public void Nothing_arrived_means_nothing_opens()
    {
        var requests = new LaunchRequests();
        requests.Listen(() => Assert.Fail("opened"));
        Assert.False(requests.Close(() => { }));
    }

    [Fact]
    public void A_launch_nobody_has_handled_is_reported_at_the_end()
    {
        var requests = new LaunchRequests();
        requests.Listen(() => { }); // queued on the UI thread, which has already moved on
        requests.Arrived();
        Assert.True(requests.Close(() => { }));
    }

    [Fact]
    public void A_handled_launch_is_not_reported_again()
    {
        var requests = new LaunchRequests();
        requests.Listen(() => { });
        requests.Arrived();
        requests.Handled();
        Assert.False(requests.Close(() => { }));
    }

    [Fact]
    public void A_launch_after_the_end_starts_a_new_process()
    {
        var requests = new LaunchRequests();
        int started = 0;
        requests.Listen(() => Assert.Fail("opened"));
        requests.Close(() => started++);
        requests.Arrived();
        Assert.Equal(1, started);
    }
}
