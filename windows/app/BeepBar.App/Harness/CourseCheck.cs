using System.Diagnostics;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace BeepBar.App;

/// <summary>Clicks around the real page of a course. Runs before the capture of a board with --check-preview and leaves the page as it was.</summary>
internal sealed class CourseCheck(FrameworkElement view, ShellSession shell, CourseSession session, ParityContext context, List<(string Path, bool Open)> opened)
{
    private static readonly (int, long) Course = (Model.Course, 101);
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        ListViewItem FirstRow() => (ListViewItem)((CourseList)Find("course.materials.list")!).ContainerFromIndex(((ItemsStackPanel)((CourseList)Find("course.materials.list")!).ItemsPanelRoot).FirstVisibleIndex);
        string before = context.Documents[Course];
        await Later(); // the rows follow the page
        var (lessons, files) = ((CourseList)Find("course.lessons.list")!, (CourseList)Find("course.materials.list")!);
        Expect(Find("course.lessons.row[0]") is ListViewItem && Find("course.materials.row[0]") is ListViewItem, "both lists have rows");
        await new PictureCheck(view, context, Expect).RunAsync(() => Find("course.cover.picture") is Border { Visibility: Visibility.Visible, ActualHeight: >= 148, Background: ImageBrush { ImageSource: WriteableBitmap cover } } && PictureCheck.Shows(cover), "WinCourse.picture.png");
        foreach (var (id, height, says) in new[] { ("course.lessons.row[0]", 48, "36 min rimasti"), ("course.lessons.group[0]", 30, "1 da fare"), ("course.materials.row[1]", 36, "1,8 MB") })
            Expect(Find(id) is ListViewItem { ActualHeight: var tall } item && tall >= height && Below(item).OfType<TextBlock>().Any(text => text.Text == says && text.ActualWidth > 0), $"{id} shows «{says}»");
        Expect(Find("course.lessons.group[0]") is ListViewItem { IsEnabled: false }, "a week is a title, not a row");
        Expect(Find("course.cover.button[0]") is Button { IsEnabled: true } && Find("course.cover.button[1]") is Button { IsEnabled: true }, "the cover plays a lesson and marks one");
        Expect(Find("course.lessons.check") is CheckBox { IsEnabled: true, IsChecked: false, ActualWidth: > 20 }, "a lesson has its box");
        Expect(Find("course.lessons.add") is Button { IsEnabled: true, ActualWidth: 32 }, "a lesson can be added from its link");
        Expect(Find("course.lessons.selection") is not FrameworkElement { ActualHeight: > 0 }, "no bar without a selection");
        lessons.SelectRange(new Microsoft.UI.Xaml.Data.ItemIndexRange(0, 4)); // with the title of a week
        await Later();
        Expect(Find("course.lessons.selection") is FrameworkElement { ActualHeight: >= 48 } bar && Below(bar).OfType<TextBlock>().Any(text => text.Text.EndsWith("lezioni selezionate", StringComparison.Ordinal)), "the selected lessons have a bar");
        var pageView = Look.Below(view).OfType<CourseView>().Single();
        Expect(pageView.LessonMenu(session.Shown!.Lessons.First(row => row.Id is not null)).Items.Count == 5, "the menu of several lessons marks and lists them");
        lessons.SelectedItems.Clear();
        Expect(pageView.LessonMenu(session.Shown!.Lessons.First(row => row.Id is not null)).Items.Count == 9, "the menu of a lesson");

        var filter = (SelectorBar)Find("course.lessons.filter")!;
        filter.SelectedItem = filter.Items[1];
        Expect(Name("course.lessons.row[0]").StartsWith("24 ·", StringComparison.Ordinal), "all the lessons start from the newest");
        filter.SelectedItem = filter.Items[0];
        Expect(Name("course.lessons.row[0]").StartsWith("15 ·", StringComparison.Ordinal), "what is to do starts from the oldest");

        var shellView = (ShellView)view;
        string[] Menu() => ShellCheck.Menu(shellView);
        string[] filters = ["Lezioni", "Da fare *", "Tutte", "Materiali", "Tutti *", "Nuovi", "Tuoi", "Mostra i file esclusi", "Tema dell'app"];
        Expect(Menu().Take(filters.Length).SequenceEqual(filters) && !Menu().Contains("Disposizione dei corsi"), $"the view menu of a course: {string.Join(", ", Menu())}");
        Expect(shellView.VisibleMenu.Items.OfType<RadioMenuFlyoutItem>().Take(3).Select(Name).SequenceEqual(["Lezioni: Da fare", "Lezioni: Tutte", "Materiali: Tutti"]), "a filter says of what: the title over it is not read");
        foreach (string filterName in new[] { "Tutte", "Nuovi", "Mostra i file esclusi" })
        {
            await ShellCheck.ChooseAsync(shellView, filterName);
            Expect(Menu().Contains(filterName + " *"), $"«{filterName}» is chosen in the view menu");
        }
        Expect(session.Shown!.Choices is { Lessons: LessonFilter.All, Files: FileFilter.New, Excluded: true }, "the page follows the view menu");
        foreach (string filterName in new[] { "Da fare", "Tutti", "Mostra i file esclusi" }) await ShellCheck.ChooseAsync(shellView, filterName);
        await Later();

        // A folder keeps the keyboard when it closes, and so does a file when others arrive over it.
        var folder = (ListViewItem)Find("course.materials.row[0]")!;
        folder.Focus(FocusState.Keyboard);
        files.Enter(Row(0));
        Expect(Find("course.materials.row[1]") is { } next && Name(next).StartsWith("Esercitazioni", StringComparison.Ordinal), "a closed folder hides its files");
        Expect(ReferenceEquals(Focused(), Find("course.materials.row[0]")), "the folder keeps the keyboard when it closes");
        files.Enter(Row(0));
        Expect(Name("course.materials.row[1]").StartsWith("Lecture 05", StringComparison.Ordinal), "and shows them again");
        ((Control)Find("course.materials.row[2]")!).Focus(FocusState.Keyboard);
        string focused = Name("course.materials.row[2]");
        Change(course =>
        {
            var newer = course["files"]![0]!.DeepClone();
            (newer["id"], newer["name"], newer["path"]) = ("newer", "A.pdf", "Slide/A.pdf");
            course["files"]!.AsArray().Add(newer);
        });
        Expect(Focused() is ListViewItem row && Name(row) == focused, "the keyboard stays on its file when another one arrives");

        opened.Clear();
        files.Enter(Row(2));
        Expect(opened.Count == 1 && opened[0].Open, "Enter opens a file");
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);

        await FilesAsync(files);
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);
        await PreviewAsync(files);
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);

        ((Button)Find("course.materials.sort[2]")!).Focus(FocusState.Keyboard);
        session.Sort(FileSort.Size);
        Expect(ReferenceEquals(Focused(), Find("course.materials.sort[2]")), "the title of a column keeps the keyboard");
        session.Sort(FileSort.Name);

        session.ToggleExcluded();
        files.ScrollIntoView(files.Items[^1]);
        Expect(Find("course.materials.excluded.title") is ListViewItem { IsEnabled: false }, "the excluded files are under their title");
        Expect(Find("course.materials.again") is Button { IsEnabled: true, ActualWidth: > 60 }, "each with a button that downloads it again");
        session.ToggleExcluded();

        Change(course => (course["files"], course["materials"]!["isLoaded"], course["materials"]!["problem"]) = (new JsonArray(), false, new JsonObject { ["kind"] = "failed", ["text"] = "Cartella non leggibile." }));
        Expect(Find("course.materials.openFolder") is Button && files.Items.Count == 0, "files that the engine could not list are in their folder");
        context.Documents[Course] = before;

        Change(course => course["files"] = new JsonArray([.. Enumerable.Range(0, 3000).Select(i => { var file = course["files"]![0]!.DeepClone(); (file["id"], file["name"], file["path"]) = ($"f{i}", $"{i:0000}.pdf", $"Slide/{i:0000}.pdf"); return file; })]));
        view.UpdateLayout();
        files.SelectedItem = files.Items[1500];
        files.ScrollIntoView(files.Items[1500], ScrollIntoViewAlignment.Leading);
        view.UpdateLayout();
        string top = Name(FirstRow());
        Change(course => { foreach (int i in Enumerable.Range(0, 300)) { var file = course["files"]![0]!.DeepClone(); (file["id"], file["name"], file["path"]) = ($"a{i}", $"0000 {i}.pdf", $"Slide/0000 {i}.pdf"); course["files"]!.AsArray().Add(file); } });
        view.UpdateLayout();
        Expect(files.SelectedItem is not null && files.SelectedIndex == 1800, $"300 files more keep the selected one ({files.SelectedIndex})");
        Expect(Name(FirstRow()) == top, $"and the place on screen («{top}», then «{Name(FirstRow())}»)");
        int made = Below(files).OfType<ListViewItem>().Count();
        Expect(files.Items.Count == 3301 && made < 100, $"of 3301 rows only those on screen are made, not {made}");

        var page = Below(view).OfType<CourseView>().Single();
        (page.Width, page.Height) = (600, 300); // what a small window at 200 % leaves
        view.UpdateLayout();
        foreach (string id in new[] { "course.cover", "course.lessons", "course.materials", "course.cover.button[0]" })
        {
            var part = (FrameworkElement)Find(id)!;
            double left = part.TransformToVisual(page).TransformPoint(new(0, 0)).X;
            Expect(left >= 0 && left + part.ActualWidth <= page.ActualWidth, $"{id} is inside a small window");
        }
        Expect(lessons.ActualHeight > 100 && files.ActualHeight > 100, "in a small window the lists are not flattened");
        Expect(Below(files).OfType<ListViewItem>().Count() < 100, "nor do they make every row");
        (page.Width, page.Height) = (double.NaN, double.NaN);

        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);
        var (open, times, rest) = (ShellPage.Course(101), new List<double>(), new List<double>());
        for (int i = 0; i < 5; i++)
        {
            shell.Go(new(ShellPageKind.Settings));
            view.UpdateLayout();
            long started = Stopwatch.GetTimestamp();
            shell.Go(open);
            view.UpdateLayout();
            times.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
            await Later(); // the page asked for its rows before this
            started = Stopwatch.GetTimestamp();
            Expect(Find("course.lessons.row[0]") is not null && Find("course.materials.row[0]") is not null, "the rows follow the page");
            rest.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
        }
        Console.Error.WriteLine($"Course: made in {string.Join(", ", times.Select(time => time.ToString("0")))} ms, rows in {string.Join(", ", rest.Select(time => time.ToString("0")))} ms");
        if (_failures.Count > 0) throw new InvalidOperationException("The page of a course does not do this:\n" + string.Join('\n', _failures));

        object Row(int index) => session.Shown!.Files[index];
    }

    /// <summary>The name in its row, the keys, the menu, where a file can be dropped, and the message.</summary>
    private async Task FilesAsync(CourseList files)
    {
        var page = Below(view).OfType<CourseView>().Single();
        CourseFileRow File(string id) => session.Shown!.Files.First(file => file.Id == id);
        ListViewItem Container(string name) => Below(files).OfType<ListViewItem>().First(item => Name(item).StartsWith(name, StringComparison.Ordinal));

        Container("Lecture 16").Focus(FocusState.Keyboard);
        Expect(files.Press!(File("l16"), VirtualKey.F2, VirtualKeyModifiers.None), "F2 is a key of a file");
        await Later();
        Expect(Find("course.materials.rename") is TextBox { SelectedText: "Lecture 16 - Adam" } && Focused() is TextBox, "F2 puts the keyboard in the name, on all but the extension");
        session.CancelRename();
        Expect(Find("course.materials.rename") is null && Focused() is ListViewItem back && Name(back).StartsWith("Lecture 16", StringComparison.Ordinal), $"Esc gives the keyboard back to the row, not to {Focused()}");
        session.StartRename(File("l16"));
        await Later();
        ((TextBox)Find("course.materials.rename")!).Text = "Adam.pdf";
        await Later();
        session.SubmitRename();
        Expect(session.RenameText == "Adam.pdf" && Find("course.materials.rename") is null && Focused() is ListViewItem, "Enter closes the field and leaves the keyboard in the list");
        Change(course => (course["generation"], course["materials"]!["problem"]) = (99, new JsonObject { ["kind"] = "failed", ["text"] = "Esiste già." }));
        await Later();
        Expect(Find("course.materials.rename") is TextBox { Text: "Adam.pdf" } && Find("course.problem") is InfoBar { IsOpen: true, Message: "Esiste già." }, "a name that cannot be used comes back with the reason");
        session.CancelRename();
        session.HideProblem();
        Expect(Find("course.problem") is not InfoBar { Visibility: Visibility.Visible }, "the reason can be put away");

        var words = page.Menu(File("l22"))!.Items.OfType<MenuFlyoutItem>().Select(item => item.Text).ToArray();
        Expect(words is ["Apri", "Mostra in Esplora file", "Rinomina", "Sposta in", "Cartella del corso", "Esercitazioni", "Problem set", "Esami", "I tuoi file", "Copia il percorso", "Sposta nel Cestino"], $"the menu of a file, not {string.Join(" | ", words)}");
        var folder = session.Shown!.Files.First(file => file is { Id: null, Name: "Esercitazioni" });
        Expect(page.DropOn(File("l22"), folder) is { Key: "folder Esercitazioni", Caption: "Sposta in Esercitazioni" } && page.DropOn(File("l22"), File("l23")) is null, "a file can be dropped on another folder, not on its own");
        files.Mark(page.DropOn(File("l22"), folder));
        Expect(Container("Esercitazioni").ContentTemplateRoot is Border { BorderThickness.Top: 1 }, "that folder is marked");
        files.Mark(null);
        Expect(Container("Esercitazioni").ContentTemplateRoot is Border { BorderThickness.Top: 0 }, "until the file is dropped");

        Container("Lecture 16").Focus(FocusState.Keyboard);
        Expect(files.Press(File("l16"), VirtualKey.Delete, VirtualKeyModifiers.None), "Canc is a key of a file");
        Change(course =>
        {
            course["files"]!.AsArray().First(file => (string)file!["id"]! == "l16")!["state"] = "excluded";
            (course["materials"]!["problem"], course["materials"]!["undo"]) = (null, new JsonObject { ["text"] = "nel Cestino", ["depth"] = 1 });
        });
        Expect(Find("course.toast.button") is Button button && Name(button) == "Scarica di nuovo" && page.IsToastRunning, "the message offers the file again, for a while");
        Expect(Focused() is ListViewItem following && Name(following).StartsWith("Lecture 22", StringComparison.Ordinal), $"the keyboard goes to the file that follows, not to {Focused()}");
        ((Button)Find("course.toast.button")!).Focus(FocusState.Keyboard);
        Expect(!page.IsToastRunning, "the message stays while the keyboard is on it");
        Container("Lecture 22").Focus(FocusState.Keyboard);
        await Later();
        Expect(page.IsToastRunning, "and goes some time after");
        session.HideToast();
        Expect(Find("course.toast") is not FrameworkElement { Visibility: Visibility.Visible } && !page.IsToastRunning, "the message goes");
    }

    /// <summary>The preview of a file (Space).</summary>
    private async Task PreviewAsync(CourseList files)
    {
        string settings = context.Documents[(Model.Settings, 0)];
        using (var samples = new PreviewSamples(context))
        {
            session.Published(EngineEventKind.Settings);
            var page = Below(view).OfType<CourseView>().Single();
            Expect(files.Press!(session.Shown!.Files.First(file => file.Id == "l15"), VirtualKey.Space, VirtualKeyModifiers.None) && page.Shown is not null, "Space opens the preview");
            var look = page.Shown!;
            look.Pin();
            await look.Loaded;
            look.Panel.UpdateLayout(); // on a slow machine the frame that lays it out comes later
            await Later();
            Expect(look.Page.Content is Image { ActualWidth: > 500 } && look.Thumbs.Items.Count == 3, $"a slide is shown with its pages at the side, not {look.Page.Content}, {(look.Page.Content as Image)?.ActualWidth:0} wide, {look.Thumbs.Items.Count} pages");
            Expect(ReferenceEquals(Focused(), look.Page), $"the keyboard is in the preview, not on {Focused()}");
            look.Turn(1);
            await look.Loaded;
            Expect(look.Thumbs.SelectedIndex == 1 && Name(look.Page) == "Lecture 15 - Gradient descent.pdf, Pagina 2 di 3", $"Page Down turns the page, not to {Name(look.Page)}");

            long started = Stopwatch.GetTimestamp();
            look.Step(1);
            await look.Loaded;
            Console.Error.WriteLine($"Preview: a PDF of 300 pages in {Stopwatch.GetElapsedTime(started).TotalMilliseconds:0} ms");
            await Later();
            look.Panel.UpdateLayout();
            Expect(look.Current.Id == "l16" && look.Thumbs.Items.Count == 300 && Below(look.Thumbs).OfType<ListViewItem>().Count() < 40, "the arrow goes to the next file, and only the pages on screen are drawn");
            Expect(look.Page.ScrollableHeight > 0, "an upright page scrolls");
            File.Delete(samples.Path("Slide/Lecture 16 - Adam.pdf"));
            Expect(!File.Exists(samples.Path("Slide/Lecture 16 - Adam.pdf")), "a file that is shown can be deleted");
            look.Step(1);
            look.Step(1);
            await look.Loaded;
            Expect(look.Current.Id == "l23" && look.Page.Content is StackPanel, "a file that is not there has its name instead");
            for (int i = 0; i < 20 && look.Current.Name != "Appunti L15.md"; i++) look.Step(1);
            await look.Loaded;
            Expect(look.Page.Content is TextBlock { Text: var text } && text.StartsWith("# Appunti", StringComparison.Ordinal), "a text is read");
            File.WriteAllText(samples.Path(CourseFiles.Folder(look.Current.Path) + "/" + look.Current.Name), string.Concat(Enumerable.Repeat("{\"valore\": 12345}, ", FilePreview.MostText / 18)));
            look.Step(1);
            await look.Loaded;
            look.Step(-1);
            await look.Loaded;
            started = Stopwatch.GetTimestamp();
            look.Panel.UpdateLayout();
            Console.Error.WriteLine($"Preview: the longest text laid out in {Stopwatch.GetElapsedTime(started).TotalMilliseconds:0} ms");
            look.Step(1, isHeld: true);
            Expect(look.Page.Content is null, "a file passed with the key held down is not read");
            look.Step(-1);
            await look.Loaded;
            var closed = new TaskCompletionSource();
            look.Closed += _ => closed.TrySetResult();
            session.Activated(true); // another capture may have come to the front, and the preview takes no keyboard from it
            look.Close();
            await closed.Task.WaitAsync(TimeSpan.FromSeconds(5));
            await Later();
            Expect(page.Shown is null && files.SelectedItem is not null && Focused() is ListViewItem row && Name(row).StartsWith("Appunti L15.md", StringComparison.Ordinal), $"closing it leaves the keyboard on the file that was shown, not on {Focused()}");
        }
        context.Documents[(Model.Settings, 0)] = settings;
        session.Published(EngineEventKind.Settings);
    }

    private Task Later()
    {
        var done = new TaskCompletionSource();
        view.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, done.SetResult);
        return done.Task;
    }

    private object? Focused() => FocusManager.GetFocusedElement(view.XamlRoot);
    private string Name(string id) => Find(id) is { } element ? Name(element) : "";
    private static string Name(DependencyObject element) => AutomationProperties.GetName(element);

    private void Change(Action<JsonNode> change)
    {
        var course = JsonNode.Parse(context.Documents[Course])!;
        change(course);
        context.Documents[Course] = course.ToJsonString();
        session.Published(EngineEventKind.Courses);
    }

    private void Expect(bool holds, string what)
    {
        if (!holds) _failures.Add(what);
    }

    private DependencyObject? Find(string id)
    {
        view.UpdateLayout();
        return Below(view).FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == id && element is FrameworkElement { ActualHeight: > 0 });
    }

    private static IEnumerable<DependencyObject> Below(DependencyObject parent)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            yield return child;
            foreach (var inside in Below(child)) yield return inside;
        }
    }
}
