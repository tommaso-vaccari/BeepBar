using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;

namespace BeepBar.App;

public partial class App : Application
{
    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // Only the 0.1 version check touches the real Core. The 0.2 exports are not there yet.
        var check = AbiCheck.Run(new BeepbarNative(), out uint actual);
        if (check != AbiCheckResult.Compatible)
        {
            NativeDialog.Error(check == AbiCheckResult.CoreMissing
                ? "BeepBar cannot start: the Core library (BeepbarCore.dll) was not found next to BeepBar.exe."
                : $"BeepBar cannot start: the Core library is version {actual >> 16}.{actual & 0xFFFF}, but this app needs {AbiCheck.Expected >> 16}.{AbiCheck.Expected & 0xFFFF}. Reinstall BeepBar.");
            Exit();
            return;
        }
        _window = new MainWindow();
        _window.Activate();
    }

    private Window? _window;
}
