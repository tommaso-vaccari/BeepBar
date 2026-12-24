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
        Account = 8, PendingChoices = 9, Tour = 10, Notifications = 11, Organize = 12, ModuleFolders = 13, Root = 14;
}

/// <summary>BEEPBAR_LAYOUT_*.</summary>
public enum LayoutChoice { Webeep = 0, Module = 1, Week = 2 }

/// <summary>The settings the engine takes as a number; a switch is 0 or 1.</summary>
public enum EngineSetting { AutoSync, AutoSyncMinutes, DataSaver, Notifications, OnboardingCompleted, AgentAccess }

/// <summary>Event ids passed to the observer.</summary>
public static class EngineEventKind
{
    public const int SyncStatus = 1, Courses = 2, News = 3, Account = 4, Settings = 5, Notification = 6,
        PendingChoices = 7, RunEnded = 8, ShutdownReady = 9;
}
