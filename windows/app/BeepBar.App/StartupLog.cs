using System.Diagnostics;
using Microsoft.UI.Xaml.Media;

namespace BeepBar.App;

/// <summary>Timings for the performance budgets (#440), written only when BEEPBAR_STARTUP_LOG names a file.</summary>
internal static class StartupLog
{
    private static readonly string? s_path = Environment.GetEnvironmentVariable("BEEPBAR_STARTUP_LOG");

    public static bool IsOn => !string.IsNullOrEmpty(s_path);

    /// <summary>The time from process start.</summary>
    public static void Reached(string what)
    {
        if (IsOn) Write(what, DateTime.Now - Process.GetCurrentProcess().StartTime);
    }

    /// <summary>The time from <paramref name="started"/>, a <see cref="Stopwatch"/> timestamp, to the next rendered frame.</summary>
    public static void NextFrame(string what, long started)
    {
        if (IsOn) CompositionTarget.Rendered += OnRendered;

        void OnRendered(object? sender, RenderedEventArgs e)
        {
            CompositionTarget.Rendered -= OnRendered;
            Write(what, Stopwatch.GetElapsedTime(started));
        }
    }

    public static void Write(string what, TimeSpan time)
    {
        if (IsOn) File.AppendAllText(s_path!, $"{what} {time.TotalMilliseconds:F0} ms{Environment.NewLine}");
    }
}
