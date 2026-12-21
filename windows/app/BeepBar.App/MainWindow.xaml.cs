using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Windows.ApplicationModel.Resources;

namespace BeepBar.App;

public sealed partial class MainWindow : Window
{
    private readonly IBeepbarNative _native;
    private readonly DispatcherQueueDispatcher _dispatcher;
    private readonly ResourceLoader _strings = new();
    private readonly TaskCompletionSource _shutdownReady = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private Task _startup = Task.CompletedTask;
    private Engine? _engine;
    private bool _closing;
    private bool _canClose;

    public MainWindow(IBeepbarNative native)
    {
        InitializeComponent();
        _native = native;
        _dispatcher = new DispatcherQueueDispatcher(DispatcherQueue);
        Title = _strings.GetString("beepbar_34eb1f");
        Activated += OnFirstActivated;
        AppWindow.Closing += OnClosing;
    }

    // B1 (#440): process start to the first window activation. Logged only when BEEPBAR_STARTUP_LOG names a file.
    private void OnFirstActivated(object sender, WindowActivatedEventArgs e)
    {
        Activated -= OnFirstActivated;
        var path = Environment.GetEnvironmentVariable("BEEPBAR_STARTUP_LOG");
        if (!string.IsNullOrEmpty(path))
        {
            var ms = (DateTime.Now - Process.GetCurrentProcess().StartTime).TotalMilliseconds;
            File.AppendAllText(path, $"startup-to-first-activation {ms:F0} ms{Environment.NewLine}");
        }
        _startup = LoadSettingsAsync();
    }

    private async Task LoadSettingsAsync()
    {
        string language = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en";
        try
        {
            var (engine, creationStatus) = await Task.Run(() =>
            {
                string appDataDir = AppDataDirectory();
                string logDir = Path.Combine(appDataDir, "Logs");
                string config = JsonSerializer.Serialize(new { schemaVersion = 1, appDataDir, logDir, language, channel = "stable" });
                var created = Engine.Create(_native, _dispatcher, TimeProvider.System, config, out int status);
                return (created, status);
            });
            _engine = engine;
            if (engine is null)
            {
                ShowError(creationStatus);
                return;
            }

            engine.EventReceived += OnEngineEvent;
            if (_closing) return;
            var (snapshot, readStatus) = await Task.Run(() =>
            {
                int status = engine.Read<SettingsModel>(0, out var settings);
                return (settings, status);
            });
            if (_closing) return;
            if (snapshot is null)
                ShowError(readStatus);
            else
                ShowSettings(snapshot);
        }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException
            or DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            Debug.WriteLine(error);
            ShowError(Status.Internal);
        }
    }

    private static string AppDataDirectory()
    {
#if DEBUG
        // Native UI smoke checks use disposable state. Normal launches always use the local profile.
        string? testDirectory = Environment.GetEnvironmentVariable("BEEPBAR_TEST_APP_DATA_DIR");
        if (!string.IsNullOrEmpty(testDirectory))
        {
            if (!Path.IsPathFullyQualified(testDirectory))
                throw new IOException("BEEPBAR_TEST_APP_DATA_DIR must be absolute.");
            return testDirectory;
        }
#endif
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeepBar");
    }

    private void OnEngineEvent(EngineEvent e)
    {
        if (e.Kind == EngineEventKind.ShutdownReady)
            _shutdownReady.TrySetResult();
    }

    private async void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (_canClose) return;
        args.Cancel = true;
        if (_closing) return;
        _closing = true;
        StatusText.Text = _strings.GetString("LiveSettingsClosing");

        await Task.Yield(); // Let the cancelled Closing event return before Close can run again.
        await _startup;
        if (_engine is { } engine)
        {
            try
            {
                int status = await Task.Run(engine.RequestShutdown);
                if (status == Status.Ok)
                    await _shutdownReady.Task.WaitAsync(TimeSpan.FromSeconds(5));
                else
                    Debug.WriteLine($"Core shutdown request returned {status}.");
            }
            catch (TimeoutException error)
            {
                Debug.WriteLine(error);
            }
            finally
            {
                engine.EventReceived -= OnEngineEvent;
                await Task.Run(engine.Dispose);
            }
        }

        _canClose = true;
        Close();
    }

    private void ShowError(int status)
    {
        if (!_closing)
            StatusText.Text = string.Format(CultureInfo.CurrentCulture, _strings.GetString("LiveSettingsError"), status);
    }

    private void ShowSettings(SettingsModel settings)
    {
        StatusText.Text = _strings.GetString("LiveSettingsReadOnly");
        AddSection("LiveSettingsGeneral",
            ("language", "language_ac3c6a", settings.Language == SettingsLanguage.It ? _strings.GetString("LiveSettingsItalian") : _strings.GetString("LiveSettingsEnglish")),
            ("notifications", "notifications_b12bb6", OnOff(settings.NotificationsEnabled)));
        AddSection("LiveSettingsSync",
            ("autoSync", "LiveSettingsAutomaticSync", OnOff(settings.AutoSync.Enabled)),
            ("interval", "LiveSettingsInterval", string.Format(CultureInfo.CurrentCulture, _strings.GetString("min_b05282"), settings.AutoSync.IntervalMinutes)),
            ("dataSaver", "data_saver_4eb9c3", OnOff(settings.DataSaver)));
        AddSection("LiveSettingsMaterials",
            ("site", "LiveSettingsMoodleSite", settings.MoodleSite ?? _strings.GetString("LiveSettingsUnset")),
            ("folder", "course_folder_b6afcc", settings.RootPath ?? _strings.GetString("no_folder_chosen_2e61c6")),
            ("courses", "LiveSettingsEnabledCourses", settings.EnabledCourseIds.Length.ToString(CultureInfo.CurrentCulture)),
            ("setup", "LiveSettingsSetup", _strings.GetString(settings.OnboardingCompleted ? "LiveSettingsComplete" : "LiveSettingsIncomplete")),
            ("expired", "LiveSettingsExpiredCredentials", _strings.GetString(settings.CredentialExpired ? "LiveSettingsYes" : "LiveSettingsNo")));
    }

    private string OnOff(bool value) => _strings.GetString(value ? "LiveSettingsOn" : "LiveSettingsOff");

    private void AddSection(string title, params (string Id, string Label, string Value)[] rows)
    {
        var resources = Application.Current.Resources;
        var heading = new TextBlock { Text = _strings.GetString(title), Style = (Style)resources["BbHeadingTextStyle"] };
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        var section = new StackPanel { Spacing = 6 };
        section.Children.Add(heading);
        var list = new StackPanel();
        foreach (var (id, label, value) in rows)
        {
            var row = new Grid { Padding = new Thickness(12, 8, 12, 8), ColumnSpacing = 16 };
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
            var caption = new TextBlock { Text = _strings.GetString(label), TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
            var content = new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetAutomationId(content, $"liveSettings.{id}");
            Grid.SetColumn(content, 1);
            row.Children.Add(caption);
            row.Children.Add(content);
            list.Children.Add(row);
        }
        section.Children.Add(new Border
        {
            Background = (Brush)resources["BbFillBrush"],
            BorderBrush = (Brush)resources["BbHairlineBrush"],
            BorderThickness = new Thickness(1),
            CornerRadius = (CornerRadius)resources["BbRadiusOverlay"],
            Child = list,
        });
        SettingsSections.Children.Add(section);
    }
}
