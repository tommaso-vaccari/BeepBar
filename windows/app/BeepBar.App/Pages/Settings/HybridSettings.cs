#if DEBUG
using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private bool useLiveSettings;
    private Task? liveSettingsLoad;
    private SettingsModel? liveSettingsSnapshot;
    private bool liveSettingsFailed;

    private async Task LoadLiveSettings(Action redraw)
    {
        string language = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en";
        try { liveSettingsSnapshot = await Task.Run(() => ReadLiveSettings(language)); }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException
            or DllNotFoundException or EntryPointNotFoundException or BadImageFormatException or TimeoutException)
        {
            Debug.WriteLine(error);
        }
        liveSettingsFailed = liveSettingsSnapshot is null;
        redraw();
    }

    private static async Task<SettingsModel?> ReadLiveSettings(string language)
    {
        var native = new BeepbarNative();
        const uint settingsAbi = 2;
        if (!AbiCheck.IsCompatible(settingsAbi, native.AbiVersion())) return null;

        string appDataDir = Environment.GetEnvironmentVariable("BEEPBAR_TEST_APP_DATA_DIR")
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeepBar");
        if (!Path.IsPathFullyQualified(appDataDir)) return null;
        string logDir = Path.Combine(appDataDir, "Logs");
        string config = JsonSerializer.Serialize(new { schemaVersion = 1, appDataDir, logDir, language, channel = "stable" });
        using var engine = Engine.Create(native, new BackgroundDispatcher(), TimeProvider.System, config, out _);
        if (engine is null) return null;

        var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        engine.EventReceived += e =>
        {
            if (e.Kind == EngineEventKind.ShutdownReady) ready.TrySetResult();
        };
        try
        {
            return engine.Read<SettingsModel>(0, out var settings) == Status.Ok ? settings : null;
        }
        finally
        {
            if (engine.RequestShutdown() == Status.Ok)
                await ready.Task.WaitAsync(TimeSpan.FromSeconds(5)).ConfigureAwait(false);
        }
    }

    private FrameworkElement LiveSettingsNotice()
    {
        string key = settingsTab is 0 or 2 or 4
            ? liveSettingsSnapshot is not null ? "HybridSettingsReadOnly"
                : liveSettingsFailed ? "HybridSettingsUnavailable" : "HybridSettingsLoading"
            : "HybridSettingsExamples";
        var hint = Text(S(key), "BbCaptionTextStyle", secondary: true);
        hint.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetAutomationId(hint, "settings.source");
        return hint;
    }

    private void DrawLiveSettings(SettingsModel snapshot, Action<string, FrameworkElement[]> group,
        Func<string, string?, FrameworkElement, bool, FrameworkElement> line)
    {
        string OnOff(bool value) => S(value ? "HybridSettingsOn" : "HybridSettingsOff");
        FrameworkElement Row(string id, string label, string value)
        {
            var text = Text(value, "BbBodyStrongTextStyle");
            text.TextWrapping = TextWrapping.Wrap;
            text.MaxWidth = 290;
            AutomationProperties.SetAutomationId(text, $"liveSettings.{id}");
            return line(S(label), null, text, id == "folder");
        }

        switch (settingsTab)
        {
            case 0:
                group(S("HybridSettingsPreferences"),
                    [Row("language", "language_ac3c6a", snapshot.Language == SettingsLanguage.It ? "Italiano" : "English")]);
                group(S("HybridSettingsMaterials"),
                    [Row("folder", "course_folder_b6afcc", snapshot.RootPath ?? S("no_folder_chosen_2e61c6"))]);
                break;
            case 2:
                group(S("HybridSettingsSchedule"),
                    [Row("autoSync", "HybridSettingsAutomatic", OnOff(snapshot.AutoSync.Enabled)),
                     Row("interval", "HybridSettingsInterval", Format("min_b05282", snapshot.AutoSync.IntervalMinutes)),
                     Row("dataSaver", "data_saver_4eb9c3", OnOff(snapshot.DataSaver)),
                     Row("notifications", "notifications_b12bb6", OnOff(snapshot.NotificationsEnabled))]);
                group(S("HybridSettingsMaterials"),
                    [Row("courses", "HybridSettingsCourses", snapshot.EnabledCourseIds.Length.ToString(CultureInfo.CurrentCulture))]);
                break;
            case 4:
                group("Moodle",
                    [Row("site", "HybridSettingsMoodle", snapshot.MoodleSite ?? S("HybridSettingsUnset")),
                     Row("setup", "HybridSettingsSetup", S(snapshot.OnboardingCompleted ? "HybridSettingsComplete" : "HybridSettingsIncomplete")),
                     Row("expired", "HybridSettingsCredentials", S(snapshot.CredentialExpired ? "HybridSettingsYes" : "HybridSettingsNo"))]);
                break;
        }
    }

    private sealed class BackgroundDispatcher : IUiDispatcher
    {
        public bool TryEnqueue(Action action) => ThreadPool.QueueUserWorkItem(static callback => callback(), action, preferLocal: false);
    }
}
#endif
