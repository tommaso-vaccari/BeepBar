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
    private const string ListGlyph = "\uE700", IconsGlyph = "\uF0E2";
    private DropDownButton? _materialLayout;

    private DropDownButton MaterialLayoutPicker()
    {
        string title = _text("materials_view_5650e9");
        var picker = new DropDownButton { MinHeight = 32, Padding = new Thickness(6, 2, 6, 2) };
        AutomationProperties.SetAutomationId(picker, "course.materials.layout");
        AutomationProperties.SetName(picker, title);
        ToolTipService.SetToolTip(picker, title);
        var menu = new MenuFlyout();
        var icons = Choice(CourseFileLayout.Icons, "icons_f90942", IconsGlyph);
        var list = Choice(CourseFileLayout.List, "list_ead496", ListGlyph);
        menu.Items.Add(icons);
        menu.Items.Add(list);
        menu.Opening += (_, _) =>
        {
            icons.IsChecked = _shown?.Choices.ShowsFileIcons == true;
            list.IsChecked = !icons.IsChecked;
        };
        picker.Flyout = menu;
        _materialLayout = picker;
        ShowMaterialLayout(icons: false);
        return picker;

        RadioMenuFlyoutItem Choice(CourseFileLayout layout, string key, string glyph)
        {
            var item = new RadioMenuFlyoutItem { GroupName = "MaterialsLayout", Text = _text(key), Icon = new FontIcon { Glyph = glyph } };
            AutomationProperties.SetAutomationId(item, $"course.materials.layout.{layout.ToString().ToLowerInvariant()}");
            item.Click += (_, _) => _session.ShowFilesAs(layout);
            return item;
        }
    }

    private void ShowMaterialLayout(bool icons)
    {
        if (_materialLayout is not { } picker) return;
        picker.Content = new FontIcon { Glyph = icons ? IconsGlyph : ListGlyph, FontSize = (double)Application.Current.Resources["BbTypeBodySize"] };
        AutomationProperties.SetItemStatus(picker, _text(icons ? "icons_f90942" : "list_ead496"));
    }

    private void DrawIconToolbar(CourseChoices choices)
    {
        string folder = choices.FileFolder;
        string backLabel = _text("back_bb3730");
        var back = _look.Plain(new FontIcon { Glyph = "\uE72B" }, backLabel, "course.materials.parent", () => _session.ShowFileFolder(CourseFiles.Folder(folder)));
        back.IsEnabled = folder.Length > 0;
        back.Padding = new Thickness(4);
        ToolTipService.SetToolTip(back, backLabel);

        string course = _text("course_ca73fc");
        FrameworkElement breadcrumb = _look.Text(course, "CaptionStrong");
        if (folder.Length > 0)
        {
            var root = _look.Plain(_look.Text(course, "CaptionStrong"), course, "course.materials.root", () => _session.ShowFileFolder(""));
            root.Padding = new Thickness(3);
            breadcrumb = Look.Row(5, root, _look.Text("/ " + folder.Replace("/", " / ", StringComparison.Ordinal), "Caption", "Secondary"), null);
        }
        AutomationProperties.SetAutomationId(breadcrumb, "course.materials.breadcrumb");

        (FileSort Kind, string Key)[] order =
        [
            (FileSort.Name, "name_aa7f99"),
            (FileSort.Date, "modified_e62fac"),
            (FileSort.Size, "size_378b8a"),
        ];
        var menu = new MenuFlyout();
        foreach (var (kind, key) in order)
        {
            var option = new RadioMenuFlyoutItem { GroupName = "MaterialSort", Text = _text(key), IsChecked = kind == choices.Sort };
            option.Click += (_, _) => _session.Sort(kind);
            menu.Items.Add(option);
        }
        string sortedBy = _text(order[(int)choices.Sort].Key);
        var sort = new DropDownButton
        {
            Content = Look.Line(5, _look.Text(sortedBy, "CaptionStrong"), Look.Icon(choices.Descending ? "\uE70E" : "\uE70D", 9, _look.Brush("Secondary"))),
            Flyout = menu, Padding = new Thickness(6, 2, 6, 2), MinHeight = 28,
        };
        AutomationProperties.SetAutomationId(sort, "course.materials.sort");
        AutomationProperties.SetItemStatus(sort, _text(choices.Descending ? "CourseSortedDescending" : "CourseSortedAscending"));

        var toolbar = Look.Row(6, back, breadcrumb, sort);
        (toolbar.MinHeight, toolbar.Padding) = (BarHeight - 2, new Thickness(8, 0, 8, 0));
        Replace(_columns, toolbar);
    }

    private FrameworkElement FileTile(CourseFileRow file)
    {
        bool folder = file.Id is null;
        bool fresh = file.State == CourseMaterialState.New;
        FrameworkElement glyph = folder ? FileIcon.LargeFolder(_look, _hue, 72) : FileIcon.Large(_look, file.IconKey ?? FileIcon.FromName(file.Name), _hue, 72);
        var body = new StackPanel
        {
            Padding = new Thickness(6, 4, 6, 3), Spacing = 2,
            Children = { glyph, file.IsRenaming ? Field(file) : IconLabel(file.Name, fresh ? "CaptionStrong" : "Caption") },
        };
        if (folder) body.Children.Add(IconLabel(file.Time, "Caption", "Secondary"));
        var tile = new Grid { Children = { body } };
        if (fresh)
        {
            var dot = Look.Dot(8, _look.Brush("New"));
            dot.Margin = new Thickness(0, 10, 10, 0);
            dot.HorizontalAlignment = HorizontalAlignment.Right;
            dot.VerticalAlignment = VerticalAlignment.Top;
            dot.IsHitTestVisible = false;
            AutomationProperties.SetAccessibilityView(dot, AccessibilityView.Raw);
            tile.Children.Add(dot);
        }
        AutomationProperties.SetAutomationId(tile, folder ? "course.materials.folder" : "course.materials.file");
        ToolTipService.SetToolTip(tile, file.Name);
        return tile;
    }

    private TextBlock IconLabel(string name, string style, string ink = "Label")
    {
        var label = _look.Text(name, style, ink);
        (label.TextWrapping, label.TextAlignment, label.MaxLines) = (TextWrapping.Wrap, TextAlignment.Center, 2);
        if (name.Length <= 10) return label;

        // Keep both ends of a long name, including its extension, without splitting a text element.
        double lastWidth = 0;
        label.SizeChanged += (_, e) =>
        {
            double width = e.NewSize.Width;
            if (width <= 0 || Math.Abs(width - lastWidth) < .5) return;
            lastWidth = width;
            var probe = new TextBlock { Style = label.Style, TextWrapping = TextWrapping.Wrap, Text = "M" };
            var available = new Size(width, double.PositiveInfinity);
            probe.Measure(available);
            double twoLines = probe.DesiredSize.Height * 2 + 1;
            if (Fits(name)) { label.Text = name; return; }
            int[] elements = StringInfo.ParseCombiningCharacters(name);
            int low = 0, high = elements.Length - 1;
            string best = "…";
            while (low <= high)
            {
                int keep = (low + high) / 2;
                int tail = keep / 2;
                string candidate = name[..elements[(keep + 1) / 2]] + "…" + (tail == 0 ? "" : name[elements[^tail]..]);
                if (Fits(candidate)) { best = candidate; low = keep + 1; }
                else high = keep - 1;
            }
            label.Text = best;

            bool Fits(string value)
            {
                probe.Text = value;
                probe.Measure(available);
                return probe.DesiredSize.Height <= twoLines;
            }
        };
        return label;
    }
}
