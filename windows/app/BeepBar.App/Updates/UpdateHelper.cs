using System.ComponentModel;
using System.Diagnostics;

namespace BeepBar.App;

/// <summary>
/// Starts BeepBarUpdate.exe (windows/installer/update-helper), which waits for this process to end, runs the MSI and
/// starts BeepBar again. It runs from a copy next to the downloaded MSI: the installer replaces the installed one,
/// and WinSparkle deletes that folder at the next start.
/// </summary>
internal static class UpdateHelper
{
    public const string FileName = "BeepBarUpdate.exe";
    /// <summary>Passed back by the helper when the installer failed or was cancelled.</summary>
    public const string FailedArgument = "--update-failed";

    /// <returns>False when it could not be started; nothing has been installed then.</returns>
    public static bool Start(string installer, bool background)
    {
        try
        {
            string folder = Path.GetDirectoryName(installer)!;
            string helper = Path.Combine(folder, FileName);
            File.Copy(Path.Combine(AppContext.BaseDirectory, FileName), helper, overwrite: true);
            var start = new ProcessStartInfo(helper) { UseShellExecute = false, WorkingDirectory = folder };
            start.ArgumentList.Add(Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture));
            start.ArgumentList.Add(installer);
            start.ArgumentList.Add(background ? "1" : "0");
            Process.Start(start)?.Dispose();
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or Win32Exception)
        {
            Debug.WriteLine(error);
            return false;
        }
    }
}
