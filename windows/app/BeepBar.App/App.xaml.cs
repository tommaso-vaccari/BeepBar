using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

public partial class App : Application
{
    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // Text and what is under it are always the two of one system pair here (#850), and Auto would put a plate behind every word as
        // well, on buttons and badges too. Here and not in App.xaml: Windows App SDK 2.7.2 leaves it at Auto from there.
        HighContrastAdjustment = ApplicationHighContrastAdjustment.None;
#if DEBUG
#if BEEPBAR_STANDALONE_PREVIEW
        const bool previewByDefault = true;
#else
        const bool previewByDefault = false;
#endif
#if BEEPBAR_HYBRID_PREVIEW
        const bool liveSettings = true;
#else
        const bool liveSettings = false;
#endif
        if (TokenGallery.TryLaunch(out var preview)
            || ParityHarness.TryLaunch(out preview)
            || HomePreview.TryLaunch(out preview, previewByDefault, liveSettings))
        {
            _window = preview;
            return;
        }
#endif
        var check = AbiCheck.Run(new BeepbarNative(), out uint actual);
        if (check != AbiCheckResult.Compatible)
        {
            // The language setting lives in the engine, which is not reachable before the check passes:
            // these texts follow the OS UI language (ResourceLoader default).
            var strings = new ResourceLoader();
            NativeDialog.Error(check == AbiCheckResult.CoreMissing
                ? strings.GetString("AbiCoreMissing")
                : string.Format(strings.GetString("AbiMismatch"), Version(actual), Version(AbiCheck.Expected)));
            Exit();
            return;
        }
        _host = new AppHost(this, background: AppHost.IsBackground(Environment.CommandLine));
    }

    private static string Version(uint v) => $"{v >> 16}.{v & 0xFFFF}";

#if DEBUG
    private Window? _window;
#endif
    private AppHost? _host;
}
