namespace BeepBar.App;

/// <summary>
/// When a downloaded and verified update may be installed. A running sync is never cut short (#475): the install
/// waits for it, and the user can stop the sync or postpone the update. UI thread only.
/// </summary>
/// <param name="syncRunning">True while a run would be cut short by a quit.</param>
/// <param name="ask">Tells the user the update is waiting. The answer is a call to <see cref="Postpone"/>, or a stopped sync.</param>
/// <param name="stopAsking">Withdraws the question; called also when none is open.</param>
/// <param name="install">Quits BeepBar and installs this file.</param>
internal sealed class UpdateInstall(Func<bool> syncRunning, Action ask, Action stopAsking, Action<string> install)
{
    private string? _installer;

    public void Downloaded(string installer)
    {
        bool waiting = _installer is not null;
        _installer = installer;
        if (!syncRunning()) Start();
        else if (!waiting) ask();
    }

    public void SyncChanged()
    {
        if (_installer is not null && !syncRunning()) Start();
    }

    /// <summary>Forgets this download: WinSparkle offers the update again at its next check.</summary>
    public void Postpone() => _installer = null;

    private void Start()
    {
        string installer = _installer!;
        _installer = null;
        stopAsking();
        install(installer);
    }
}
