using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

public partial class App : Application
{
    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var native = new BeepbarNative();
        var check = AbiCheck.Run(native, out uint actual);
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
        _window = new MainWindow(native);
        _window.Activate();
    }

    private static string Version(uint v) => $"{v >> 16}.{v & 0xFFFF}";

    private Window? _window;
}
