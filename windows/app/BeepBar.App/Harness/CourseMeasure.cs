using System.Diagnostics;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;

namespace BeepBar.App;

/// <summary>How long a course of 500 files takes to open, and what it costs. One layout for each run, so that the memory is of that layout alone.</summary>
internal static class CourseMeasure
{
    private const int Rounds = 5, Files = 500, Folders = 40;

    public static async Task RunAsync(ShellView view, ShellSession shell, CourseSession session, ParityContext context, CourseFileLayout layout)
    {
        Fill(context);
        session.ShowFilesAs(layout);
        var (made, rows) = (new List<double>(), new List<double>());
        for (int i = 0; i <= Rounds; i++)
        {
            shell.Go(new(ShellPageKind.Settings));
            view.UpdateLayout();
            long started = Stopwatch.GetTimestamp();
            shell.Go(ShellPage.Course(101));
            view.UpdateLayout();
            double page = Stopwatch.GetElapsedTime(started).TotalMilliseconds;
            await Later(view); // the rows follow the page
            view.UpdateLayout();
            if (i == 0) continue; // compiles the code
            made.Add(page);
            rows.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
        }

        var course = Look.Below(view).OfType<CourseView>().Single();
        double wide = course.ActualWidth;
        var steps = new List<double>();
        for (int i = 1; i <= 100; i++)
        {
            course.Width = wide - i;
            long started = Stopwatch.GetTimestamp();
            view.UpdateLayout();
            steps.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
        }
        course.Width = double.NaN;
        view.UpdateLayout();

        GC.Collect();
        GC.WaitForPendingFinalizers();
        GC.Collect();
        using var process = Process.GetCurrentProcess();
        Console.Error.WriteLine($"Course of {Files} files, {layout}: page {Median(made):0} ms, with its rows {Median(rows):0} ms ({string.Join(", ", rows.Select(time => time.ToString("0")))}), " +
            $"a pixel of resize {Median(steps):0.0} ms, at most {steps.Max():0.0} ms, {process.PrivateMemorySize64 >> 20} MB private, {process.WorkingSet64 >> 20} MB working set");
    }

    /// <summary>Half of the files at the root, the others in the folders; all with names that do not fit in a tile.</summary>
    private static void Fill(ParityContext context)
    {
        var course = JsonNode.Parse(context.Documents[(Model.Course, 101)])!;
        var sample = course["files"]![0]!;
        course["files"] = new JsonArray([.. Enumerable.Range(0, Files).Select(i =>
        {
            var file = sample.DeepClone();
            string name = $"Lecture {i:000} - Principal component analysis and its applications.pdf", folder = i < Files / 2 ? "" : $"Folder {i % Folders:00} with the material of a module";
            (file["id"], file["name"], file["folder"], file["path"]) = ($"f{i}", name, folder, folder.Length == 0 ? name : $"{folder}/{name}");
            return file;
        })]);
        context.Documents[(Model.Course, 101)] = course.ToJsonString();
    }

    private static double Median(List<double> times) => times.Order().ElementAt(times.Count / 2);

    private static Task Later(FrameworkElement view)
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }
}
