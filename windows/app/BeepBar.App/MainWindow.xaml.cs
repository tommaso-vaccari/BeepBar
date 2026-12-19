using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

public sealed partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        Title = new ResourceLoader().GetString("beepbar_34eb1f"); // "BeepBar" from Strings/*/Resources.resw
        Activated += OnFirstActivated;
    }

    // B1 (#440): process start to the first window activation. Logged only when BEEPBAR_STARTUP_LOG names a file.
    private void OnFirstActivated(object sender, WindowActivatedEventArgs e)
    {
        Activated -= OnFirstActivated;
        var path = Environment.GetEnvironmentVariable("BEEPBAR_STARTUP_LOG");
        if (string.IsNullOrEmpty(path)) return;
        var ms = (DateTime.Now - Process.GetCurrentProcess().StartTime).TotalMilliseconds;
        File.AppendAllText(path, $"startup-to-first-activation {ms:F0} ms{Environment.NewLine}");
    }
}
