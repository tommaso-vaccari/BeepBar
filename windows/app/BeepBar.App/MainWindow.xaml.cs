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

    // B1 (#440): process start to the first window activation.
    private void OnFirstActivated(object sender, WindowActivatedEventArgs e)
    {
        Activated -= OnFirstActivated;
        StartupLog.Reached("startup-to-first-activation");
    }
}
