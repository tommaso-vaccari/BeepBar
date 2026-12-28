using System.Globalization;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace BeepBar.App;

internal sealed partial class CourseView
{
    /// <summary>In the order of the Mac.</summary>
    private static readonly (CourseFileLayout Layout, string Key, string Glyph)[] Layouts =
    [
        (CourseFileLayout.Icons, "icons_f90942", "\uF0E2"), (CourseFileLayout.List, "list_ead496", "\uE700"),
        (CourseFileLayout.Columns, "columns_a94367", "\uF57C"), (CourseFileLayout.Gallery, "gallery_f5976a", "\uE8B9"),
    ];
    /// <summary>The width of the text in the narrowest tile. A wider one leaves the rest empty: a name keeps its cut while the window is resized.</summary>
    private const double TileText = 96;
    private static readonly Dictionary<(string Name, string Style, double Scale), string> Cuts = [];
    private DropDownButton? _materialLayout;
    private Button? _parentFolder;
    private BreadcrumbBar? _path;
    private Button? _iconOrder;

    private DropDownButton MaterialLayoutPicker()
    {
        string title = _text("materials_view_5650e9");
        var picker = new DropDownButton { MinHeight = 32, Padding = new Thickness(6, 2, 6, 2) };
        AutomationProperties.SetAutomationId(picker, "course.materials.layout");
        AutomationProperties.SetName(picker, title);
        ToolTipService.SetToolTip(picker, title);
        var menu = new MenuFlyout();
        foreach (var (layout, key, glyph) in Layouts) menu.Items.Add(Choice(layout, key, glyph));
        menu.Opening += (_, _) => { foreach (var item in menu.Items.OfType<RadioMenuFlyoutItem>()) item.IsChecked = Equals(item.Tag, Layout); };
        picker.Flyout = menu;
        _materialLayout = picker;
        ShowMaterialLayout(CourseFileLayout.List);
        return picker;

        RadioMenuFlyoutItem Choice(CourseFileLayout layout, string key, string glyph)
        {
            var item = new ChoiceItem { GroupName = "MaterialsLayout", Text = _text(key), Tag = layout, Icon = new FontIcon { Glyph = glyph } };
            AutomationProperties.SetAutomationId(item, $"course.materials.layout.{layout.ToString().ToLowerInvariant()}");
            item.Click += (_, _) => _session.ShowFilesAs(layout, SelectedFile);
            return item;
        }
    }

    private void ShowMaterialLayout(CourseFileLayout layout)
    {
        var (_, key, glyph) = Layouts.First(each => each.Layout == layout);
        if (_materialLayout is not { } picker) return;
        picker.Content = new FontIcon { Glyph = glyph, FontSize = (double)Application.Current.Resources["BbTypeBodySize"] };
        AutomationProperties.SetItemStatus(picker, _text(key));
    }

    /// <summary>The path and the order over every view but the list; the columns are the path. The controls stay when the folder changes, so that the keyboard does too.</summary>
    private void DrawIconToolbar(CourseChoices choices, bool redraw)
    {
        (FileSort Kind, string Key)[] order =
        [
            (FileSort.Name, "name_aa7f99"),
            (FileSort.Date, "modified_e62fac"),
            (FileSort.Size, "size_378b8a"),
        ];
        if (redraw) MakeIconToolbar(order);
        string folder = choices.FileFolder;
        _parentFolder!.Visibility = _path!.Visibility = choices.ShownLayout == CourseFileLayout.Columns ? Visibility.Collapsed : Visibility.Visible;
        _parentFolder.IsEnabled = folder.Length > 0;
        _path.ItemsSource = folder.Length == 0 ? new[] { _text("course_ca73fc") } : [_text("course_ca73fc"), .. folder.Split('/')];
        ToolTipService.SetToolTip(_path, folder.Length == 0 ? null : folder);
        _iconOrder!.Content = Look.Line(5, _look.Text(_text(order[(int)choices.Sort].Key), "CaptionStrong"), Look.Icon(choices.Descending ? "\uE70E" : "\uE70D", 9, _look.Brush("Secondary")));
        AutomationProperties.SetItemStatus(_iconOrder, _text(choices.Descending ? "CourseSortedDescending" : "CourseSortedAscending"));
    }

    private void MakeIconToolbar((FileSort Kind, string Key)[] order)
    {
        string backLabel = _text("enclosing_folder_62926e");
        _parentFolder = _look.Plain(new FontIcon { Glyph = "\uE72B" }, backLabel, "course.materials.parent", () => GoUp(CourseFiles.Folder(_shown!.Choices.FileFolder)));
        _parentFolder.Padding = new Thickness(4);
        ToolTipService.SetToolTip(_parentFolder, backLabel);

        _path = new BreadcrumbBar();
        _path.Resources["BreadcrumbBarItemThemeFontSize"] = Application.Current.Resources["BbTypeCaptionStrongSize"];
        _path.Resources["BreadcrumbBarForegroundBrush"] = _path.Resources["BreadcrumbBarNormalForegroundBrush"] = _look.Brush("Secondary"); // the names, the arrows between them
        _path.Resources["BreadcrumbBarCurrentNormalForegroundBrush"] = _look.Brush("Label");
        _path.ItemClicked += (_, e) =>
        {
            string folder = string.Join('/', _shown!.Choices.FileFolder.Split('/').Take(e.Index));
            // The menu of the hidden folders is still closing, and would take the keyboard back.
            DispatcherQueue.TryEnqueue(() => { if (IsLoaded && _shown is not null) GoUp(folder); });
        };
        AutomationProperties.SetAutomationId(_path, "course.materials.breadcrumb");
        AutomationProperties.SetName(_path, _text("course_folder_b6afcc"));

        var menu = new MenuFlyout();
        foreach (var (kind, key) in order)
        {
            var option = new ChoiceItem { GroupName = "MaterialSort", Text = _text(key), Tag = kind };
            option.Click += (_, _) => _session.Sort(kind);
            menu.Items.Add(option);
        }
        menu.Opening += (_, _) => { foreach (var option in menu.Items.OfType<RadioMenuFlyoutItem>()) option.IsChecked = Equals(option.Tag, _shown?.Choices.Sort); };
        _iconOrder = new Button { Flyout = menu, Padding = new Thickness(8, 2, 8, 2), MinHeight = 28 }; // its one arrow says which way the order goes
        AutomationProperties.SetAutomationId(_iconOrder, "course.materials.sort");

        var toolbar = Look.Row(6, _parentFolder, _path, _iconOrder);
        (toolbar.MinHeight, toolbar.Padding) = (BarHeight - 2, new Thickness(8, 0, 8, 0));
        Replace(_columns, toolbar);
    }

    /// <summary>To a folder that the open one is in. The keyboard goes to the folder just left: the control that was used may be gone or disabled.</summary>
    private void GoUp(string folder)
    {
        string left = _shown!.Choices.FileFolder;
        // A sync may have emptied the open folder between the click and this turn: the page is back at the top.
        if (!CourseFiles.IsInside(left, folder)) return;
        _session.ShowFileFolder(folder);
        _fileList.Go($"folder {CourseFiles.Child(left, folder)}", focus: _session.IsActive);
    }

    private FrameworkElement FileTile(CourseFileRow file)
    {
        bool folder = file.Id is null;
        bool fresh = file.State == CourseMaterialState.New;
        var body = new StackPanel
        {
            Padding = new Thickness(6, 4, 6, 3), Spacing = 2,
            Children = { Picture(file, 72), file.IsRenaming ? Field(file) : IconLabel(file.Name, fresh ? "CaptionStrong" : "Caption") },
        };
        if (folder) body.Children.Add(IconLabel(file.Time, "Caption", "Secondary"));
        return Tile(file, body, dotAt: 10);
    }

    /// <summary>A tile of the strip under the gallery. Its name is over it, and for the pointer and the screen reader.</summary>
    private Grid StripTile(CourseFileRow file) => Tile(file, new Border { Child = Picture(file, 52), Padding = new Thickness(7, 3, 7, 3), Width = 66, Height = 58 }, dotAt: 8);

    private Grid Tile(CourseFileRow file, UIElement body, double dotAt)
    {
        var tile = new Grid { Children = { body } };
        if (file.State == CourseMaterialState.New)
        {
            var dot = Look.Dot(8, _look.Brush("New"));
            dot.Margin = new Thickness(0, dotAt, dotAt, 0);
            dot.HorizontalAlignment = HorizontalAlignment.Right;
            dot.VerticalAlignment = VerticalAlignment.Top;
            dot.IsHitTestVisible = false;
            AutomationProperties.SetAccessibilityView(dot, AccessibilityView.Raw);
            tile.Children.Add(dot);
        }
        AutomationProperties.SetAutomationId(tile, file.Id is null ? "course.materials.folder" : "course.materials.file");
        ToolTipService.SetToolTip(tile, file.Name);
        return tile;
    }

    /// <param name="fills">As large as the picture is, not in a square; and with a smaller glyph.</param>
    private FrameworkElement Picture(CourseFileRow file, double side, bool fills = false)
    {
        double glyph = fills ? Math.Min(side, 170) : side;
        return file.Id is null ? FileIcon.LargeFolder(_look, _hue, glyph)
            : _thumbnails.Of(file, _session.Find(file), FileIcon.Large(_look, file.IconKey ?? FileIcon.FromName(file.Name), _hue, glyph), side, XamlRoot?.RasterizationScale ?? 1, _look.Brush("Hairline"), fills);
    }

    private TextBlock IconLabel(string name, string style, string ink = "Label")
    {
        var label = _look.Text(name.Length <= 10 ? name : Cut(name, style), style, ink);
        (label.TextWrapping, label.TextAlignment, label.MaxLines, label.MaxWidth) = (TextWrapping.Wrap, TextAlignment.Center, 2, TileText);
        return label;
    }

    /// <summary>Two lines with both ends of a long name, including its extension, without splitting a text element.</summary>
    private string Cut(string name, string style)
    {
        if (Cuts.TryGetValue((name, style, _scale), out string? known)) return known;
        var probe = _look.Text("M", style);
        probe.TextWrapping = TextWrapping.Wrap;
        var available = new Size(TileText, double.PositiveInfinity);
        probe.Measure(available);
        double twoLines = probe.DesiredSize.Height * 2 + 1;
        string best = name;
        if (!Fits(name))
        {
            int[] elements = StringInfo.ParseCombiningCharacters(name);
            int low = 0, high = elements.Length - 1;
            best = "…";
            while (low <= high)
            {
                int keep = (low + high) / 2;
                int tail = keep / 2;
                string candidate = name[..elements[(keep + 1) / 2]] + "…" + (tail == 0 ? "" : name[elements[^tail]..]);
                if (Fits(candidate)) { best = candidate; low = keep + 1; }
                else high = keep - 1;
            }
        }
        if (Cuts.Count >= 1000) Cuts.Clear();
        // The text size changed since the page was drawn: this was measured at the new one.
        return TextSettings.TextScaleFactor == _scale ? Cuts[(name, style, _scale)] = best : best;

        bool Fits(string value)
        {
            probe.Text = value;
            probe.Measure(available);
            return probe.DesiredSize.Height <= twoLines;
        }
    }
}
