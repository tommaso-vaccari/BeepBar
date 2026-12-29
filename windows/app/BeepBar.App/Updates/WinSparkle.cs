using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BeepBar.App;

/// <summary>The part of WinSparkle 0.9 (winsparkle.h) BeepBar uses.</summary>
internal static unsafe partial class WinSparkle
{
    private const string Library = "WinSparkle.dll";

    [LibraryImport(Library, EntryPoint = "win_sparkle_set_appcast_url", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetAppcastUrl(string url);

    /// <returns>1 when the key is well formed.</returns>
    [LibraryImport(Library, EntryPoint = "win_sparkle_set_eddsa_public_key", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial int SetPublicKey(string base64);

    [LibraryImport(Library, EntryPoint = "win_sparkle_set_app_details", StringMarshalling = StringMarshalling.Utf16)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetAppDetails(string company, string name, string version);

    [LibraryImport(Library, EntryPoint = "win_sparkle_set_lang", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetLanguage(string iso);

    [LibraryImport(Library, EntryPoint = "win_sparkle_set_automatic_check_for_updates")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetAutomaticChecks(int enabled);

    /// <summary>Called on a WinSparkle thread with the downloaded file, after its signature was verified. 1: the app installs it.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_set_user_run_installer_callback")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetRunInstallerCallback(delegate* unmanaged[Cdecl]<char*, int> callback);

    /// <summary>A check found a new version. Called before its window shows it.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_set_did_find_update_callback")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetFoundCallback(delegate* unmanaged[Cdecl]<void> callback);

    /// <summary>The user closed the window, whatever it showed.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_set_update_dismissed_callback")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetDismissedCallback(delegate* unmanaged[Cdecl]<void> callback);

    /// <returns>Seconds since 1970, -1 before the first check.</returns>
    [LibraryImport(Library, EntryPoint = "win_sparkle_get_last_check_time")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial long GetLastCheckTime();

    /// <summary>Checks now and shows its window, also to say that there is nothing new.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_check_update_with_ui")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void Check();

    /// <summary>Checks now and shows its window only for a new version. A failure says nothing and leaves <see cref="GetLastCheckTime"/> as it was.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_check_update_without_ui")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void CheckQuietly();

    [LibraryImport(Library, EntryPoint = "win_sparkle_init")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void Init();

    /// <summary>Installs a new version without asking. Its window opens at once, also when there is none.</summary>
    [LibraryImport(Library, EntryPoint = "win_sparkle_check_update_with_ui_and_install")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void CheckAndInstall();

#if BEEPBAR_UPDATE_TEST
    [LibraryImport(Library, EntryPoint = "win_sparkle_set_error_callback")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetErrorCallback(delegate* unmanaged[Cdecl]<void> callback);

    [LibraryImport(Library, EntryPoint = "win_sparkle_set_did_not_find_update_callback")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void SetNoUpdateCallback(delegate* unmanaged[Cdecl]<void> callback);
#endif

    [LibraryImport(Library, EntryPoint = "win_sparkle_cleanup")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    public static partial void Cleanup();
}
