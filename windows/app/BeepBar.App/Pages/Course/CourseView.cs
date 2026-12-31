using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

/// <summary>The page of a course (#482): the cover, the lessons by week and the files of its folder.</summary>
internal sealed partial class CourseView : UserControl
{
    private const double Gap = 12, CoverHeight = 148, HeaderHeight = 54, LessonHeight = 48, FileHeight = 36, ExcludedHeight = 48, BarHeight = 36, TimeWidth = 94, SizeWidth = 74;
    /// <summary>Below it the panes are one under the other and the page scrolls.</summary>
    private const double SideBySide = 720;
    /// <summary>Below it a pane would show less than two rows.</summary>
    private const double Shortest = 260;
    /// <summary>The height of a pane when they are one under the other. It has to have one, or its list would make every row.</summary>
    private const double Stacked = 440;

    /// <summary>The title over the excluded files.</summary>
    private sealed record Excluded(string Title, string Note);

    private sealed class Pane
    {
        public readonly TextBlock Title = new(), Note = new();
        public readonly Grid Grid = new() { RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto } } };
        /// <summary>Over the list: why it is empty, or that it is loading.</summary>
        public readonly ContentControl State = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        public readonly Border Root;

        public Pane(string id, string title, FrameworkElement filter, CourseList list)
        {
            Title.Style = (Style)Application.Current.Resources["BbSubtitleTextStyle"];
            Note.Style = (Style)Application.Current.Resources["BbCaptionTextStyle"];
            (Title.Text, Note.TextTrimming) = (title, TextTrimming.CharacterEllipsis);
            AutomationProperties.SetHeadingLevel(Title, AutomationHeadingLevel.Level2);
            var header = Look.Row(10, Title, Note, filter);
            (header.MinHeight, header.Padding) = (HeaderHeight, new Thickness(Look.PaneInset, 0, Look.PaneInset, 0));
            Grid.Children.Add(header);
            Add(list, 2);
            Add(State, 2);
            Canvas.SetZIndex(State, 1); // over every view of the files: it can have a button
            Root = new Border { Child = Grid, CornerRadius = Look.Radius, BorderThickness = new Thickness(1) };
            AutomationProperties.SetAutomationId(Root, id);
            AutomationProperties.SetAutomationId(header, id + ".header");
        }

        public void Add(FrameworkElement part, int row)
        {
            Grid.SetRow(part, row);
            Grid.Children.Add(part);
        }

        public void Color(Look look)
        {
            look.Frame(Root, look.Pane);
            (Title.Foreground, Note.Foreground) = (look.Brush("Label"), look.Brush("Secondary"));
        }
    }

    /// <summary>For the text size of Windows: one for every page, so it outlives each of them.</summary>
    private static readonly UISettings TextSettings = new();

    private readonly CourseSession _session;
    private readonly Func<string, string> _text;
    private readonly Border _cover = new() { CornerRadius = Look.Radius };
    private readonly long _id;
    /// <summary>The Moodle picture of the course under its shade, which keeps the title readable.</summary>
    private readonly Border _picture = new() { CornerRadius = Look.Radius, IsHitTestVisible = false, Visibility = Visibility.Collapsed };
    private readonly InfoBar _problem = new() { Severity = InfoBarSeverity.Warning, IsClosable = true, Margin = new Thickness(0, Gap, 0, 0) };
    private readonly SelectorBar _lessonFilter, _fileFilter;
    private readonly CourseList _lessonList, _fileList;
    private readonly Pane _lessons, _files;
    private readonly Border _columns = new() { BorderThickness = new Thickness(0, 1, 0, 1) }, _footer = new() { BorderThickness = new Thickness(0, 1, 0, 0) };
    /// <summary>The lines about the excluded files scroll past the second: the list keeps its place, also in a short window.</summary>
    private readonly ScrollViewer _updates = new() { Content = new StackPanel(), Visibility = Visibility.Collapsed };
    private readonly Grid _split = new() { ColumnSpacing = Look.PaneGap, RowSpacing = Look.PaneGap, Margin = new Thickness(0, Look.PaneGap, 0, 0) };
    private readonly Grid _page = new() { Margin = new Thickness(Look.PageInset, 12, Look.PageInset, Look.PageInset), RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto }, new() } };
    private readonly ScrollViewer _scroll;
    private Look _look;
    /// <summary>The user's text size, 1 to 2.25: what has a size of its own grows with it.</summary>
    private double _scale = 1;
    private long _hue;
    private CoursePage? _shown;
    private bool _opened, _filled;
    private CourseFileLayout Layout => _shown?.Choices.ShownLayout ?? CourseFileLayout.List;

    /// <param name="add">Asks for the link of a lesson to add.</param>
    public CourseView(CourseSession session, long course, Func<string, string> text, Action add)
    {
        (_session, _text, _look) = (session, text, Look.Of(this));
        _lessonFilter = Filter("course.lessons.filter", "lessons_fd7e5a", (LessonFilter.ToDo, "to_do_a08145"), (LessonFilter.All, "all_cdafc0"));
        _fileFilter = Filter("course.materials.filter", "materials_c1d7e8", (FileFilter.All, "all_4a237e"), (FileFilter.New, "new_8a5281"), (FileFilter.Mine, "yours_11edd9"));
        _lessonFilter.SelectionChanged += (bar, _) => { if (bar.SelectedItem?.Tag is LessonFilter filter && filter != _shown?.Choices.Lessons) _session.Show(filter); };
        _fileFilter.SelectionChanged += (bar, _) => { if (bar.SelectedItem?.Tag is FileFilter filter && filter != _shown?.Choices.Files) _session.Show(filter); };

        _lessonList = new CourseList("course.lessons.list", text("lessons_fd7e5a"), row => Lesson((CourseLessonRow)row));
        _fileList = new CourseList("course.materials.list", text("materials_c1d7e8"), row => row is Excluded title ? Title(title.Title, title.Note)
            : Layout switch { CourseFileLayout.Icons => FileTile((CourseFileRow)row), CourseFileLayout.Gallery => StripTile((CourseFileRow)row), _ => File((CourseFileRow)row) }) { SelectionMode = ListViewSelectionMode.Single, Menu = Menu, KeysNeedSelection = true };
        // As in Explorer: a click selects a file, a double click or Enter opens it. A folder opens and closes with one click.
        _fileList.Clicked += row => { if (row is CourseFileRow { Id: null } folder && Layout == CourseFileLayout.List) _session.Fold(folder); };
        _fileList.DoubleClicked += row =>
        {
            if (row is not CourseFileRow file) return;
            if (Layout != CourseFileLayout.List)
            {
                if (file.Id is null) _session.ShowFileFolder(file.Path);
                else Preview(file);
            }
            else if (file.Id is not null) _session.OpenFile(file);
        };
        _fileList.Entered += row =>
        {
            if (row is CourseFileRow { Id: null } folder)
            {
                if (Layout != CourseFileLayout.List) _session.ShowFileFolder(folder.Path);
                else _session.Fold(folder);
            }
            else if (row is CourseFileRow file) _session.OpenFile(file);
        };

        _lessons = new Pane("course.lessons", text("lessons_fd7e5a"), Look.Line(8, _lessonFilter, SetUpLessons(add)), _lessonList);
        _lessons.Add(_lessonBars, 1);
        _lessons.Add(_selection, 3);
        _files = new Pane("course.materials", text("materials_c1d7e8"), Look.Line(8, MaterialLayoutPicker(), _fileFilter), _fileList);
        _files.Add(_columns, 1);
        _files.Add(new StackPanel { Children = { _updates, _footer } }, 3);
        _files.Add(_stage, 2);
        _files.Add(_columnScroll, 2);
        _split.Children.Add(_lessons.Root);
        _split.Children.Add(_files.Root);
        foreach (var part in new FrameworkElement[] { _cover, _problem, _split })
        {
            Grid.SetRow(part, _page.Children.Count);
            _page.Children.Add(part);
        }
        AutomationProperties.SetAutomationId(_page, "course");
        AutomationProperties.SetAutomationId(_cover, "course.cover");
        AutomationProperties.SetAutomationId(_picture, "course.cover.picture");
        AutomationProperties.SetAccessibilityView(_picture, AccessibilityView.Raw);
        AutomationProperties.SetAutomationId(_split, "course.split");
        AutomationProperties.SetAutomationId(_footer, "course.materials.footer");
        AutomationProperties.SetAutomationId(_updates, "course.materials.excludedUpdates");
        AutomationProperties.SetAutomationId(_problem, "course.problem");
        _scroll = new ScrollViewer { Content = _page, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        _toast = new Toast("course.toast", _materialLayout!, session.HideToast);
        Content = new Grid { Children = { _scroll, _toast } };
        SetUpFiles();
        SetUpViews();

        foreach (var part in new FrameworkElement[] { _scroll, _cover, _problem }) part.SizeChanged += (_, _) => Arrange();
        Look.Follow(this, () => { if (_opened) Draw(_shown, redraw: true); });
        // Only while the page is in the window: the settings would keep it. An Unloaded can come after the next Loaded.
        Loaded += (_, _) =>
        {
            TextSettings.TextScaleFactorChanged -= TextSizeChanged;
            TextSettings.TextScaleFactorChanged += TextSizeChanged;
            FollowTextSize();
        };
        Unloaded += (_, _) => { if (!IsLoaded) TextSettings.TextScaleFactorChanged -= TextSizeChanged; };
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) =>
        {
            if (_opened) return;
            _opened = true;
            session.Open(course, page => Draw(page, redraw: _shown is null));
        };
        _id = course;
        SetUpPicture(course);
    }

    /// <summary>Comes on another thread.</summary>
    private void TextSizeChanged(UISettings settings, object args) => DispatcherQueue.TryEnqueue(FollowTextSize);

    /// <summary>What has a size of its own, and the cut names, are made for one text size.</summary>
    private void FollowTextSize()
    {
        if (_shown is not null && _scale != TextSettings.TextScaleFactor) Draw(_shown, redraw: true);
    }

    // ----- Where the panes are -----

    private void Arrange()
    {
        if (_shown is not { } shown || _scroll.ActualWidth == 0) return;
        bool wide = _scroll.ActualWidth >= SideBySide, both = shown.ShowsLessons;
        var (columns, rows) = (_split.ColumnDefinitions, _split.RowDefinitions);
        columns.Clear();
        rows.Clear();
        _lessons.Root.Visibility = both ? Visibility.Visible : Visibility.Collapsed;
        for (int i = 0; i < (wide && both ? 2 : 1); i++) columns.Add(new ColumnDefinition());
        for (int i = 0; i < (!wide && both ? 2 : 1); i++) rows.Add(new RowDefinition { Height = wide ? new GridLength(1, GridUnitType.Star) : new GridLength(Stacked * _scale) });
        Grid.SetColumn(_files.Root, wide && both ? 1 : 0);
        Grid.SetRow(_files.Root, !wide && both ? 1 : 0);
        // As tall as the window, so that each list scrolls by itself.
        _split.MinHeight = wide ? Shortest * _scale : 0;
        _page.Height = double.NaN;
        _page.MinHeight = 0;
        if (!wide) return;
        double least = Math.Max(_cover.MinHeight, _cover.ActualHeight) + _problem.ActualHeight + Shortest * _scale + 2 * Gap;
        _page.Height = Math.Max(least, _scroll.ActualHeight - _page.Margin.Top - _page.Margin.Bottom);
    }

    // ----- Drawing. A part that says the same stays as it is. -----

    private void Draw(CoursePage? page, bool redraw)
    {
        var before = _shown;
        _shown = page;
        // The shell leaves the page of a course that is gone.
        _page.Visibility = page is null ? Visibility.Collapsed : Visibility.Visible;
        if (page is null) return;
        redraw |= before is null;
        if (redraw)
        {
            _look = Look.Of(this);
            _scale = TextSettings.TextScaleFactor;
            _lessons.Color(_look);
            _files.Color(_look);
            _look.Color(_lessonFilter);
            _look.Color(_fileFilter);
            _columns.Background = _footer.Background = _look.Brush("Fill");
            _columns.BorderBrush = _footer.BorderBrush = _look.Brush("Hairline");
        }
        _hue = page.Cover.Hue;
        _fileList.DropFill = _look.IsContrast ? _look.Brush("LayerSolid") : new SolidColorBrush(_look.Course(_hue).Color) { Opacity = .18 };
        _fileList.DropLine = _look.Course(_hue);
        var kept = SelectedFile;
        if (redraw || before!.Cover != page.Cover) DrawCover(page);
        (_problem.IsOpen, _problem.Message) = (page.Problem is not null, page.Problem ?? "");
        _problem.Visibility = page.Problem is null ? Visibility.Collapsed : Visibility.Visible;

        _lessons.Note.Text = page.LessonsNote;
        DrawLessonBars(page);
        _files.Note.Text = page.FilesNote;
        Select(_lessonFilter, page.Choices.Lessons);
        Select(_fileFilter, page.Choices.Files);
        bool fileLayoutChanged = before?.Choices.ShownLayout != page.Choices.ShownLayout;
        bool folderChanged = before?.Choices.FileFolder != page.Choices.FileFolder;
        if (fileLayoutChanged)
        {
            ShowMaterialLayout(Layout);
            PlaceFiles();
        }
        _fileList.Use(Layout switch { CourseFileLayout.Icons => CourseList.Shape.Tiles, CourseFileLayout.Gallery => CourseList.Shape.Strip, _ => CourseList.Shape.Rows }, _scale);
        // Another view opens on the folder of the selected file. The file stays selected where it has a row: in the list it has none inside a closed folder, as on the Mac.
        if (folderChanged && !fileLayoutChanged) _fileList.SelectedItem = null;
        if (_filled)
        {
            if (redraw || !before!.Lessons.Equals(page.Lessons)) _lessonList.Show(LessonRows(page), redraw, _session.IsActive);
            DrawSelection(redraw);
            if (redraw || fileLayoutChanged || folderChanged || !before!.Files.Equals(page.Files) || !before.Excluded.Equals(page.Excluded) || !before.Columns.Equals(page.Columns))
                DrawFiles(page, redraw || fileLayoutChanged, _session.IsActive);
            if (fileLayoutChanged && kept is not null && SelectedFile is null) Keep(kept);
            if (fileLayoutChanged && _fileList.SelectedItem is { } selected)
            {
                // Without a layout the list still has the panel of the other view, and the scroll is lost with it.
                _fileList.UpdateLayout();
                _fileList.ScrollIntoView(selected);
            }
        }
        // The rows take as long as the rest of the page: the click shows the page first (B6, #440) and they follow.
        else if (before is null) DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Fill);
        if (redraw || before!.LessonsLoading != page.LessonsLoading || before.LessonsEmpty != page.LessonsEmpty || before.NeedsSignIn != page.NeedsSignIn)
            _lessons.State.Content = page.LessonsLoading ? Skeleton(LessonHeight) : page.LessonsEmpty is { } empty ? Empty(empty.Title, empty.Sentence, page.NeedsSignIn ? ("sign_in_with_polimi_569c1c", "course.lessons.signIn", _session.SignIn) : null) : null;
        if (redraw || before!.FilesLoading != page.FilesLoading || before.FilesEmpty != page.FilesEmpty || before.Excluded.Count != page.Excluded.Count)
            _files.State.Content = page.FilesLoading ? Skeleton(FileHeight) : page.FilesEmpty is { } none && page.Excluded.Count == 0 ? Empty(none, null, page.OffersFolder ? ("open_folder_b4b8f7", "course.materials.openFolder", _session.OpenFolder) : null) : null;
        // Without content it would still be over the list and take its clicks.
        foreach (var pane in new[] { _lessons, _files }) pane.State.Visibility = pane.State.Content is null ? Visibility.Collapsed : Visibility.Visible;
        if (redraw || before!.Toast != page.Toast) DrawToast(page.Toast, before?.Toast?.Text != page.Toast?.Text);
        if (redraw || fileLayoutChanged || folderChanged || before!.Choices.Sort != page.Choices.Sort || before.Choices.Descending != page.Choices.Descending)
        {
            if (Layout != CourseFileLayout.List) DrawIconToolbar(page.Choices, redraw || fileLayoutChanged);
            else DrawColumns(page.Choices);
        }
        if (redraw || before!.Footer != page.Footer || before.ExcludedLink != page.ExcludedLink || before.Choices.Excluded != page.Choices.Excluded) DrawFooter(page);
        if (redraw || !before!.ExcludedUpdates.Equals(page.ExcludedUpdates)) DrawExcludedUpdates(page);
        Arrange();
        _preview?.Refresh();
    }

    private void Fill()
    {
        if (_filled || _shown is not { } page) return;
        _filled = true;
        _lessonList.Show(LessonRows(page), redraw: false, keepFocus: false);
        DrawFiles(page, redraw: false, keepFocus: false);
    }

    private void SetUpPicture(long course)
    {
        if (CourseArtwork.Photos is not { } photos) return;
        CoursePicture? shown = null;
        bool listens = false;
        Loaded += (_, _) =>
        {
            if (!listens) photos.Changed += Changed;
            listens = true;
            Show(photos.Of(course));
        };
        Unloaded += (_, _) =>
        {
            if (IsLoaded) return;
            photos.Changed -= Changed;
            listens = false;
        };

        void Changed(long id, CoursePicture? picture)
        {
            if (id == course) Show(photos.Of(course));
        }

        void Show(CoursePicture? picture)
        {
            if (picture == shown) return;
            shown = picture;
            _picture.Visibility = picture is null ? Visibility.Collapsed : Visibility.Visible;
            _picture.Background = picture is null ? null : new ImageBrush { ImageSource = CourseArtwork.Bitmap(picture), Stretch = Stretch.UniformToFill };
            _picture.Child ??= new Border { CornerRadius = Look.Radius, Background = Shade() };
        }

        static Brush Shade()
        {
            return Look.Gradient(new(0, 0), new(1, 0), (0, Dark(.86)), (.55, Dark(.55)), (1, Dark(.1)));
            static Windows.UI.Color Dark(double opacity) => Windows.UI.Color.FromArgb((byte)Math.Round(255 * opacity), 10, 8, 30); // win.css .cover::after, the same in all palettes
        }
    }

    private void DrawCover(CoursePage page)
    {
        var cover = page.Cover;
        var white = _look.OnFill;
        var title = White(_look.Text(cover.Title, "HeroTitle"));
        AutomationProperties.SetAutomationId(title, "course.cover.title");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        ToolTipService.SetToolTip(title, cover.Title);
        var meta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Margin = new Thickness(0, 4, 0, 0) };
        AutomationProperties.SetAutomationId(meta, "course.cover.meta");
        if (cover is { Status: { } status, StatusText: { } said }) meta.Children.Add(Look.Line(5, Look.Dot(8, _look.IsContrast ? white : _look.Brush(status switch
        {
            CourseCountsStatus.Behind => "Bad", CourseCountsStatus.ABitBehind => "Warn", _ => "Ok",
        })), White(_look.Text(said, "CaptionStrong"))));
        foreach (string part in cover.Meta) meta.Children.Add(White(_look.Text(part, "Caption")));
        var words = new StackPanel { Children = { title, meta } };
        _look.Plate(words);

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = Gap };
        if (cover.Play is { } play)
        {
            var ink = _look.OnWhite; // dark in both themes, as on the boards
            var label = _look.Text(play, "BodyStrong");
            label.Foreground = ink;
            var button = Look.Filled(Look.Line(8, Look.Dot(24, _look.CourseFill(cover.Hue), Look.Icon("\uF5B0", 9, white)), label), play, "course.cover.button[0]", white, _session.PlayNext);
            (button.Height, button.Padding, button.MaxWidth) = (36 * _scale, new Thickness(8, 0, 14, 0), 320);
            ToolTipService.SetToolTip(button, play);
            buttons.Children.Add(button);
        }
        if (cover.Mark is { } mark)
        {
            Func<PointerSpot?> pressed = null!;
            var button = Look.Filled(Look.Line(8, Look.Check(11, white), White(_look.Text(_text("in_class_ebe6a9"), "BodyStrong"))), mark, "course.cover.button[1]",
                _look.IsContrast ? _look.Brush("Label") : new SolidColorBrush(white.Color) { Opacity = .18 }, () => _session.Attend(pressed()));
            pressed = PointerPresses.Of(button);
            (button.Height, button.Padding) = (36 * _scale, new Thickness(14, 0, 14, 0));
            (button.BorderBrush, button.BorderThickness) = (_look.IsContrast ? white : new SolidColorBrush(white.Color) { Opacity = .35 }, new Thickness(1));
            ToolTipService.SetToolTip(button, mark);
            buttons.Children.Add(button);
        }
        var row = Look.Row(Gap, null, words, buttons);
        (words.VerticalAlignment, buttons.VerticalAlignment, row.VerticalAlignment) = (VerticalAlignment.Bottom, VerticalAlignment.Bottom, VerticalAlignment.Bottom);
        // In a small window the buttons go under the title.
        row.SizeChanged += (_, e) =>
        {
            bool narrow = e.NewSize.Width < 620;
            if (narrow == (Grid.GetRow(buttons) == 1)) return;
            row.RowDefinitions.Clear();
            row.RowSpacing = narrow ? Gap : 0;
            if (narrow) for (int i = 0; i < 2; i++) row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Grid.SetRow(buttons, narrow ? 1 : 0);
            Grid.SetColumn(buttons, narrow ? 0 : 1);
        };
        row.Margin = new Thickness(24, 16, 24, 20);
        ((Grid?)_cover.Child)?.Children.Clear();
        // The Mac's shade (`coverShade`): the title stays readable on any picture and course colour.
        var night = Look.CoverShade;
        var shade = new Border { Background = Look.Gradient(new(0, 0), new(1, 0), (0, Look.Fade(night, .86)), (.55, Look.Fade(night, .55)), (1, Look.Fade(night, .1))), CornerRadius = Look.Radius, IsHitTestVisible = false };
        // Over the picture, which covers the whole of the cover.
        var edge = new Border { BorderBrush = new SolidColorBrush(Look.Fade(white.Color, .14)), BorderThickness = new Thickness(1), CornerRadius = Look.Radius, IsHitTestVisible = false };
        // The drawing of the course's tile, until there is a photo over it.
        var drawing = new Grid { CornerRadius = Look.Radius, IsHitTestVisible = false, Children = { new CoverPicture(_look, _id, cover.ShortName, cover.Hue) } };
        Look.Lift(_cover);
        (_cover.Child, _cover.Background, _cover.MinHeight) = (new Grid { Children = { drawing, _picture, shade, edge, row } }, _look.Cover(cover.Hue), CoverHeight);

        TextBlock White(TextBlock text)
        {
            text.Foreground = white;
            return text;
        }
    }

    private void DrawColumns(CourseChoices choices)
    {
        var grid = Columns(Column("name_aa7f99", FileSort.Name, HorizontalAlignment.Left), Column("modified_e62fac", FileSort.Date, HorizontalAlignment.Right), Column("size_378b8a", FileSort.Size, HorizontalAlignment.Right));
        (grid.Margin, grid.MinHeight) = (new Thickness(13, 0, 9, 0), BarHeight - 2);
        Replace(_columns, grid);

        Button Column(string key, FileSort sort, HorizontalAlignment side)
        {
            bool sorts = choices.Sort == sort;
            var button = _look.Plain(Look.Line(6, _look.Text(_text(key), "CaptionStrong", "Secondary"), sorts ? Look.Icon(choices.Descending ? "\uE70E" : "\uE70D", 9, _look.Brush("Secondary")) : null),
                _text(key), $"course.materials.sort[{(int)sort}]", () => _session.Sort(sort));
            (button.Padding, button.HorizontalAlignment, button.MinHeight) = (new Thickness(6, 4, 6, 4), side, 28);
            button.Margin = side == HorizontalAlignment.Left ? new Thickness(0) : new Thickness(0, 0, -6, 0);
            if (sorts) AutomationProperties.SetItemStatus(button, _text(choices.Descending ? "CourseSortedDescending" : "CourseSortedAscending"));
            return button;
        }
    }

    private void DrawFooter(CoursePage page)
    {
        var text = _look.Text(page.Footer, "Caption", "Secondary");
        Button? link = null;
        if (page.ExcludedLink is { } excluded)
        {
            string says = page.Choices.Excluded ? _text("hide_excluded_64c996") : excluded;
            var label = _look.Text(says, "CaptionStrong");
            label.Foreground = _look.Brush("NewInk");
            link = _look.Plain(label, says, "course.materials.excluded", _session.ToggleExcluded);
            (link.Padding, link.Margin) = (new Thickness(6, 4, 6, 4), new Thickness(0, 0, -6, 0));
        }
        var row = Look.Row(Gap, null, text, link);
        (row.MinHeight, row.Padding) = (BarHeight - 1, new Thickness(Look.PaneInset, 0, Look.PaneInset, 0));
        Replace(_footer, row);
    }

    private void DrawExcludedUpdates(CoursePage page)
    {
        var lines = (StackPanel)_updates.Content;
        lines.Children.Clear();
        _updates.Visibility = page.ExcludedUpdates.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        // Without the keyboard on it the lines below could not be reached.
        (_updates.MaxHeight, _updates.IsTabStop) = (2 * BarHeight * _scale, page.ExcludedUpdates.Count > 1);
        AutomationProperties.SetName(_updates, string.Join('\n', page.ExcludedUpdates));
        foreach (string line in page.ExcludedUpdates)
        {
            var text = _look.Text(line, "Caption", "Secondary");
            text.TextWrapping = TextWrapping.Wrap;
            lines.Children.Add(new Border
            {
                Child = text, MinHeight = BarHeight, Padding = new Thickness(Look.PaneInset, 6, Look.PaneInset, 6),
                Background = _footer.Background, BorderBrush = _footer.BorderBrush, BorderThickness = _footer.BorderThickness,
            });
        }
    }

    /// <summary>The button that made the change is drawn again too: the keyboard stays on it.</summary>
    private void Replace(Border place, Panel content)
    {
        var focused = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as Button;
        string? id = focused is not null && ReferenceEquals(VisualTreeHelper.GetParent(focused), place.Child) ? AutomationProperties.GetAutomationId(focused) : null;
        var state = focused?.FocusState ?? FocusState.Unfocused;
        place.Child = content;
        if (id is null || !_session.IsActive) return;
        UpdateLayout();
        content.Children.OfType<Button>().FirstOrDefault(button => AutomationProperties.GetAutomationId(button) == id)?.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);
    }

    // ----- Rows -----

    private List<CourseList.Row> LessonRows(CoursePage page)
    {
        var rows = new List<CourseList.Row>(page.Lessons.Count);
        int weeks = 0;
        foreach (var row in page.Lessons)
        {
            string name = Said(row.Title, row.IsDone ? _text("done_e41fd4") : null, row.InWatchlist ? _text("in_watchlist_7f5322") : null, row.Detail, row.Amount);
            rows.Add(row.Id is { } id ? new($"lesson {id}", $"course.lessons.row[{rows.Count - weeks}]", row, name) : new($"week {row.Title}", $"course.lessons.group[{weeks++}]", row, name, IsTitle: true));
        }
        return rows;
    }

    private List<CourseList.Row> FileRows(CoursePage page)
    {
        var rows = new List<CourseList.Row>(page.Files.Count + page.Excluded.Count + 1);
        if (Layout == CourseFileLayout.Columns) return rows; // each column has its own
        foreach (var row in page.Files) Add(row);
        if (page.Excluded.Count == 0) return rows;
        var title = new Excluded(_text("excluded_6da3b0"), _text("no_longer_downloaded_31a62d"));
        rows.Add(new("excluded", "course.materials.excluded.title", title, Said(title.Title, title.Note), IsTitle: true));
        foreach (var row in page.Excluded) Add(row);
        return rows;

        void Add(CourseFileRow row) => rows.Add(FileRow(row, $"course.materials.row[{rows.Count}]"));
    }

    private CourseList.Row FileRow(CourseFileRow row, string automationId) => new(row.Id is { } id ? $"file {id}" : $"folder {row.Path}", automationId, row,
        Said(row.Name, row.Id is not null ? "" : _text(row.IsOpen ? "CourseFolderOpen" : "CourseFolderClosed"), row.Badge, row.Note, row.Detail, row.Time, row.Size));

    private FrameworkElement Lesson(CourseLessonRow lesson)
    {
        if (lesson.Id is null) return Title(lesson.Title, lesson.Amount);
        var box = LessonCheck.Of(lesson.Title, lesson.IsDone, lesson.HasCheckbox, lesson.CanCheck, "course.lessons.check", _text, _ => _session.Tick(lesson));
        Grid? track = null;
        if (lesson.Progress is { } share)
        {
            track = _look.Track(share, _look.Course(_hue), 4);
            (track.Width, track.VerticalAlignment) = (44, VerticalAlignment.Center);
            AutomationProperties.SetAutomationId(track, "course.lessons.progress"); // the tour points at it
        }
        var row = Look.Row(Gap, box, new StackPanel { Children = { _look.Text(lesson.Title, "BodyStrong", lesson.IsDone ? "Secondary" : "Label"), _look.Text(lesson.Detail, "Caption", "Secondary") } },
            Look.Line(Gap, track, lesson.InWatchlist ? ShellIcons.Bookmark(14, _look.Brush("Secondary"), isFilled: true) : null, lesson.Amount.Length > 0 ? _look.Text(lesson.Amount, "Caption", "Secondary") : null));
        (row.MinHeight, row.Padding) = (LessonHeight + 2, new Thickness(4, 0, 10, 0));
        ToolTipService.SetToolTip(row, lesson.Title);
        return row;
    }

    private FrameworkElement File(CourseFileRow file)
    {
        bool folder = file.Id is null, away = file.IsAway;
        FrameworkElement icon = folder
            ? Look.Line(8, Look.Icon(file.IsOpen ? "\uE70D" : "\uE76C", 9, _look.Brush("Secondary")), FileIcon.Folder(_look, _hue))
            : FileIcon.Of(_look, file.Name, file.IconKey);
        var fresh = file.State == CourseMaterialState.New;
        FrameworkElement said = file.IsRenaming ? Field(file) : _look.Text(file.Name, fresh ? "BodyStrong" : "Body", away ? "Secondary" : "Label");
        if (file.Detail.Length > 0) said = new StackPanel { Children = { said, _look.Text(file.Detail, "Caption", "Secondary") } };
        var marks = file.IsRenaming ? null : Look.Line(6, file.Badge.Length > 0 ? _look.Pill(file.Badge, _look.Brush(fresh ? "NewBackground" : "Fill2"), fresh ? _look.NewInk : _look.Brush("Secondary")) : null,
            file.Note.Length > 0 ? _look.Pill(file.Note, _look.Brush("NewBackground"), _look.NewInk) : null);
        var name = Look.Row(10, icon, said, marks);
        // In a small window the name comes first: the badge stays in the tooltip and in what a screen reader says.
        if (marks is { Children.Count: > 0 }) name.SizeChanged += (_, e) => marks.Visibility = e.NewSize.Width < (fresh ? 170 : 220) * _scale ? Visibility.Collapsed : Visibility.Visible;
        name.Margin = new Thickness((folder ? 10 : 14) + 20 * file.Depth, 0, 0, 0);
        var cells = away ? [name] : new FrameworkElement[] { name, Right(file.Time), Right(file.Size) };
        var row = Columns(cells);
        row.MinHeight = away ? ExcludedHeight : FileHeight + 2;
        if (away)
        {
            string again = _text("download_again_480ba9");
            var button = _look.Raised(_look.Text(again, "Caption"), $"{again}: {file.Name}", "course.materials.again", () => _session.DownloadAgain(file));
            (button.Padding, button.HorizontalAlignment, button.VerticalAlignment, button.MinHeight) = (new Thickness(9, 3, 9, 3), HorizontalAlignment.Right, VerticalAlignment.Center, 28);
            Grid.SetColumn(button, 1);
            Grid.SetColumnSpan(button, 2);
            row.Children.Add(button);
        }
        else if (!folder && !file.IsRenaming) AddButtons(row, file, cells[1..]);
        ToolTipService.SetToolTip(row, string.Join(" · ", new[] { file.Name, file.Badge, file.Note }.Where(part => part.Length > 0)));
        AutomationProperties.SetAutomationId(row, folder ? "course.materials.folder" : "course.materials.file"); // the tour points at them
        return row;

        TextBlock Right(string text)
        {
            var label = _look.Text(text, "Caption", "Secondary");
            label.HorizontalAlignment = HorizontalAlignment.Right;
            return label;
        }
    }

    private Grid Title(string title, string note)
    {
        var row = Look.Row(Gap, null, _look.Text(title, "CaptionStrong", "Secondary"), _look.Text(note, "Caption", "Secondary"));
        (row.MinHeight, row.Padding) = (33, new Thickness(10, 8, 10, 0));
        return row;
    }

    /// <summary>Name, date and size, in the same places on every row and in the titles above them.</summary>
    private Grid Columns(params FrameworkElement[] cells)
    {
        var grid = new Grid
        {
            Padding = new Thickness(0, 0, 10, 0),
            ColumnDefinitions = { new(), new() { Width = new GridLength(TimeWidth * _scale) }, new() { Width = new GridLength(SizeWidth * _scale) } },
        };
        for (int i = 0; i < cells.Length; i++)
        {
            Grid.SetColumn(cells[i], i);
            cells[i].VerticalAlignment = VerticalAlignment.Center;
            grid.Children.Add(cells[i]);
        }
        return grid;
    }

    // ----- Instead of rows -----

    private StackPanel Empty(string title, string? sentence, (string Text, string Id, Action Click)? action)
    {
        var heading = _look.Text(title, "BodyStrong");
        var words = new StackPanel { Spacing = 6, MaxWidth = 340, Padding = new Thickness(20), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Children = { heading } };
        (heading.TextWrapping, heading.TextAlignment) = (TextWrapping.Wrap, TextAlignment.Center);
        if (sentence is not null)
        {
            var text = _look.Text(sentence, "Caption", "Secondary");
            (text.TextWrapping, text.TextAlignment, text.TextTrimming) = (TextWrapping.Wrap, TextAlignment.Center, TextTrimming.None);
            words.Children.Add(text);
        }
        if (action is { } offered)
        {
            var button = new Button { Content = _text(offered.Text), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 0) };
            button.Click += (_, _) => offered.Click();
            AutomationProperties.SetAutomationId(button, offered.Id);
            words.Children.Add(button);
        }
        return words;
    }

    /// <summary>The shape of the rows that are on their way. It does not move: nothing runs while the user waits.</summary>
    private Grid Skeleton(double height)
    {
        double[] widths = [.67, .52, .62, .58, .71, .48, .63, .54];
        var rows = new Grid { Padding = new Thickness(Look.PaneInset, 4, Look.PaneInset, 0), VerticalAlignment = VerticalAlignment.Top };
        for (int i = 0; i < widths.Length; i++)
        {
            rows.RowDefinitions.Add(new RowDefinition { Height = new GridLength(height) });
            var bar = new Grid { ColumnDefinitions = { new() { Width = new GridLength(widths[i], GridUnitType.Star) }, new() { Width = new GridLength(1 - widths[i], GridUnitType.Star) } }, Children = { Bar(10) } };
            var row = Look.Row(Gap, Look.Dot(20, _look.Brush("Fill2")), bar, Bar(8, 50));
            row.Opacity = i % 3 == 0 ? 1 : .6;
            Grid.SetRow(row, i);
            rows.Children.Add(row);
        }
        AutomationProperties.SetName(rows, _text("loading_1a875c"));
        return rows;

        Border Bar(double thick, double width = double.NaN) => new() { Height = thick, Width = width, CornerRadius = new CornerRadius(thick / 2), Background = _look.Brush("Fill2"), VerticalAlignment = VerticalAlignment.Center };
    }

    // ----- Parts -----

    private SelectorBar Filter<T>(string id, string name, params (T Value, string Key)[] items) where T : struct, Enum
    {
        var bar = Look.Segments();
        foreach (var (value, key) in items) bar.Items.Add(Look.Segment(_text(key), value));
        AutomationProperties.SetAutomationId(bar, id);
        AutomationProperties.SetName(bar, _text(name));
        return bar;
    }

    private static void Select<T>(SelectorBar bar, T value) where T : struct, Enum
    {
        if (!Equals(bar.SelectedItem?.Tag, value)) bar.SelectedItem = bar.Items.First(item => Equals(item.Tag, value));
    }

    private static string Said(params string?[] parts) => string.Join(", ", parts.Where(part => !string.IsNullOrEmpty(part)));
}
