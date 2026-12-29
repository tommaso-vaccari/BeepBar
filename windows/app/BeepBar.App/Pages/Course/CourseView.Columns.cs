using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BeepBar.App;

/// <summary>The files by columns, one for each open folder, and in a gallery (#810).</summary>
internal sealed partial class CourseView
{
    private const double ColumnWidth = 232, InfoWidth = 288, NarrowInfo = 240, StripHeight = 80;

    private readonly Thumbnails _thumbnails = new();
    private readonly StackPanel _columnRow = new() { Orientation = Orientation.Horizontal };
    private readonly ScrollViewer _columnScroll = new()
    {
        HorizontalScrollMode = ScrollMode.Enabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, Visibility = Visibility.Collapsed,
    };
    /// <summary>The columns on screen. One list at most has a selection.</summary>
    private readonly List<(string Folder, CourseList List)> _folders = [];
    /// <summary>Beside the last column: the selected file.</summary>
    private readonly ScrollViewer _info = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Visibility = Visibility.Collapsed };
    /// <summary>Over the strip: the selected file, large.</summary>
    private readonly Grid _stage = new()
    {
        Padding = new Thickness(16, 14, 16, 10), RowSpacing = 6, Margin = new Thickness(0, 0, 0, StripHeight), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Visibility = Visibility.Collapsed,
        RowDefinitions = { new(), new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } },
    };
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _reveal;
    /// <summary>What <see cref="_info"/> or <see cref="_stage"/> shows.</summary>
    private CourseFileRow? _large;
    private bool _drawsFiles;

    /// <summary>For the checks.</summary>
    internal Thumbnails Pictures => _thumbnails;
    internal void Redraw() => Draw(_shown, redraw: true);

    /// <summary>The list in use has it: the others are empty.</summary>
    private CourseFileRow? Selected => _folders.Select(column => column.List).Append(_fileList).SelectMany(list => list.Selected).OfType<CourseFileRow>().FirstOrDefault();
    private CourseFileRow? SelectedFile => Selected is { Id: not null } file ? file : null;

    private CourseList ListOf(CourseFileRow file) => _folders.FirstOrDefault(column => column.Folder == CourseFiles.Folder(file.Path)).List ?? _fileList;

    private void SetUpViews()
    {
        _columnScroll.Content = _columnRow;
        _columnRow.Children.Add(_info);
        _columnScroll.SizeChanged += (_, _) => FitInfo();
        AutomationProperties.SetAutomationId(_columnScroll, "course.materials.columns");
        AutomationProperties.SetAutomationId(_info, "course.materials.info");
        AutomationProperties.SetAutomationId(_stage, "course.materials.stage");
        _fileList.SelectionChanged += (_, _) =>
        {
            if (_drawsFiles) return;
            // The field goes with the file that was shown.
            if (Layout == CourseFileLayout.Gallery && _shown!.Files.Any(row => row.IsRenaming && row.Id != SelectedFile?.Id)) _session.CancelRename();
            DrawLarge(redraw: false);
        };
        Unloaded += (_, _) =>
        {
            if (IsLoaded) return;
            StopWaiting();
            _thumbnails.Clear();
        };
        _stage.Tapped += (_, e) => { if (ReferenceEquals(e.OriginalSource, _stage)) _fileList.SelectedItem = null; };
    }

    /// <summary>Which of the views is in the pane.</summary>
    private void PlaceFiles()
    {
        bool gallery = Layout == CourseFileLayout.Gallery, columns = Layout == CourseFileLayout.Columns;
        (_fileList.Height, _fileList.VerticalAlignment) = gallery ? (StripHeight, VerticalAlignment.Bottom) : (double.NaN, VerticalAlignment.Stretch);
        _fileList.BorderThickness = new Thickness(0, gallery ? 1 : 0, 0, 0);
        _fileList.Visibility = columns ? Visibility.Collapsed : Visibility.Visible;
        _columnScroll.Visibility = columns ? Visibility.Visible : Visibility.Collapsed;
        _stage.Visibility = gallery ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The rows of the view in use. The lists of the others are emptied.</summary>
    private void DrawFiles(CoursePage page, bool redraw, bool keepFocus)
    {
        _drawsFiles = true;
        _fileList.BorderBrush = _look.Brush("Hairline");
        _fileList.Show(FileRows(page), redraw, keepFocus);
        DrawFolders(page, redraw, keepFocus);
        _drawsFiles = false;
        DrawLarge(redraw);
    }

    /// <summary>Another view has the file that was selected in the one before.</summary>
    private void Keep(CourseFileRow file)
    {
        UpdateLayout(); // the lists have just been made
        _drawsFiles = true;
        ListOf(file).Go($"file {file.Id}", focus: false);
        _drawsFiles = false;
        DrawLarge(redraw: false);
        ShowLastColumn();
    }

    // ----- Columns -----

    private void DrawFolders(CoursePage page, bool redraw, bool keepFocus)
    {
        int same = 0;
        while (same < Math.Min(_folders.Count, page.Columns.Count) && _folders[same].Folder == page.Columns[same].Folder) same++;
        bool changed = same < Math.Max(_folders.Count, page.Columns.Count), hadFocus = false;
        while (_folders.Count > same)
        {
            hadFocus |= keepFocus && IsIn(_folders[^1].List);
            _columnRow.Children.RemoveAt(_folders.Count - 1);
            _folders.RemoveAt(_folders.Count - 1);
        }
        for (int i = 0; i < page.Columns.Count; i++)
        {
            var (folder, files) = page.Columns[i];
            if (i == _folders.Count)
            {
                var made = Column(i, folder);
                _folders.Add((folder, made));
                _columnRow.Children.Insert(i, new Border { Child = made, BorderThickness = new Thickness(0, 0, 1, 0) });
            }
            var place = (Border)_columnRow.Children[i];
            (place.Width, place.BorderBrush) = (ColumnWidth * _scale, _look.Brush("Hairline"));
            var list = _folders[i].List;
            (list.DropFill, list.DropLine) = (_fileList.DropFill, _fileList.DropLine);
            list.Show([.. files.Select((row, at) => FileRow(row, $"course.materials.column[{i}].row[{at}]"))], redraw, keepFocus);
        }
        if (hadFocus && _folders.Count > 0)
        {
            UpdateLayout();
            _folders[^1].List.Focus(FocusState.Programmatic);
        }
        if (changed) ShowLastColumn();
    }

    private CourseList Column(int index, string folder)
    {
        var list = new CourseList($"course.materials.column[{index}]", folder.Length == 0 ? _text("materials_c1d7e8") : folder[(folder.LastIndexOf('/') + 1)..], row => ColumnRow((CourseFileRow)row))
        {
            SelectionMode = ListViewSelectionMode.Single, Menu = Menu, KeysNeedSelection = true, Padding = new Thickness(1, 6, 1, 6),
        };
        list.Press = (row, key, modifiers) => modifiers == VirtualKeyModifiers.None && key is VirtualKey.Left or VirtualKey.Right ? GoAcross(index, (CourseFileRow)row, key) : Press(row, key, modifiers);
        SetUpDragging(list);
        list.SelectionChanged += (_, _) => Choose(list);
        list.DoubleClicked += row => { if (row is CourseFileRow { Id: not null } file) Preview(file); };
        list.Entered += row => { if (row is CourseFileRow { Id: not null } file) _session.OpenFile(file); };
        return list;
    }

    /// <summary>A folder opens beside its column, a file closes what was open beside its own.</summary>
    private void Choose(CourseList list)
    {
        if (_drawsFiles) return;
        if (list.Selected.FirstOrDefault() is not CourseFileRow row)
        {
            if (Selected is null) DrawLarge(redraw: false);
            return;
        }
        foreach (var (_, other) in _folders) if (!ReferenceEquals(other, list)) other.SelectedItem = null;
        if (WasClicked) HoldStill();
        _session.ShowFileFolder(row.Id is null ? row.Path : CourseFiles.Folder(row.Path));
        DrawLarge(redraw: false);
        ShowLastColumn();
    }

    private bool GoAcross(int index, CourseFileRow row, VirtualKey key)
    {
        if (key == VirtualKey.Right)
        {
            if (row.Id is null && index + 1 < _folders.Count && _shown!.Columns[index + 1].Files is [var first, ..]) _folders[index + 1].List.Go(FileRow(first, "").Key, focus: true);
        }
        else if (index > 0) _folders[index - 1].List.Go($"folder {_folders[index].Folder}", focus: true);
        else
        {
            _folders[0].List.SelectedItem = null;
            _session.ShowFileFolder("");
            DrawLarge(redraw: false);
        }
        return true;
    }

    /// <summary>
    /// The end of the columns comes in sight. After a click only when a second one can no longer come: it would land on whatever moved under the pointer.
    /// </summary>
    private void ShowLastColumn()
    {
        if (Layout != CourseFileLayout.Columns) return;
        if (WasClicked)
        {
            StopWaiting();
            HoldStill();
            _reveal = DispatcherQueue.CreateTimer();
            (_reveal.IsRepeating, _reveal.Interval) = (false, TimeSpan.FromMilliseconds(TextSettings.DoubleClickTime));
            _reveal.Tick += Reveal;
            _reveal.Start();
        }
        else Reveal(null, null);
    }

    private bool WasClicked => XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is Control { FocusState: FocusState.Pointer } clicked && IsInFiles(clicked);

    /// <summary>With fewer columns the scroll would no longer fit, and would move by itself.</summary>
    private void HoldStill() => _columnRow.MinWidth = _columnScroll.HorizontalOffset + _columnScroll.ActualWidth;

    private void Reveal(Microsoft.UI.Dispatching.DispatcherQueueTimer? timer, object? args)
    {
        StopWaiting();
        _columnRow.MinWidth = 0;
        _columnScroll.UpdateLayout();
        _columnScroll.ChangeView(_columnScroll.ScrollableWidth, null, null, disableAnimation: true);
    }

    private void StopWaiting()
    {
        if (_reveal is null) return;
        _reveal.Stop();
        _reveal.Tick -= Reveal; // as in Toast: with it the page would never be freed
        _reveal = null;
    }

    private FrameworkElement ColumnRow(CourseFileRow file)
    {
        bool folder = file.Id is null;
        var row = Look.Row(8, folder ? FileIcon.Folder(_look, _hue) : FileIcon.Of(_look, file.Name, file.IconKey),
            file.IsRenaming ? Field(file) : _look.Text(file.Name, file.State == Core.Interop.Contract.CourseMaterialState.New ? "BodyStrong" : "Body"),
            folder ? Look.Icon("\uE76C", 9, _look.Brush("Secondary")) : null);
        (row.MinHeight, row.Padding) = (FileHeight, new Thickness(8, 0, 8, 0));
        // The folders on the way to the last column.
        if (file.IsOpen) (row.Background, row.CornerRadius) = (_look.Brush("Fill2"), Look.SmallRadius);
        if (file.IsOpen && _look.IsContrast) (row.BorderBrush, row.BorderThickness) = (_look.Brush("Accent"), new Thickness(1)); // the ground is the page's there
        ToolTipService.SetToolTip(row, file.Name);
        AutomationProperties.SetAutomationId(row, folder ? "course.materials.folder" : "course.materials.file");
        return row;
    }

    // ----- One file, large -----

    private void DrawLarge(bool redraw)
    {
        var shown = Layout switch
        {
            CourseFileLayout.Columns => SelectedFile,
            // Nothing is chosen for the user: the first file is only shown.
            CourseFileLayout.Gallery => Selected ?? _shown!.Files.FirstOrDefault(row => row.Id is not null) ?? _shown.Files.FirstOrDefault(),
            _ => null,
        };
        if (!redraw && shown == _large) return;
        bool same = shown?.Id == _large?.Id;
        _large = shown;
        bool active = _session.IsActive, stageHadFocus = active && IsIn(_stage), infoHadFocus = active && IsIn(_info);
        if (stageHadFocus && same && shown!.IsRenaming) _wantsField = true;
        _stage.Children.Clear();
        _info.Content = null;
        _info.Visibility = Layout == CourseFileLayout.Columns && shown is not null ? Visibility.Visible : Visibility.Collapsed;
        if (shown is null)
        {
            if (infoHadFocus && _folders.Count > 0) _folders[^1].List.Focus(FocusState.Programmatic);
            return;
        }
        if (Layout == CourseFileLayout.Columns)
        {
            FitInfo();
            var about = Info(shown);
            _info.Content = about;
            if (!infoHadFocus) return;
            _info.UpdateLayout();
            about.Children.OfType<Button>().Single().Focus(FocusState.Programmatic);
            return;
        }
        FillStage(shown);
        // The name was a field there. The keyboard goes back to its tile; without the file to the strip, where nothing is selected.
        if (!stageHadFocus || shown.IsRenaming) return;
        if (same) _fileList.Go(FileRow(shown, "").Key, focus: true);
        else _fileList.Focus(FocusState.Programmatic);
    }

    /// <summary>In a small pane there is room for the whole column of the file beside it, and for the 20 that Windows leaves before a row with the keyboard.</summary>
    private void FitInfo() => _info.Width = Math.Clamp(_columnScroll.ActualWidth - ColumnWidth * _scale - 20, NarrowInfo * _scale, InfoWidth * _scale);

    private StackPanel Info(CourseFileRow file)
    {
        var name = _look.Text(file.Name, "BodyStrong");
        (name.TextWrapping, name.TextAlignment, name.MaxLines) = (TextWrapping.Wrap, TextAlignment.Center, 3);
        ToolTipService.SetToolTip(name, file.Name);
        var facts = new StackPanel { Spacing = 6, Children = { Fact("kind_096234", Kind(file)), Fact("modified_e62fac", file.Time), Fact("size_378b8a", file.Size) } };
        if (file.Badge.Length > 0) facts.Children.Add(Fact("status_956f2b", file.Badge));
        string says = _text("preview_5419f1");
        var preview = _look.Raised(_look.Text(says, "Body"), $"{says}: {file.Name}", "course.materials.info.preview", () => Preview(file));
        (preview.HorizontalAlignment, preview.Padding) = (HorizontalAlignment.Center, new Thickness(14, 5, 14, 5));
        return new StackPanel { Padding = new Thickness(16), Spacing = 14, Children = { Picture(file, 200, fills: true), name, facts, preview } };

        Grid Fact(string key, string value) => Look.Row(Gap, null, _look.Text(_text(key), "Caption", "Secondary"), _look.Text(value, "Caption"));
    }

    private void FillStage(CourseFileRow file)
    {
        bool folder = file.Id is null;
        // The picture takes no clicks: they are for the space it is in.
        var picture = new Border { Child = new Viewbox { Child = Picture(file, 560, fills: true), StretchDirection = StretchDirection.DownOnly }, Background = _stage.Background };
        if (folder) picture.DoubleTapped += (_, _) => _session.ShowFileFolder(file.Path);
        else picture.DoubleTapped += (_, _) => Preview(file);
        FrameworkElement name;
        if (file.IsRenaming) name = Field(file);
        else
        {
            var text = _look.Text(file.Name, "Heading");
            text.TextAlignment = TextAlignment.Center;
            ToolTipService.SetToolTip(text, file.Name);
            name = text;
        }
        var about = _look.Text(folder ? file.Time : $"{Kind(file)} · {file.Time} · {file.Size}", "Caption", "Secondary");
        about.TextAlignment = TextAlignment.Center;
        foreach (var part in new[] { picture, name, about })
        {
            Grid.SetRow(part, _stage.Children.Count);
            _stage.Children.Add(part);
        }
    }

    private static string Kind(CourseFileRow file) => Path.GetExtension(file.Name) is { Length: > 1 } extension ? extension[1..].ToUpperInvariant() : "—";

    private bool IsIn(DependencyObject place)
    {
        for (var at = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; at is not null; at = VisualTreeHelper.GetParent(at)) if (ReferenceEquals(at, place)) return true;
        return false;
    }
}
