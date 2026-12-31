namespace BeepBar.Core.Interop;

/// <summary>Status codes of the 0.2 contract (BeepbarHeadless.h). Append-only; unknown negatives mean Internal.</summary>
public static class Status
{
    public const int Ok = 0;
    public const int InvalidArgument = -1;
    public const int Busy = -2;
    public const int NotSignedIn = -3;
    public const int NotFound = -4;
    public const int State = -5;
    public const int Io = -6;
    public const int Unsupported = -7;
    public const int Internal = -99;
}

/// <summary>Read model ids for beepbar_engine_read.</summary>
public static class Model
{
    public const int Home = 1, Courses = 2, Course = 3, News = 4, Settings = 5, Tray = 6, SyncStatus = 7,
        Account = 8, PendingChoices = 9, Tour = 10, Notifications = 11, Organize = 12, ModuleFolders = 13, Root = 14, Watchlist = 15, Playback = 16, Sites = 17, StudyTimer = 18, Ticks = 19;
}

/// <summary>BEEPBAR_LAYOUT_*.</summary>
public enum LayoutChoice { Webeep = 0, Module = 1, Week = 2 }

/// <summary>The settings the engine takes as a number; a switch is 0 or 1.</summary>
public enum EngineSetting { AutoSync, AutoSyncMinutes, DataSaver, Notifications, OnboardingCompleted, AgentAccess }

/// <summary>BEEPBAR_TIMER_*: what a study timer session counts.</summary>
public enum TimerMode { Countdown = 0, Stopwatch = 1, Pomodoro = 2 }

/// <summary>BEEPBAR_PLAYBACK_*: what the player says of itself.</summary>
public enum PlaybackReportKind { Playing = 0, Paused = 1, Closed = 2 }

/// <summary>BEEPBAR_PLAYBACK_CAUSE_*: why the player gave up.</summary>
public enum PlaybackFailure { Unknown = 0, Recoverable = 1, Permanent = 2, Stale = 3 }

/// <summary>BEEPBAR_AUDIO_*: what a lecture is heard through.</summary>
public enum AudioKind { Off = 0, Levelled = 1, Isolated = 2 }

/// <summary>BEEPBAR_PAGE_*: what the engine tells the browser of the recordings.</summary>
public enum PageCommand { Open = 1, Load = 2, Stop = 3, Run = 4, Cookies = 5, SetCookies = 6, DeleteCookie = 7, Show = 8, Hide = 9, Close = 10 }

/// <summary>What the browser of the recordings reports.</summary>
public enum PageEvent { LoadStarted = 1, LoadRedirected = 2, LoadFinished = 3, LoadFailed = 4, ProcessEnded = 5, CookiesChanged = 6, WindowClosed = 7 }

/// <summary>BEEPBAR_PAGE_ASK_*.</summary>
public enum PageQuestion { Navigation = 1, ServerError = 2, NewWindow = 3 }

/// <summary>Event ids passed to the observer.</summary>
public static class EngineEventKind
{
    public const int SyncStatus = 1, Courses = 2, News = 3, Account = 4, Settings = 5, Notification = 6,
        PendingChoices = 7, RunEnded = 8, ShutdownReady = 9, Recordings = 10, PlayerAsked = 11, CourseImages = 12, Timer = 13, TimerAlert = 14;
}
