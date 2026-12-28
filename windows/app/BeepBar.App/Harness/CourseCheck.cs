using System.Diagnostics;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace BeepBar.App;

/// <summary>Clicks around the real page of a course. Runs before the capture of a board with --check-preview and leaves the page as it was.</summary>
internal sealed partial class CourseCheck(FrameworkElement view, ShellSession shell, CourseSession session, ParityContext context, List<(string Path, bool Open)> opened)
{
    private static readonly (int, long) Course = (Model.Course, 101);
    private readonly List<string> _failures = [];

    public async Task RunAsync()
    {
        ListViewItem FirstRow() => (ListViewItem)((CourseList)Find("course.materials.list")!).ContainerFromIndex(((ItemsStackPanel)((CourseList)Find("course.materials.list")!).ItemsPanelRoot).FirstVisibleIndex);
        string before = context.Documents[Course];
        await Later(); // the rows follow the page
        if (view.ActualWidth < 1024) Expect(Find("nav.section[1]") is not FrameworkElement { Visibility: Visibility.Visible }, "the narrow sidebar has no room for a title");
        if (session.Shown is { LessonsLoading: true, FilesLoading: true })
        {
            Expect(Below(view).OfType<Grid>().Count(grid => grid.ActualHeight > 200 && AutomationProperties.GetName(grid) == "Caricamento") == 2, "both lists show the shape of their rows while they load, and say so");
            Expect(Find("course.lessons.row[0]") is null && Find("course.materials.row[0]") is null, "a list that loads has no rows");
            Report();
            return;
        }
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
        await IconsAsync(files);
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);
        await ColumnsAsync();
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);
        await GalleryAsync(files);
        context.Documents[Course] = before;
        session.Published(EngineEventKind.Courses);
        session.ShowFilesAs(CourseFileLayout.List);
        await Later();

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
        var (open, times, rest, pages) = (ShellPage.Course(101), new List<double>(), new List<double>(), new List<WeakReference>());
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
            Track();
            session.ShowFilesAs(CourseFileLayout.Gallery);
            await Later();
            session.ShowFilesAs(CourseFileLayout.Columns);
            await Later();
            var column = (CourseList)Find("course.materials.column[0]")!;
            (column.ContainerFromIndex(0) as Control)!.Focus(FocusState.Pointer);
            column.SelectedIndex = 0; // as a click: the page waits for a second one
            session.ShowFilesAs(CourseFileLayout.List);
        }
        for (int i = 0; i < 50 && Alive() > 1; i++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            await Later();
        }
        Expect(Alive() <= 1, $"a page that was left is freed: {Alive()} of {pages.Count} are still there");
        Console.Error.WriteLine($"Course: made in {string.Join(", ", times.Select(time => time.ToString("0")))} ms, rows in {string.Join(", ", rest.Select(time => time.ToString("0")))} ms");
        Report();

        object Row(int index) => session.Shown!.Files[index];
        void Track() => pages.Add(new WeakReference(Below(view).OfType<CourseView>().Single()));
        int Alive() => pages.Count(page => page.IsAlive);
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
        Expect(words is ["Anteprima", "Apri", "Mostra in Esplora file", "Rinomina", "Sposta in", "Cartella del corso", "Esercitazioni", "Problem set", "Esami", "I tuoi file", "Copia il percorso", "Sposta nel Cestino"], $"the menu of a file, not {string.Join(" | ", words)}");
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

        // One that is in no window: it goes by itself without ever being loaded.
        var ended = new TaskCompletionSource();
        var brief = new Toast("check.toast", files, ended.SetResult, TimeSpan.FromMilliseconds(1));
        brief.Show(Look.Of(view), 1, "Fatto", "\uE73E", null, isNew: true);
        await ended.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Expect(!brief.IsRunning, "a message goes by itself when its time is over");
    }

    /// <summary>One folder at a time: what the keys act on, where the keyboard goes, and what stays in sight.</summary>
    private async Task IconsAsync(CourseList files)
    {
        const string module = "Materiale del secondo modulo di laboratorio", deep = "Slide/" + module + "/Esercizi svolti in aula/Settimana del gradiente";
        var (sent, folders) = (new List<string>(), context.Folders);
        context.Folders = (name, _) => { sent.Add(name); return Status.Ok; };
        CourseFileRow Shown(string id) => session.Shown!.Files.First(file => file.Id == id);
        string Open() => session.Shown!.Choices.FileFolder;
        void Trashes(bool does, string when)
        {
            sent.Clear();
            files.PressFocused(VirtualKey.Delete);
            Expect(Focused() is ListViewItem && sent.Contains("FileTrash") == does, $"{when}, Canc {(does ? "trashes the selected file" : "trashes nothing")}, not {string.Join(", ", sent)}");
        }
        void TakeAway(string id) => Change(course => course["files"]!.AsArray().Remove(course["files"]!.AsArray().First(file => (string)file!["id"]! == id)));

        string full = context.Documents[Course];
        files.Go("file l22", focus: true);
        Trashes(true, "in the list, on the selected file");
        TakeAway("l22");
        Expect(files.SelectedItem is null, "in the list too a file that a sync took away leaves nothing selected");
        Trashes(false, "in the list, after a sync took the selected file away");
        context.Documents[Course] = full;
        session.Published(EngineEventKind.Courses);

        Change(course =>
        {
            var file = course["files"]!.AsArray().First(file => (string)file!["id"]! == "l5")!.DeepClone();
            (file["id"], file["folder"], file["path"]) = ("deep", deep, $"{deep}/{file["name"]}");
            course["files"]!.AsArray().Add(file);
        });
        session.ShowFilesAs(CourseFileLayout.Icons);
        await Later();
        files.Go("folder Esercitazioni", focus: true);
        files.Enter(session.Shown!.Files.First(file => file.Path == "Esercitazioni"));
        await Later();
        Expect(Open() == "Esercitazioni" && files.SelectedItem is null && session.Shown!.Files[0].Id is not null, "a folder opens with nothing selected");
        Trashes(false, "in a folder just opened, with the keyboard on its first file");

        session.ShowFileFolder("Slide");
        files.Go("file l22", focus: true);
        files.PressFocused(VirtualKey.F2);
        for (long begun = System.Diagnostics.Stopwatch.GetTimestamp(); Focused() is not TextBox && System.Diagnostics.Stopwatch.GetElapsedTime(begun).TotalSeconds < 3;) await Later(); // a tile with a long name is made in more than one turn
        if (Focused() is TextBox field)
        {
            field.Select(0, 0);
            await Arrow(field, VirtualKey.Left);
            field.Select(field.Text.Length, 0);
            await Arrow(field, VirtualKey.Right);
        }
        else Expect(false, $"F2 opens the name of a tile, not {Focused()}");
        session.CancelRename();
        files.Go("file l22", focus: true);
        Trashes(true, "on the selected file");
        TakeAway("l22");
        Expect(files.SelectedItem is null, "a file that a sync took away leaves nothing selected");
        Trashes(false, "after a sync took the selected file away");

        var tile = (ListViewItem)files.ContainerFromIndex(0);
        var name = Below(tile).OfType<TextBlock>().First(text => text.Text.Contains('…'));
        var count = Below(tile).OfType<TextBlock>().Last();
        double bottom = count.TransformToVisual(tile).TransformPoint(new(0, count.ActualHeight)).Y;
        Expect(name.ActualHeight >= 30 && count.Text == "1 file" && bottom <= tile.ActualHeight, $"a folder with a name on two lines shows its count: it ends at {bottom:0} of {tile.ActualHeight:0}");

        session.ShowFileFolder(deep);
        await Later();
        var path = (BreadcrumbBar)Find("course.materials.breadcrumb")!;
        BreadcrumbBarItem? Crumb(string says) => Below(path).OfType<BreadcrumbBarItem>().FirstOrDefault(item => Below(item).OfType<TextBlock>().Any(text => text.Text == says && text.ActualWidth > 0));
        Expect(Crumb("Settimana del gradiente") is { } last && last.TransformToVisual(path).TransformPoint(new(0, 0)) is { X: >= 0 } at && at.X < path.ActualWidth, "the open folder is in sight at the end of a long path");
        var parent = (Button)Find("course.materials.parent")!;
        Expect(Name(parent) == "Cartella superiore", $"the arrow says where it goes, not {Name(parent)}");
        await Press(parent, "Settimana del gradiente");
        await Press(parent, "Esercizi svolti in aula");
        Expect(Open() == $"Slide/{module}" && ReferenceEquals(parent, Find("course.materials.parent")) && ReferenceEquals(path, Find("course.materials.breadcrumb")), $"the controls over the icons stay, now for {Open()}");
        if (Crumb("Slide") is { } slide) await Press(slide, module);
        else Expect(false, "every folder of the path is a link");
        Expect(Open() == "Slide", $"a name of the path leads to its folder, not to {Open()}");
        await Press(parent, "Slide");
        Expect(Open().Length == 0 && !parent.IsEnabled, "the arrow ends at the course");

        // The folders that do not fit are in the menu of «…», which closes while the page goes up.
        Expect(Name(path) == "Cartella del corso", $"the path has a name, not «{Name(path)}»");
        session.ShowFileFolder(deep);
        await Later();
        ShowInWindow(path);
        await FramesAsync(2); // «…» makes its menu when it hears Loaded, and one opened before that is replaced by an empty one
        var more = Below(path).OfType<BreadcrumbBarItem>().First(item => item.ActualWidth > 0);
        more.Focus(FocusState.Keyboard);
        ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(more).GetPattern(PatternInterface.Invoke)).Invoke();
        BreadcrumbBarItem? hidden = null;
        await Until(() => (hidden = VisualTreeHelper.GetOpenPopupsForXamlRoot(view.XamlRoot).SelectMany(popup => Below(popup.Child)).OfType<BreadcrumbBarItem>()
            .FirstOrDefault(item => Below(item).OfType<TextBlock>().Any(text => text.Text == "Corso"))) is not null);
        if (hidden is null) Expect(false, $"the menu of «…» has the folders that do not fit, the keyboard is on {Focused()}");
        else await Press(hidden, "Slide");
        Expect(Open().Length == 0, $"a folder of that menu opens, not {Open()}");
        view.Margin = default;

        var order = (DropDownButton)Find("course.materials.sort")!;
        order.Focus(FocusState.Keyboard);
        session.Sort(FileSort.Name);
        Expect(ReferenceEquals(Focused(), order) && AutomationProperties.GetItemStatus(order).Length > 0, "the order keeps the keyboard when it turns round");
        session.Sort(FileSort.Name);

        session.ShowFilesAs(CourseFileLayout.List);
        files.Go("file l24", focus: false);
        session.ShowFilesAs(CourseFileLayout.Icons, Shown("l24"));
        view.UpdateLayout();
        Expect(Open() == "Slide" && files.Selected.OfType<CourseFileRow>().SingleOrDefault() is { Id: "l24" }, "the icons open on the selected file");
        session.ShowFilesAs(CourseFileLayout.List, Shown("l24"));
        view.UpdateLayout();
        Expect(files.Selected.OfType<CourseFileRow>().SingleOrDefault() is { Id: "l24" }, "and the list keeps it");

        session.ShowFilesAs(CourseFileLayout.Icons);
        Change(course => course["files"] = new JsonArray([.. Enumerable.Range(0, 1000).Select(i => Numbered(course, $"f{i}", $"{i:0000}.pdf"))]));
        view.UpdateLayout();
        var first = files.Items[600];
        files.ScrollIntoView(first, ScrollIntoViewAlignment.Leading);
        view.UpdateLayout();
        string top = Name(files.ContainerFromItem(first));
        Change(course => { foreach (int i in Enumerable.Range(0, 240)) course["files"]!.AsArray().Add(Numbered(course, $"a{i}", $"0000 {i}.pdf")); });
        view.UpdateLayout();
        int now = ((ItemsWrapGrid)files.ItemsPanelRoot).FirstVisibleIndex;
        Expect(Name(files.ContainerFromIndex(now)) == top, $"240 files more keep the place of the icons («{top}», then «{Name(files.ContainerFromIndex(now))}»)");
        int made = Below(files).OfType<ListViewItem>().Count();
        Expect(files.Items.Count == 1240 && made < 150, $"of 1240 icons only those on screen are made, not {made}");

        files.Go("file f600", focus: false);
        foreach (var layout in new[] { CourseFileLayout.List, CourseFileLayout.Icons, CourseFileLayout.List })
        {
            files.ScrollIntoView(files.Items[0]); // away from the selected file
            view.UpdateLayout();
            session.ShowFilesAs(layout, Shown("f600"));
            view.UpdateLayout();
            await Later();
            view.UpdateLayout();
            double? y = files.ContainerFromItem(files.SelectedItem) is ListViewItem chosen ? chosen.TransformToVisual(files).TransformPoint(new(0, 0)).Y : null;
            Expect(y >= 0 && y < files.ActualHeight - 30, $"the selected file is in sight in the {layout} layout, not at {y?.ToString("0") ?? "no row"} of {files.ActualHeight:0}");
        }
        context.Folders = folders;

        async Task Press(FrameworkElement control, string left)
        {
            ((Control)control).Focus(FocusState.Keyboard);
            ((IInvokeProvider)FrameworkElementAutomationPeer.CreatePeerForElement(control).GetPattern(PatternInterface.Invoke)).Invoke();
            await Later();
            await Later();
            Expect(Focused() is ListViewItem on && Name(on).StartsWith(left, StringComparison.Ordinal) && ReferenceEquals(files.SelectedItem, files.ItemFromContainer(on)), $"the way up leaves the keyboard on «{left}», not on {(Focused() is DependencyObject other ? Name(other) : "nothing")}");
        }

        // As Windows sends it to our own window: no key goes to the rest of the desktop.
        async Task Arrow(TextBox field, VirtualKey key)
        {
            await Keyboard.PressAsync(view, key);
            await Later();
            Expect(ReferenceEquals(Focused(), field), $"{key} at the end of a name stays in the field, not on {(Focused() is DependencyObject other ? Name(other) : "nothing")}");
        }

        static JsonNode Numbered(JsonNode course, string id, string name)
        {
            var file = course["files"]![0]!.DeepClone();
            (file["id"], file["name"], file["folder"], file["path"]) = (id, name, "", name);
            return file;
        }
    }

    /// <summary>The columns: what opens beside what, and the keys. A real arrow goes through the list first.</summary>
    private async Task ColumnsAsync()
    {
        var (sent, folders) = (new List<string>(), context.Folders);
        context.Folders = (name, _) => { sent.Add(name); return Status.Ok; };
        CourseList Column(int index) => (CourseList)Find($"course.materials.column[{index}]")!;
        int Columns() => Below(view).OfType<CourseList>().Count(list => AutomationProperties.GetAutomationId(list).StartsWith("course.materials.column[", StringComparison.Ordinal));
        string[] Selected() => [.. Enumerable.Range(0, Columns()).SelectMany(index => Column(index).Selected).OfType<CourseFileRow>().Select(row => row.Path)];
        string About() => Find("course.materials.info") is ScrollViewer { ActualWidth: > 0, Content: StackPanel about } ? about.Children.OfType<TextBlock>().First().Text : "";
        string Keys() => Focused() is ListViewItem row ? Name(row) : $"{Focused()}";
        async Task Arrow(VirtualKey key) { await Keyboard.PressAsync(view, key); await Later(); }

        session.ShowFilesAs(CourseFileLayout.Columns);
        await Later();
        Expect(Columns() == 1 && About().Length == 0 && Find("course.materials.list") is not CourseList { Visibility: Visibility.Visible }, $"the columns start from the course, not from {Columns()}");
        Column(0).Go("folder Esercitazioni", focus: true);
        await Later();
        Expect(Columns() == 2 && session.Shown!.Choices.FileFolder == "Esercitazioni", "a folder opens beside its column");
        Column(0).Go("folder Slide", focus: true);
        await Later();
        Expect(Columns() == 2 && Column(1).Items.Count == session.Shown!.Files.Count && session.Shown.Files[0].Path.StartsWith("Slide/", StringComparison.Ordinal), "another one takes its place");
        await Arrow(VirtualKey.Right);
        string first = session.Shown!.Files[0].Name, second = session.Shown.Files[1].Name;
        Expect(Selected() is [var one] && one == "Slide/" + first && Keys().StartsWith(first, StringComparison.Ordinal) && About() == first, $"Right goes into the folder and shows the file: {string.Join(", ", Selected())}; {Keys()}; {About()}");
        await Arrow(VirtualKey.Down);
        Expect(Selected() is [var two] && two == "Slide/" + second && About() == second, $"Down goes to the next file, not to {string.Join(", ", Selected())}");
        var scroll = (ScrollViewer)Find("course.materials.columns")!;
        // In a small window the column and the file do not fit together: the row with the keyboard stays in sight.
        double left = Column(1).TransformToVisual(scroll).TransformPoint(new(0, 0)).X;
        bool fits = Column(1).ActualWidth + ((FrameworkElement)Find("course.materials.info")!).ActualWidth <= scroll.ViewportWidth;
        Expect(fits ? Math.Abs(scroll.HorizontalOffset - scroll.ScrollableWidth) < 2 : left is >= 0 and <= 21, $"the end of the columns is in sight: at {scroll.HorizontalOffset:0} of {scroll.ScrollableWidth:0}");
        opened.Clear();
        Column(1).Enter(session.Shown.Files[1]);
        Expect(opened.Count == 1, "Enter opens the file");

        sent.Clear();
        Column(1).PressFocused(VirtualKey.F2);
        await Until(() => Focused() is TextBox);
        Expect(Focused() is TextBox, $"F2 opens the name in its row, not on {Focused()}");
        session.CancelRename();
        await Until(() => Focused() is ListViewItem);
        Expect(Keys().StartsWith(second, StringComparison.Ordinal), $"Esc leaves the keyboard on the file, not on {Keys()}");
        Column(1).PressFocused(VirtualKey.Delete);
        Expect(sent.SequenceEqual(["FileTrash"]), $"Canc trashes the selected file, not {string.Join(", ", sent)}");
        Change(course => course["files"]!.AsArray().Remove(course["files"]!.AsArray().First(file => (string)file!["name"]! == second)));
        await Later();
        sent.Clear();
        Column(1).PressFocused(VirtualKey.Delete);
        Expect(Selected().Length == 0 && About().Length == 0 && sent.Count == 0, "a file that a sync took away leaves nothing selected, and nothing beside");
        var slide = session.Shown!.Files.First(file => file.Id is not null);
        Expect(Below(view).OfType<CourseView>().Single().DropOn(slide, session.Shown.Columns[0].Files.First(row => row.Name == "Esercitazioni")) is { Key: "folder Esercitazioni" }, "a file can be dropped on a folder of the column before");

        Column(1).Go($"file {slide.Id}", focus: true);
        await Later();
        ((Button)Find("course.materials.info.preview")!).Focus(FocusState.Keyboard);
        Below(view).OfType<CourseView>().Single().Redraw();
        await Until(() => Focused() is Button);
        Expect(Focused() is Button { ActualWidth: > 0 } still2 && AutomationProperties.GetAutomationId(still2) == "course.materials.info.preview", $"the button beside the file keeps the keyboard when it is drawn again, not {Focused()}");
        Column(1).SelectedItem = null;
        Expect(About().Length == 0, "without a selection there is nothing beside the columns");
        Column(1).Go($"file {slide.Id}", focus: true);
        await Arrow(VirtualKey.Left);
        Expect(Selected() is ["Slide"] && Keys().StartsWith("Slide", StringComparison.Ordinal) && Columns() == 2 && About().Length == 0, $"Left goes back to the folder: {string.Join(", ", Selected())}; {Keys()}; {Columns()}");
        await Arrow(VirtualKey.Left);
        Expect(Selected().Length == 0 && Columns() == 1, "and at the course closes it");

        Column(0).Go("folder Slide", focus: true);
        await Arrow(VirtualKey.Right);
        Change(course => { foreach (var file in course["files"]!.AsArray().Where(file => (string)file!["folder"]! == "Slide").ToArray()) course["files"]!.AsArray().Remove(file); });
        await Later();
        Expect(Columns() == 1 && Focused() is DependencyObject still && Below(Column(0)).Contains(still), $"a folder that is gone closes its column and leaves the keyboard in the one before, not on {Keys()}");

        Change(course => course["files"] = new JsonArray([.. Enumerable.Range(0, 1000).Select(i => { var file = course["files"]![0]!.DeepClone(); (file["id"], file["name"], file["folder"], file["path"]) = ($"c{i}", $"{i:0000}.pdf", "Tanti", $"Tanti/{i:0000}.pdf"); return file; })]));
        session.ShowFileFolder("Tanti");
        view.UpdateLayout();
        int made = Below(Column(1)).OfType<ListViewItem>().Count();
        // After a click nothing moves until a second one can no longer come.
        const string deep = "Tanti/Uno/Due/Tre";
        Change(course =>
        {
            foreach (string folder in new[] { "Tanti/Uno", deep })
            {
                var file = course["files"]![0]!.DeepClone();
                (file["id"], file["folder"], file["path"]) = (folder, folder, $"{folder}/{file["name"]}");
                course["files"]!.AsArray().Add(file);
            }
        });
        var page = Below(view).OfType<CourseView>().Single();
        page.Width = 1600;
        ShowInWindow(scroll);
        session.ShowFileFolder(deep);
        await Until(() => scroll.HorizontalOffset > 200);
        double offset = scroll.HorizontalOffset;
        ((ListViewItem)Column(2).ContainerFromIndex(1)).Focus(FocusState.Pointer);
        Column(2).SelectedItem = null;
        Column(2).SelectedIndex = 1;
        await FramesAsync(3); // a scroll that no longer fits moves by itself in the next ones
        Expect(Columns() == 3 && offset > 200 && scroll.HorizontalOffset == offset, $"what was clicked stays under the pointer for a double click: at {scroll.HorizontalOffset:0}, it was at {offset:0} of {scroll.ScrollableWidth:0}, with {Columns()} columns in {scroll.ActualWidth:0}");
        (page.Width, view.Margin) = (double.NaN, default);
        Expect(Column(1).Items.Count == 1001 && made < 100, $"of a column of 1000 rows only those on screen are made, not {made}");
        context.Folders = folders;
    }

    /// <summary>The gallery, and the pictures of the files in every view.</summary>
    private async Task GalleryAsync(CourseList files)
    {
        string settings = context.Documents[(Model.Settings, 0)], full = context.Documents[Course];
        var (sent, folders) = (new List<string>(), context.Folders);
        context.Folders = (name, _) => { sent.Add(name); return Status.Ok; };
        var page = Below(view).OfType<CourseView>().Single();
        Grid Stage() => (Grid)Find("course.materials.stage")!;
        string Large() => Below(Stage()).OfType<TextBlock>().Select(text => text.Text).FirstOrDefault(text => text.Length > 4) ?? "";
        bool HasPicture(DependencyObject place) => Below(place).OfType<Border>().Any(part => part.Background is ImageBrush && part.ActualWidth > 20);
        async Task DrawnAsync()
        {
            view.UpdateLayout();
            for (int i = 0; i < 3; i++) await Later(); // the tiles are loaded a frame later
            await page.Pictures.Settled;
            view.UpdateLayout();
        }

        session.ShowFilesAs(CourseFileLayout.Gallery);
        session.ShowFileFolder("Slide");
        await Later();
        var rows = session.Shown!.Files;
        Expect(Large() == rows[0].Name && files.SelectedItem is null, $"the gallery shows the first file and selects none, not {Large()}");
        files.Go($"file {rows[0].Id}", focus: true);
        await Keyboard.PressAsync(view, VirtualKey.Right);
        await Later();
        Expect(Large() == rows[1].Name && files.Selected.OfType<CourseFileRow>().Single().Id == rows[1].Id, $"Right shows the next file, not {Large()}");
        files.PressFocused(VirtualKey.F2);
        await Until(() => Focused() is TextBox);
        Expect(Focused() is TextBox field && ReferenceEquals(field, Find("course.materials.rename")) && Below(Stage()).Contains(field), $"F2 opens the name under the file, not on {Focused()}");
        session.CancelRename();
        await Until(() => Focused() is ListViewItem);
        Expect(Focused() is ListViewItem tile && Name(tile).StartsWith(rows[1].Name, StringComparison.Ordinal), $"Esc gives the keyboard back to the strip, not to {Focused()}");
        files.PressFocused(VirtualKey.F2);
        await Until(() => Focused() is TextBox);
        page.Redraw();
        await Until(() => Focused() is TextBox { IsLoaded: true });
        Expect(Focused() is TextBox { IsLoaded: true }, $"a name that is drawn again keeps the keyboard, not {Focused()}");
        Change(course => course["files"]!.AsArray().Remove(course["files"]!.AsArray().First(file => (string)file!["id"]! == rows[1].Id)));
        await Until(() => Focused() is ListViewItem);
        sent.Clear();
        files.PressFocused(VirtualKey.Delete);
        Expect(files.SelectedItem is null && Focused() is ListViewItem && sent.Count == 0, $"a sync that takes the file away under its name selects no other: {files.SelectedIndex}, {Focused()}, {string.Join(", ", sent)}");
        context.Documents[Course] = full;
        session.Published(EngineEventKind.Courses);
        files.Go($"file {rows[0].Id}", focus: true);
        page.Rename(session.Shown!.Files[2]); // from the menu of a tile that is not selected
        await Until(() => Focused() is TextBox);
        Expect(Focused() is TextBox { Text: var typed } && typed == rows[2].Name, $"the menu renames its own file, not {Large()}");
        files.Go($"file {rows[0].Id}", focus: true);
        Expect(session.Shown!.Files.All(row => !row.IsRenaming), "another file ends the rename");
        Change(course => (course["files"], course["materials"]!["isLoaded"], course["materials"]!["problem"]) = (new JsonArray(), false, new JsonObject { ["kind"] = "failed", ["text"] = "Cartella non leggibile." }));
        view.UpdateLayout();
        var open = (Button)Find("course.materials.openFolder")!;
        ShowInWindow(open);
        Expect(VisualTreeHelper.FindElementsInHostCoordinates(open.TransformToVisual(null).TransformPoint(new(open.ActualWidth / 2, open.ActualHeight / 2)), view).FirstOrDefault() is DependencyObject top && (ReferenceEquals(top, open) || Below(open).Contains(top)), "the button that opens the folder takes the click");
        view.Margin = default;
        context.Documents[Course] = full;
        session.Published(EngineEventKind.Courses);
        context.Folders = folders;

        session.ShowFileFolder("");
        files.Go("folder Slide", focus: true);
        Expect(Large() == "Slide", $"a selected folder is shown large too, not {Large()}");
        files.Enter(session.Shown!.Files.First(row => row.Name == "Slide"));
        Expect(session.Shown!.Choices.FileFolder == "Slide" && files.SelectedItem is null, "Enter opens it");

        using (var samples = new PreviewSamples(context))
        {
            File.WriteAllText(samples.Path("Slide/Lecture 22 - Convolutional networks.pdf"), "not a PDF");
            File.SetAttributes(samples.Path("Slide/Lecture 16 - Adam.pdf"), FileAttributes.Offline); // as OneDrive leaves what it has not downloaded
            session.Published(EngineEventKind.Settings);
            page.Redraw();
            files.Go("file l15", focus: false);
            await DrawnAsync();
            Expect(HasPicture(Stage()) && HasPicture(files), "a PDF shows its first page, large and in the strip");
            Expect(!HasPicture(files.ContainerFromItem(files.Items[Row("l22")])) && !HasPicture(files.ContainerFromItem(files.Items[Row("l5")])), "a file that is damaged or not here keeps its glyph");
            Expect(!HasPicture(files.ContainerFromItem(files.Items[Row("l16")])), "a file that OneDrive would download is not read");
            int read = page.Pictures.Read;
            page.Redraw();
            await DrawnAsync();
            Expect(HasPicture(Stage()) && page.Pictures.Read == read, $"drawn again, no file is read again: {page.Pictures.Read - read}");
            session.ShowFilesAs(CourseFileLayout.Icons, rows.First(row => row.Id == "l15"));
            await DrawnAsync();
            Expect(HasPicture(files), "the icons have the pictures too");
            read = page.Pictures.Read;
            Change(course => course["files"]!.AsArray().First(file => (string)file!["id"]! == "l15")!["bytes"] = 7);
            await Until(() => page.Pictures.Read > read);
            await DrawnAsync();
            Expect(page.Pictures.Read == read + 1, $"a file that changed is read once more, not {page.Pictures.Read - read} times");
        } // deletes the files: none is held open

        // A file that never ends gives its turn to the others.
        int asked = 0;
        var stuck = new Thumbnails(_ => Task.CompletedTask, (_, _) => { asked++; return new TaskCompletionSource<BitmapImage?>().Task; }, TimeSpan.Zero);
        var tiles = new StackPanel();
        foreach (var row in rows.Take(3)) tiles.Children.Add(stuck.Of(row, @"C:\never read.pdf", new TextBlock(), 20, 1, new SolidColorBrush()));
        Stage().Children.Add(tiles);
        await Until(() => asked == 3);
        Expect(asked == 3, $"three files that never end are all tried, not {asked}");
        await stuck.Settled;

        context.Documents[(Model.Settings, 0)] = settings;
        session.Published(EngineEventKind.Settings);
        int Row(string id) => session.Shown!.Files.Select((row, at) => (row, at)).First(each => each.row.Id == id).at;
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

    /// <summary>The window of a CI runner is smaller than the page, and nothing scrolls or is hit outside it.</summary>
    private void ShowInWindow(FrameworkElement part)
    {
        view.UpdateLayout();
        var place = part.TransformToVisual(view).TransformPoint(new(0, 0));
        view.Margin = new Thickness(50 - place.X, 50 - place.Y, 0, 0);
        view.UpdateLayout();
    }

    /// <summary>Frames that are really drawn: a flyout is empty until one is, and turns of the queue alone can keep it waiting on a CI runner.</summary>
    private static async Task FramesAsync(int count)
    {
        for (; count > 0; count--)
        {
            var drawn = new TaskCompletionSource();
            EventHandler<object> next = (_, _) => drawn.TrySetResult();
            CompositionTarget.Rendering += next;
            await drawn.Task;
            CompositionTarget.Rendering -= next;
        }
    }

    /// <summary>What WinUI does some frames later, on a slow machine many. A check that follows says what is missing.</summary>
    private async Task Until(Func<bool> holds)
    {
        long started = Stopwatch.GetTimestamp();
        while (!holds() && Stopwatch.GetElapsedTime(started).TotalSeconds < 5)
        {
            await FramesAsync(1);
            view.UpdateLayout();
        }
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

    private void Report()
    {
        if (_failures.Count > 0) throw new InvalidOperationException("The page of a course does not do this:\n" + string.Join('\n', _failures));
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
