using System.Collections.ObjectModel;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI.Core;

namespace BeepBar.App;

/// <summary>
/// A long list whose rows are drawn in code: WinUI makes only the rows on screen, and gives the selection, the keyboard and
/// the screen reader. When the rows change, a row that stays keeps the selection, the focus and its place on screen.
/// </summary>
internal sealed partial class CourseList : ListView
{
    /// <summary>One under the other, a grid of tiles, or small tiles side by side.</summary>
    internal enum Shape { Rows, Tiles, Strip }

    /// <summary>More rows than this in one change are a new list: each one is an event of its own.</summary>
    private const int Most = 200;

    /// <param name="Key">The same thing in the next state of the list.</param>
    /// <param name="Id">For the parity boards.</param>
    /// <param name="IsTitle">Neither selected nor reached with the arrows.</param>
    internal sealed record Row(string Key, string Id, object Data, string Name, bool IsTitle = false);

    private sealed class Line(Row row)
    {
        public Row Row { get; set; } = row;
    }

    /// <summary>What happens to a row that is let go over another one.</summary>
    /// <param name="Key">The row that takes it, which is not always the one under the pointer.</param>
    internal sealed record Landing(string Key, string Caption, Action Take);

    private readonly Func<object, FrameworkElement> _draw;
    /// <summary>There is one drag at a time, and it can end in another list: a column next to its own.</summary>
    private static Line? _dragged;
    private Border? _target;
    private ObservableCollection<Line> _lines = [];
    private Shape _shape;
    private double _scale = 1;

    public event Action<object>? Clicked;
    public event Action<object>? DoubleClicked;
    /// <summary>The Enter key.</summary>
    public event Action<object>? Entered;
    /// <summary>The menu of a row, null for none.</summary>
    public Func<object, MenuFlyout?>? Menu { get; set; }

    /// <summary>A key on a row; true when it did something. A key that is held down counts once.</summary>
    public Func<object, VirtualKey, VirtualKeyModifiers, bool>? Press { get; set; }
    /// <summary>A key acts on the selected row only: the keyboard can be on another, that nothing shows as chosen, after a folder opened or a sync took the selected one away.</summary>
    public bool KeysNeedSelection { get; init; }
    /// <summary>Whether a row can be dragged now. Without it nothing can.</summary>
    public Func<object, bool>? Drags
    {
        get;
        set => CanDragItems = AllowDrop = (field = value) is not null;
    }
    /// <summary>What letting the first row go over the second does, null for nothing.</summary>
    public Func<object, object, Landing?>? DropOn { get; set; }
    /// <summary>The colours of the row that would take what is dragged.</summary>
    public Brush? DropFill { get; set; }
    public Brush? DropLine { get; set; }

    public CourseList(string id, string name, Func<object, FrameworkElement> draw)
    {
        _draw = draw;
        AutomationProperties.SetAutomationId(this, id);
        AutomationProperties.SetName(this, name);
        // The row under the pointer has a margin of 4 in its container.
        Padding = new Thickness(5, 0, 5, 9);
        // A title is not dimmed because it cannot be selected.
        Resources["ListViewItemDisabledThemeOpacity"] = 1.0;
        ItemContainerTransitions = null;
        ItemContainerStyle = RowStyle(Shape.Rows);
        // The list writes the item itself over the Content of a container; what is inside its template stays.
        ItemTemplate = (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("<DataTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><Border/></DataTemplate>");
        ItemsSource = _lines;
        ContainerContentChanging += (_, e) =>
        {
            if (e.InRecycleQueue)
            {
                // A row that is out of sight keeps nothing, and reads nothing.
                if (e.ItemContainer.ContentTemplateRoot is Border empty) empty.Child = null;
                return;
            }
            Fill(e.ItemContainer, ((Line)e.Item).Row);
            e.Handled = true;
        };
        Tapped += (_, e) =>
        {
            if (Under(e.OriginalSource) is { } line) Clicked?.Invoke(line.Row.Data);
            else if (_shape != Shape.Rows && Of(e.OriginalSource) is null) SelectedItem = null;
        };
        DoubleTapped += (_, e) => { if (Under(e.OriginalSource) is { } line) DoubleClicked?.Invoke(line.Row.Data); };
        // Before the row gets the key: some selection modes take Enter for themselves.
        PreviewKeyDown += (_, e) =>
        {
            if (Under(e.OriginalSource) is not { } line) return;
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                // The key that ended a rename, still held down, does not open the file.
                if (!e.KeyStatus.WasKeyDown) Entered?.Invoke(line.Row.Data);
            }
            // Held down, Canc would go on with the files that follow.
            else if (!e.KeyStatus.WasKeyDown) e.Handled = Pressed(line, e.Key, Modifiers());
        };
        ContextRequested += (_, e) =>
        {
            if (Of(e.OriginalSource) is not { } line || Menu?.Invoke(line.Row.Data) is not { } menu) return;
            e.Handled = true;
            var place = (FrameworkElement)ContainerFromItem(line);
            if (e.TryGetPosition(place, out var point)) menu.ShowAt(place, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
            else menu.ShowAt(place);
        };
        DragItemsStarting += (_, e) =>
        {
            _dragged = e.Items is [Line line] && Drags?.Invoke(line.Row.Data) == true ? line : null;
            e.Cancel = _dragged is null;
            e.Data.RequestedOperation = DataPackageOperation.Move;
        };
        // A column can go while one of its rows is dragged.
        Unloaded += (_, _) => { if (!IsLoaded && _dragged is { } line && _lines.Contains(line)) _dragged = null; };
        DragItemsCompleted += (_, _) => { _dragged = null; Mark(null); };
        DragOver += (_, e) =>
        {
            var drop = DropAt(e);
            e.AcceptedOperation = drop is null ? DataPackageOperation.None : DataPackageOperation.Move;
            if (drop is not null) e.DragUIOverride.Caption = drop.Caption;
            Mark(drop);
            e.Handled = true;
        };
        DragLeave += (_, _) => Mark(null);
        Drop += (_, e) =>
        {
            var drop = DropAt(e);
            Mark(null);
            e.Handled = true;
            drop?.Take();
        };
    }

    private bool Pressed(Line line, VirtualKey key, VirtualKeyModifiers modifiers) =>
        (!KeysNeedSelection || ReferenceEquals(line, SelectedItem)) && Press?.Invoke(line.Row.Data, key, modifiers) == true;

    /// <summary>What a key does on the row that has the keyboard, for the checks.</summary>
    internal bool PressFocused(VirtualKey key) => Under(FocusManager.GetFocusedElement(XamlRoot)) is { } line && Pressed(line, key, VirtualKeyModifiers.None);

    /// <param name="scale">The user's text size.</param>
    public void Use(Shape shape, double scale)
    {
        if (_scale != scale)
        {
            _scale = scale;
            ResizeTiles();
        }
        if (_shape == shape) return;
        if (_shape == Shape.Tiles)
        {
            SizeChanged -= FitTiles;
            LayoutUpdated -= FitInitialTiles;
        }
        _shape = shape;
        ItemContainerStyle = RowStyle(shape);
        bool strip = shape == Shape.Strip;
        ScrollViewer.SetHorizontalScrollMode(this, strip ? ScrollMode.Enabled : ScrollMode.Disabled);
        ScrollViewer.SetHorizontalScrollBarVisibility(this, strip ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollMode(this, strip ? ScrollMode.Disabled : ScrollMode.Enabled);
        ScrollViewer.SetVerticalScrollBarVisibility(this, strip ? ScrollBarVisibility.Disabled : ScrollBarVisibility.Auto);
        if (shape == Shape.Tiles)
        {
            ItemsPanel = (ItemsPanelTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("<ItemsPanelTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><ItemsWrapGrid Orientation=\"Horizontal\" ItemWidth=\"112\" ItemHeight=\"135\"/></ItemsPanelTemplate>");
            SizeChanged += FitTiles;
            LayoutUpdated += FitInitialTiles;
        }
        else if (strip) ItemsPanel = (ItemsPanelTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("<ItemsPanelTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><ItemsStackPanel Orientation=\"Horizontal\"/></ItemsPanelTemplate>");
        else ClearValue(ItemsPanelProperty);
    }

    private static Style RowStyle(Shape shape) => new(typeof(ListViewItem))
    {
        BasedOn = (Style)Application.Current.Resources["DefaultListViewItemStyle"],
        Setters =
        {
            new Setter(PaddingProperty, shape == Shape.Rows ? new Thickness(4, 0, 4, 0) : new Thickness(2)), new Setter(MinHeightProperty, 0.0), new Setter(MinWidthProperty, 0.0),
            new Setter(HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch), new Setter(VerticalContentAlignmentProperty, VerticalAlignment.Stretch),
        },
    };

    private void FitInitialTiles(object? sender, object args)
    {
        if (ItemsPanelRoot is not ItemsWrapGrid) return;
        LayoutUpdated -= FitInitialTiles;
        ResizeTiles();
    }

    private void FitTiles(object sender, SizeChangedEventArgs args) => ResizeTiles();

    private void ResizeTiles()
    {
        if (ItemsPanelRoot is not ItemsWrapGrid panel) return;
        const double minimum = 112, maximum = 126;
        double width = Math.Max(1, ActualWidth - Padding.Left - Padding.Right - 12); // Leave room for the vertical scrollbar.
        int columns = Math.Max(1, (int)(width / minimum));
        panel.ItemWidth = Math.Clamp(Math.Floor(width / columns), minimum, maximum);
        panel.ItemHeight = Math.Ceiling(87 + 48 * _scale); // the glyph and the margins, then three lines of 16: the name of a folder and its count
    }

    /// <summary>Selects a row, if it is in the list, and can give it the keyboard.</summary>
    public void Go(string key, bool focus)
    {
        if (_lines.FirstOrDefault(line => line.Row.Key == key) is not { } line) return;
        SelectedItem = line;
        ScrollIntoView(line);
        if (!focus) return;
        UpdateLayout();
        (ContainerFromItem(line) as Control)?.Focus(FocusState.Programmatic);
    }

    /// <summary>The selected rows, as the list has them now. «Select all» takes the titles too.</summary>
    public IEnumerable<object> Selected => SelectedItems.OfType<Line>().Where(line => !line.Row.IsTitle).Select(line => line.Row.Data);

    /// <summary>What Enter does on a row, for the checks.</summary>
    internal void Enter(object data) => Entered?.Invoke(data);

    /// <param name="redraw">The colours changed: every row is drawn again.</param>
    /// <param name="keepFocus">False while another window has the keyboard.</param>
    public void Show(IReadOnlyList<Row> rows, bool redraw, bool keepFocus)
    {
        var focused = XamlRoot is null ? null : Of(FocusManager.GetFocusedElement(XamlRoot));
        string? selected = (SelectedItem as Line)?.Row.Key;
        int start = 0, end = 0, most = Math.Min(rows.Count, _lines.Count);
        while (start < most && _lines[start].Row.Key == rows[start].Key) start++;
        while (end < most - start && _lines[^(end + 1)].Row.Key == rows[^(end + 1)].Key) end++;
        int removed = _lines.Count - start - end, added = rows.Count - start - end;

        for (int i = 0; i < start; i++) Change(_lines[i], rows[i]);
        for (int i = 1; i <= end; i++) Change(_lines[^i], rows[^i]);
        if (removed + added > Most)
        {
            var old = _lines;
            int top = ItemsPanelRoot switch { ItemsStackPanel list => list.FirstVisibleIndex, ItemsWrapGrid grid => grid.FirstVisibleIndex, _ => 0 };
            _lines = [.. rows.Select((row, i) => i < start ? old[i] : i >= rows.Count - end ? old[i - rows.Count + old.Count] : new Line(row))];
            ItemsSource = _lines;
            if (top > 0)
            {
                var kept = _lines.DistinctBy(line => line.Row.Key).ToDictionary(line => line.Row.Key);
                if (old.Skip(top).FirstOrDefault(line => kept.ContainsKey(line.Row.Key)) is { } first)
                {
                    UpdateLayout();
                    ScrollIntoView(kept[first.Row.Key], ScrollIntoViewAlignment.Leading);
                }
            }
        }
        else
        {
            for (int i = 0; i < removed; i++) _lines.RemoveAt(start);
            for (int i = 0; i < added; i++) _lines.Insert(start + i, new Line(rows[start + i]));
        }

        if (selected is not null && SelectedItem is null) SelectedItem = _lines.FirstOrDefault(line => line.Row.Key == selected);

        if (focused is null || !keepFocus) return;
        UpdateLayout();
        if (Of(FocusManager.GetFocusedElement(XamlRoot)) is { } now && now.Row.Key == focused.Row.Key) return;
        // It moved, or it is gone: then the keyboard goes on from the same place.
        var line = _lines.FirstOrDefault(line => line.Row.Key == focused.Row.Key) ?? _lines.Skip(Math.Min(start, Math.Max(0, _lines.Count - 1))).Concat(_lines.Reverse()).FirstOrDefault(line => !line.Row.IsTitle);
        if (line is null) return;
        ScrollIntoView(line);
        UpdateLayout();
        (ContainerFromItem(line) as Control)?.Focus(FocusState.Programmatic);

        void Change(Line line, Row row)
        {
            bool same = !redraw && line.Row == row;
            line.Row = row;
            if (!same && ContainerFromItem(line) is ListViewItem container) Fill(container, row);
        }
    }

    private void Fill(Microsoft.UI.Xaml.Controls.Primitives.SelectorItem container, Row row)
    {
        ((Border)container.ContentTemplateRoot).Child = _draw(row.Data);
        container.IsEnabled = !row.IsTitle;
        AutomationProperties.SetAutomationId(container, row.Id);
        AutomationProperties.SetName(container, row.Name);
        AutomationProperties.SetHeadingLevel(container, row.IsTitle ? AutomationHeadingLevel.Level3 : AutomationHeadingLevel.None);
    }

    private Landing? DropAt(DragEventArgs e) => _dragged is not { } dragged ? null
        : VisualTreeHelper.FindElementsInHostCoordinates(e.GetPosition(null), this).OfType<ListViewItem>().FirstOrDefault() is { } over && Of(over) is { } line ? DropOn?.Invoke(dragged.Row.Data, line.Row.Data) : null;

    /// <summary>Colours the row that would take what is dragged, if it is on screen.</summary>
    internal void Mark(Landing? drop)
    {
        var target = drop is not null && _lines.FirstOrDefault(line => line.Row.Key == drop.Key) is { } line && ContainerFromItem(line) is ListViewItem container ? container.ContentTemplateRoot as Border : null;
        if (ReferenceEquals(target, _target)) return;
        if (_target is not null) (_target.Background, _target.BorderBrush, _target.BorderThickness) = (null, null, new Thickness(0));
        if (target is not null) (target.Background, target.BorderBrush, target.BorderThickness, target.CornerRadius) = (DropFill, DropLine, new Thickness(1), Look.SmallRadius);
        _target = target;
    }

    internal static VirtualKeyModifiers Modifiers()
    {
        var down = VirtualKeyModifiers.None;
        foreach (var (key, modifier) in new[] { (VirtualKey.Control, VirtualKeyModifiers.Control), (VirtualKey.Menu, VirtualKeyModifiers.Menu), (VirtualKey.Shift, VirtualKeyModifiers.Shift) })
            if (InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down)) down |= modifier;
        return down;
    }

    /// <summary>The row under a click or a key, null when that was for a field or a button in the row.</summary>
    private Line? Under(object? element)
    {
        for (var at = element as DependencyObject; at is not null and not ListViewItem; at = VisualTreeHelper.GetParent(at))
            if (at is TextBox or Microsoft.UI.Xaml.Controls.Primitives.ButtonBase) return null;
        return Of(element);
    }

    private Line? Of(object? element)
    {
        for (var at = element as DependencyObject; at is not null && !ReferenceEquals(at, this); at = VisualTreeHelper.GetParent(at))
            if (at is ListViewItem container) return ItemFromContainer(container) is Line { Row.IsTitle: false } line ? line : null;
        return null;
    }
}
