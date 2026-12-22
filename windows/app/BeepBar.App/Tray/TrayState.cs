using System.Globalization;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What the notification area shows for the engine's TRAY model.</summary>
internal static class TrayState
{
    private static readonly int[] Frames = [0, 4, 25, 50, 75, 100];

    /// <summary>File name in Assets/Tray/Icons without theme and extension (Assets/README.md maps the states).</summary>
    public static string IconFile(TrayIcon icon, double? progress) => icon switch
    {
        // While the total is unknown a sliver shows that something started, as on the Mac.
        TrayIcon.Syncing => $"syncing-{Nearest(progress * 100 ?? 4):000}",
        TrayIcon.Cancelling => "syncing-000",
        TrayIcon.NeedsYou => "needs-choice",
        TrayIcon.Retrying => "retrying",
        TrayIcon.Dimmed => "offline",
        _ => "idle",
    };

    /// <summary>The Mac's icon texts. <paramref name="text"/> looks a key up in Strings/*/Resources.resw.</summary>
    public static string Tooltip(TrayModel? model, Func<string, string> text) => model?.Icon switch
    {
        null => "BeepBar",
        TrayIcon.Syncing when model.Progress is { } p => string.Format(CultureInfo.CurrentCulture, text("TraySyncing"), Math.Round(p * 100)),
        TrayIcon.Syncing => text("beepbar_checking_for_updates_d56fd0"),
        TrayIcon.Cancelling => text("beepbar_stopping_the_sync_b22b00"),
        TrayIcon.NeedsYou => text("beepbar_needs_your_attention_ae9078"),
        TrayIcon.Retrying => text("beepbar_sync_incomplete_retrying_on_its_own_f1c24e"),
        TrayIcon.Dimmed => text("beepbar_paused_or_offline_d69f55"),
        _ => text("beepbar_up_to_date_356b5d"),
    };

    /// <summary>Whether "Sync now" can do something. The engine still checks the request itself.</summary>
    public static bool CanSync(TrayModel? model) =>
        model is { CanStop: false, Icon: not (TrayIcon.Syncing or TrayIcon.Cancelling), ShellState: not TrayShellState.Nofolder };

    private static int Nearest(double percent) => Frames.MinBy(frame => Math.Abs(frame - percent));
}
