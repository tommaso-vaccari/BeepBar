using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Data.Pdf;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Windows.Storage.Streams;
using Windows.System;

namespace BeepBar.App;

/// <summary>
/// The preview of a file over the window (Space): PDF with the reader inside Windows, pictures, text, and for the rest the
/// picture that Explorer has. One page is drawn at a time, and nothing of it stays when it closes.
/// </summary>
internal sealed class QuickLook
{
    private const double Width = 780, Height = 640, Edge = 16, ThumbWidth = 84, HeaderHeight = 52;
    /// <summary>The widest that a page is on screen: it is drawn once at this size and shrinks with the window.</summary>
    private const double PageWidth = Width - ThumbWidth - 3 * Inside - 2;
    private const double Inside = 12;

    private readonly IFilePreviews _session;
    private readonly Func<string, string> _text;
    private readonly FrameworkElement _owner;
    private readonly Look _look;
    private readonly string _course;
    private readonly long _hue;
    private readonly double _scale;
    private readonly Popup _popup;
    private readonly Border _panel;
    private readonly TextBlock _title, _detail;
    private readonly ColumnDefinition _thumbColumn = new() { Width = new GridLength(0) };
    private readonly ListView _thumbs = new() { SelectionMode = ListViewSelectionMode.Single, Padding = new Thickness(0), Visibility = Visibility.Collapsed };
    private readonly ScrollViewer _page = new() { IsTabStop = true, UseSystemFocusVisuals = false, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    private readonly Button _previous, _next, _rename, _trash;
    private CancellationTokenSource _reading = new();
    /// <summary>Of the page that is wanted: the ones passed on the way are not drawn to the end.</summary>
    private CancellationTokenSource _turning = new();
    private readonly Dictionary<SelectorItem, CancellationTokenSource> _thumbsBeingDrawn = [];
    private readonly XamlRoot _root;
    private OpenPdf? _pdf;
    private int _shownPage = -1;
    private CourseFileRow _current;
    private Action? _then;
    private bool _passing;

    /// <summary>It closed, with the file that it showed last.</summary>
    public event Action<CourseFileRow>? Closed;
    /// <summary>What is shown now is all there. For the boards and the checks.</summary>
    internal Task Loaded { get; private set; } = Task.CompletedTask;
    /// <summary>The pages at the side that were asked for last.</summary>
    internal Task Thumbnails { get; private set; } = Task.CompletedTask;
    internal Border Panel => _panel;
    internal ScrollViewer Page => _page;
    internal ListView Thumbs => _thumbs;
    internal CourseFileRow Current => _current;

    public QuickLook(FrameworkElement owner, IFilePreviews session, CourseFileRow file, string course, long hue, double scale, Func<string, string> text)
    {
        (_owner, _session, _current, _course, _scale, _text, _look) = (owner, session, file, course, scale, text, Look.Of(owner));
        _hue = hue;
        _root = owner.XamlRoot; // kept: the owner has none any more when its window closes
        _title = _look.Text("", "BodyStrong");
        _detail = _look.Text("", "Caption", "Secondary");
        AutomationProperties.SetAutomationId(_title, "quickLook.title");
        AutomationProperties.SetHeadingLevel(_title, AutomationHeadingLevel.Level1);
        _previous = Icon("\uE76B", "previous_file_d97d25", "previous", () => Step(-1));
        _next = Icon("\uE76C", "next_file_81c0ab", "next", () => Step(1));
        _rename = Icon("\uE70F", "rename_4133b8", "rename", Rename);
        _trash = Icon("\uE74D", "move_to_trash_c226bf", "trash", Trash);
        if (session.CanEdit is null) _rename.Visibility = _trash.Visibility = Visibility.Collapsed;
        var open = _look.Raised(_look.Text(text("open_50fe3c"), "Body"), text("open_with_default_app_3ac5d7"), "quickLook.open", OpenFile);
        (open.MinHeight, open.Padding) = (32, new Thickness(11, 4, 11, 4));
        ToolTipService.SetToolTip(open, text("open_with_default_app_3ac5d7"));
        var commands = Look.Line(4, _previous, _next, new Border { Width = 1, Height = 20, Background = _look.Brush("Hairline"), Margin = new Thickness(4, 0, 4, 0) },
            _rename, _trash, Icon("\uE8B7", "ShellShowInExplorer", "reveal", Reveal), open, Icon("\uE711", "close_c35e5c", "close", Close));
        var header = Look.Row(Inside, null, new StackPanel { Children = { _title, _detail } }, commands);
        (header.MinHeight, header.Padding, header.BorderBrush, header.BorderThickness) = (HeaderHeight, new Thickness(15, 4, 6, 4), _look.Brush("Hairline"), new Thickness(0, 0, 0, 1));

        var paper = new Border { Child = _page, Background = _look.Brush("Surface"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.SmallRadius };
        // A ring around the whole page would be the loudest thing in the preview.
        _page.GotFocus += (_, _) => paper.BorderBrush = _look.Brush(_page.FocusState == FocusState.Keyboard ? "Accent" : "Hairline");
        _page.LostFocus += (_, _) => paper.BorderBrush = _look.Brush("Hairline");
        AutomationProperties.SetAutomationId(_page, "quickLook.page");
        AutomationProperties.SetAutomationId(_thumbs, "quickLook.thumbnails");
        AutomationProperties.SetName(_thumbs, text("QuickLookPages"));
        var body = new Grid { Padding = new Thickness(Inside), Background = _look.Brush("Fill"), ColumnDefinitions = { _thumbColumn, new() }, Children = { _thumbs, paper } };
        Grid.SetColumn(paper, 1);
        Grid.SetRow(body, 1);
        _panel = new Border
        {
            Child = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { header, body } },
            Background = _look.Brush(_look.IsDark ? "Surface2" : "LayerSolid"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.Radius,
            RequestedTheme = owner.ActualTheme, TabFocusNavigation = KeyboardNavigationMode.Cycle, Shadow = new ThemeShadow(), Translation = new System.Numerics.Vector3(0, 0, 32),
        };
        AutomationProperties.SetAutomationId(_panel, "quickLook");
        AutomationProperties.SetName(_panel, text("quick_look_6c4cab"));
        _panel.PreviewKeyDown += OnKey;
        _panel.PreviewKeyUp += (_, e) =>
        {
            if (!_passing || e.Key is not (VirtualKey.Left or VirtualKey.Right)) return;
            Load();
        };
        SetUpThumbnails();
        _page.SizeChanged += (_, _) => Fit();
        _popup = new Popup { XamlRoot = _root, Child = _panel, IsLightDismissEnabled = true };
        _popup.Opened += (_, _) => _page.Focus(FocusState.Programmatic);
        _popup.Closed += (_, _) => End();
    }

    public void Open()
    {
        _root.Changed += OnWindow;
        Place();
        _popup.IsOpen = true;
        Draw();
        Load();
    }

    public void Close() => _popup.IsOpen = false;

    /// <summary>For a capture: a window that comes to the front, such as that of another capture, does not close it.</summary>
    internal void Pin() => _popup.IsLightDismissEnabled = false;

    /// <summary>The engine published: the file may have a new name, a new version or be gone.</summary>
    public void Refresh()
    {
        if (!_popup.IsOpen) return;
        if (_session.Previews().FirstOrDefault(file => file.Id == _current.Id) is not { } file) { Close(); return; }
        var before = _current;
        _current = file;
        Draw();
        if ((before.Path, before.Time, before.Size) != (file.Path, file.Time, file.Size)) Load();
    }

    private void End()
    {
        Stop();
        _root.Changed -= OnWindow;
        Closed?.Invoke(_current);
        _then?.Invoke();
    }

    /// <summary>Lets go of the file and of what is still being drawn of it.</summary>
    private void Stop()
    {
        _passing = false;
        _reading.Cancel();
        _turning.Cancel();
        _pdf?.Close();
        (_pdf, _shownPage) = (null, -1);
        _thumbs.ItemsSource = null;
        _thumbs.Visibility = Visibility.Collapsed;
        _thumbColumn.Width = new GridLength(0);
        _page.Content = null;
        _page.VerticalContentAlignment = VerticalAlignment.Top;
    }

    // ----- Where it is -----

    private void OnWindow(XamlRoot sender, XamlRootChangedEventArgs args) => Place();

    private void Place()
    {
        var window = _root.Size;
        (_panel.Width, _panel.Height) = (Math.Max(0, Math.Min(Width * _scale, window.Width - 2 * Edge)), Math.Max(0, Math.Min(Height * _scale, window.Height - 2 * Edge)));
        (_popup.HorizontalOffset, _popup.VerticalOffset) = ((window.Width - _panel.Width) / 2, (window.Height - _panel.Height) / 2);
    }

    // ----- What it says -----

    private void Draw()
    {
        var files = _session.Previews();
        int at = files.ToList().FindIndex(file => file.Id == _current.Id);
        _title.Text = _current.Name;
        ToolTipService.SetToolTip(_title, _current.Name);
        string folder = CourseFiles.Folder(_current.Path);
        _detail.Text = string.Join(" · ", new[] { _course, folder, _current.Size, files.Count > 1 ? string.Format(System.Globalization.CultureInfo.CurrentCulture, _text("QuickLookPosition"), at + 1, files.Count) : "" }.Where(part => part.Length > 0));
        NamePage();
        Look.Enable(_previous, files.Count > 1);
        Look.Enable(_next, files.Count > 1);
        foreach (var button in new[] { _rename, _trash }) Look.Enable(button, _session.CanEdit == true);
    }

    private void NamePage() => AutomationProperties.SetName(_page, _pdf is { PageCount: > 1 } && _shownPage >= 0 ? $"{_current.Name}, {PageName(_shownPage)}" : _current.Name);

    private Button Icon(string glyph, string name, string id, Action click) => _look.IconButton(glyph, _text(name), $"quickLook.{id}", 32, click);

    // ----- What it does -----

    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        bool onButton = e.OriginalSource is ButtonBase;
        Action? does = (e.Key, CourseList.Modifiers()) switch
        {
            (VirtualKey.Escape, _) => Close,
            (VirtualKey.Space, VirtualKeyModifiers.None) when !onButton => Close,
            (VirtualKey.Enter, VirtualKeyModifiers.None) when !onButton => OpenFile,
            (VirtualKey.Left, VirtualKeyModifiers.None) => () => Step(-1, isHeld: e.KeyStatus.WasKeyDown),
            (VirtualKey.Right, VirtualKeyModifiers.None) => () => Step(1, isHeld: e.KeyStatus.WasKeyDown),
            (VirtualKey.PageUp, VirtualKeyModifiers.None) => () => Turn(-1),
            (VirtualKey.PageDown, VirtualKeyModifiers.None) => () => Turn(1),
            (VirtualKey.F2, VirtualKeyModifiers.None) => Rename,
            (VirtualKey.Delete, VirtualKeyModifiers.None) => Trash,
            (VirtualKey.R, VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu) => Reveal,
            _ => null,
        };
        if (does is null) return;
        e.Handled = true;
        // The Space that opened it, still held down, does not close it. Pages turn as long as their key is down.
        if (!e.KeyStatus.WasKeyDown || e.Key is VirtualKey.Left or VirtualKey.Right or VirtualKey.PageUp or VirtualKey.PageDown) does();
    }

    /// <param name="isHeld">The key is held down: only the file where it stops is read.</param>
    internal void Step(int by, bool isHeld = false)
    {
        var files = _session.Previews();
        if (files.Count < 2) return;
        int at = files.ToList().FindIndex(file => file.Id == _current.Id);
        _current = files[(at + by + files.Count) % files.Count];
        if (isHeld) Stop();
        Draw();
        if (isHeld) { _passing = true; return; }
        Load();
        FrameworkElementAutomationPeer.CreatePeerForElement(_page).RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, $"{_title.Text}, {_detail.Text}", "quickLook.file");
    }

    /// <summary>First to the rest of this page, then to the next one.</summary>
    internal void Turn(int by)
    {
        bool canScroll = by > 0 ? _page.VerticalOffset < _page.ScrollableHeight - 1 : _page.VerticalOffset > 1;
        if (canScroll) _page.ChangeView(null, _page.VerticalOffset + by * _page.ViewportHeight * .9, null);
        else if (_pdf is { } pdf && _shownPage + by >= 0 && _shownPage + by < pdf.PageCount) GoTo(_shownPage + by);
    }

    /// <summary>The list at the side follows: it may still be empty while the first page is drawn.</summary>
    private async void GoTo(int index)
    {
        _turning.Cancel();
        _turning = new CancellationTokenSource();
        var stop = _turning.Token;
        _shownPage = index;
        if (index < _thumbs.Items.Count)
        {
            _thumbs.SelectedIndex = index;
            _thumbs.ScrollIntoView(_thumbs.SelectedItem);
        }
        var file = _current;
        Loaded = ShowPageAsync(index, stop);
        try { await Loaded; }
        catch (Exception error)
        {
            Ignore(error, stop);
            // Not the page before under the number of this one.
            if (!stop.IsCancellationRequested) ShowDetails(file, null);
        }
    }

    private void OpenFile() => _session.OpenFile(_current);
    private void Reveal() => _session.Reveal(_current);

    private void Trash()
    {
        if (_session.CanEdit != true) return;
        _session.Trash(_current);
        Close();
    }

    private void Rename()
    {
        if (_session.CanEdit != true) return;
        _then = () => _session.StartRename(_current); // the row gets the keyboard first, then its field
        Close();
    }

    // ----- The content -----

    private void Load()
    {
        Stop();
        _reading = new CancellationTokenSource();
        Loaded = LoadAsync(_current, _reading.Token);
    }

    private async Task LoadAsync(CourseFileRow file, CancellationToken stop)
    {
        string? path = _session.Find(file);
        bool isShown = false;
        if (path is not null)
        {
            try
            {
                isShown = FilePreview.KindOf(file.Name) switch
                {
                    PreviewKind.Pdf => await PdfAsync(path, stop),
                    PreviewKind.Image => await PictureAsync(path, stop),
                    PreviewKind.Text => await TextAsync(path, stop),
                    _ => false,
                };
            }
            catch (Exception error) { Ignore(error, stop); }
        }
        if (isShown || stop.IsCancellationRequested) return;
        ImageSource? picture = null;
        if (path is not null)
        {
            try { picture = await ExplorerPictureAsync(path); }
            catch (Exception error) { Ignore(error, stop); }
        }
        if (!stop.IsCancellationRequested) ShowDetails(file, picture);
    }

    /// <summary>
    /// A damaged or protected file, one that has just gone, or a page that was being drawn when its file was closed: the readers
    /// of Windows say so with errors of many kinds, and a preview that fails is only a preview that is not there.
    /// </summary>
    private static void Ignore(Exception error, CancellationToken stop)
    {
        if (!stop.IsCancellationRequested) System.Diagnostics.Debug.WriteLine(error);
    }

    private async Task<bool> PdfAsync(string path, CancellationToken stop)
    {
        var file = await Task.Run(() => FilePreview.Hold(path));
        PdfDocument pdf;
        try { pdf = await PdfDocument.LoadFromStreamAsync(file.AsRandomAccessStream()); } // to the end, as in OpenPdf
        catch { file.Dispose(); throw; }
        if (stop.IsCancellationRequested || pdf.PageCount == 0) { file.Dispose(); return false; }
        var open = new OpenPdf(pdf, file);
        (_pdf, _shownPage) = (open, 0);
        _turning = new CancellationTokenSource();
        try { await ShowPageAsync(0, _turning.Token); }
        catch (Exception error) when (stop.IsCancellationRequested || _shownPage != 0) { Ignore(error, stop); } // the user has gone on
        catch
        {
            (_pdf, _shownPage) = (null, -1);
            open.Close();
            throw;
        }
        if (pdf.PageCount > 1 && !stop.IsCancellationRequested)
        {
            _thumbs.ItemsSource = Enumerable.Range(0, (int)pdf.PageCount).ToArray();
            _thumbs.SelectedIndex = _shownPage;
            _thumbs.Visibility = Visibility.Visible;
            _thumbColumn.Width = new GridLength(ThumbWidth + Inside);
        }
        return true;
    }

    private async Task ShowPageAsync(int index, CancellationToken stop)
    {
        if (_pdf is not { } pdf) return;
        var picture = await DrawAsync(pdf, index, PageWidth * _scale, stop);
        if (stop.IsCancellationRequested) return;
        Show(picture);
        NamePage();
    }

    private string PageName(int index) => string.Format(System.Globalization.CultureInfo.CurrentCulture, _text("QuickLookPage"), index + 1, _pdf?.PageCount ?? 1);

    /// <summary>
    /// A PDF that is open. Windows draws it on threads of its own, which a cancelled drawing leaves at work: each one goes on to
    /// its end, and the file is closed after the last. Used from the UI thread alone.
    /// </summary>
    private sealed class OpenPdf(PdfDocument document, Stream file)
    {
        private int _drawings;
        private bool _isClosed;

        public uint PageCount => document.PageCount;

        public async Task DrawAsync(int index, Func<PdfPage, Task> draw)
        {
            ObjectDisposedException.ThrowIf(_isClosed, this);
            _drawings++;
            try
            {
                using var page = document.GetPage((uint)index);
                await draw(page);
            }
            finally { if (--_drawings == 0 && _isClosed) file.Dispose(); }
        }

        public void Close()
        {
            if (_isClosed) return;
            _isClosed = true;
            if (_drawings == 0) file.Dispose();
        }
    }

    private async Task<BitmapImage> DrawAsync(OpenPdf pdf, int index, double width, CancellationToken stop)
    {
        stop.ThrowIfCancellationRequested();
        using var drawn = new InMemoryRandomAccessStream();
        double scale = _root.RasterizationScale;
        await pdf.DrawAsync(index, async page =>
        {
            var (wide, high) = FilePreview.Fit(page.Size.Width, page.Size.Height, Math.Ceiling(width * scale));
            await page.RenderToStreamAsync(drawn, new PdfPageRenderOptions { DestinationWidth = wide, DestinationHeight = high });
        });
        stop.ThrowIfCancellationRequested();
        drawn.Seek(0);
        var picture = new BitmapImage();
        await picture.SetSourceAsync(drawn);
        return picture;
    }

    private async Task<bool> PictureAsync(string path, CancellationToken stop)
    {
        using var file = await Task.Run(() => FilePreview.Open(path));
        using var source = file.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(source).AsTask(stop);
        // A photo of a phone has far more points than the screen.
        var (wide, high) = FilePreview.Fit(decoder.OrientedPixelWidth, decoder.OrientedPixelHeight, Math.Min(decoder.OrientedPixelWidth, Width * _scale * _root.RasterizationScale));
        source.Seek(0);
        var picture = new BitmapImage { DecodePixelType = DecodePixelType.Physical, DecodePixelWidth = (int)wide, DecodePixelHeight = (int)high };
        await picture.SetSourceAsync(source);
        if (stop.IsCancellationRequested) return false;
        Show(picture);
        return true;
    }

    private async Task<bool> TextAsync(string path, CancellationToken stop)
    {
        if (await Task.Run(() => FilePreview.TextAsync(path, stop), stop) is not { } text || stop.IsCancellationRequested) return false;
        _page.Content = new TextBlock
        {
            Text = text, FontFamily = new FontFamily("Cascadia Mono, Consolas"), Style = (Style)Application.Current.Resources["BbCaptionTextStyle"], Foreground = _look.Brush("Label"),
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, Margin = new Thickness(16, 12, 16, 12),
        };
        _page.ChangeView(null, 0, null, disableAnimation: true);
        return true;
    }

    private static async Task<ImageSource?> ExplorerPictureAsync(string path)
    {
        var file = await StorageFile.GetFileFromPathAsync(path);
        using var found = await file.GetThumbnailAsync(ThumbnailMode.SingleItem, 512, ThumbnailOptions.ResizeThumbnail);
        if (found is null || found.Type != ThumbnailType.Image) return null;
        var picture = new BitmapImage();
        await picture.SetSourceAsync(found);
        return picture;
    }

    private void ShowDetails(CourseFileRow file, ImageSource? picture)
    {
        var name = _look.Text(file.Name, "BodyStrong");
        var note = _look.Text(_text("QuickLookNone"), "Caption", "Secondary");
        foreach (var text in new[] { name, note }) (text.TextWrapping, text.TextAlignment, text.TextTrimming) = (TextWrapping.Wrap, TextAlignment.Center, TextTrimming.None);
        FrameworkElement image = picture is null ? FileIcon.Large(_look, file.IconKey ?? FileIcon.FromName(file.Name), _hue, 128)
            : new Image { Source = picture, MaxWidth = 320, MaxHeight = 320, Stretch = Stretch.Uniform };
        image.HorizontalAlignment = HorizontalAlignment.Center;
        _page.Content = new StackPanel { Spacing = 8, Padding = new Thickness(20), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Children = { image, name, note } };
        _page.VerticalContentAlignment = VerticalAlignment.Center;
    }

    /// <summary>A slide is seen whole. An upright page is as wide as the preview, and scrolls.</summary>
    private void Show(BitmapImage picture)
    {
        _page.Content = new Image { Source = picture, Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        _page.VerticalContentAlignment = VerticalAlignment.Center;
        Fit();
        _page.ChangeView(null, 0, null, disableAnimation: true);
    }

    private void Fit()
    {
        if (_page.Content is not Image { Source: BitmapImage picture } image) return;
        // A small picture is not blown up; a page of a PDF is as sharp as it is wide.
        image.MaxWidth = picture.PixelWidth / _root.RasterizationScale;
        image.MaxHeight = picture.PixelHeight > picture.PixelWidth ? double.PositiveInfinity : Math.Max(1, _page.ActualHeight);
    }

    // ----- The pages at the side. Only those on screen are drawn. -----

    private void SetUpThumbnails()
    {
        _thumbs.ItemContainerTransitions = null;
        // The page that is open has a frame around its picture, and no ground of its own.
        _thumbs.Resources["ListViewItemSelectionIndicatorVisualEnabled"] = false;
        foreach (string state in new[] { "", "PointerOver", "Pressed" }) _thumbs.Resources["ListViewItemBackgroundSelected" + state] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _thumbs.ItemContainerStyle = new Style(typeof(ListViewItem))
        {
            BasedOn = (Style)Application.Current.Resources["DefaultListViewItemStyle"],
            Setters = { new Setter(Control.PaddingProperty, new Thickness(4)), new Setter(FrameworkElement.MinHeightProperty, 0.0), new Setter(FrameworkElement.MinWidthProperty, 0.0), new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch) },
        };
        _thumbs.ItemTemplate = (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("<DataTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><StackPanel Spacing=\"2\"><Border BorderThickness=\"2\" CornerRadius=\"4\" MinHeight=\"42\"><Image Stretch=\"Uniform\"/></Border><TextBlock HorizontalAlignment=\"Center\"/></StackPanel></DataTemplate>");
        _thumbs.ContainerContentChanging += (_, e) =>
        {
            if (e.ItemContainer.ContentTemplateRoot is not StackPanel { Children: [Border { Child: Image image } frame, TextBlock number] }) return;
            image.Source = null;
            if (_thumbsBeingDrawn.Remove(e.ItemContainer, out var before)) before.Cancel();
            if (e.InRecycleQueue || e.Item is not int index) return;
            e.Handled = true;
            Frame(e.ItemContainer);
            (frame.Background, number.Style, number.Foreground) = (_look.OnFill, (Style)Application.Current.Resources["BbCaptionTextStyle"], _look.Brush("Secondary"));
            number.Text = (index + 1).ToString(System.Globalization.CultureInfo.CurrentCulture);
            AutomationProperties.SetName(e.ItemContainer, PageName(index));
            Thumbnails = Task.WhenAll(Thumbnails.IsCompleted ? Task.CompletedTask : Thumbnails, ThumbnailAsync(image, e.ItemContainer, index, Draws(e.ItemContainer)));
        };
        _thumbs.SelectionChanged += (_, e) =>
        {
            foreach (object page in e.RemovedItems.Concat(e.AddedItems)) if (_thumbs.ContainerFromItem(page) is SelectorItem shown) Frame(shown);
        };
        _thumbs.SelectionChanged += (_, _) => { if (_thumbs.SelectedIndex is >= 0 and var index && index != _shownPage) GoTo(index); };

        void Frame(SelectorItem container)
        {
            if (container.ContentTemplateRoot is StackPanel { Children: [Border frame, ..] }) frame.BorderBrush = _look.Brush(_thumbs.IndexFromContainer(container) == _thumbs.SelectedIndex ? "Accent" : "Hairline");
        }

        CancellationToken Draws(SelectorItem container)
        {
            var drawing = CancellationTokenSource.CreateLinkedTokenSource(_reading.Token);
            _thumbsBeingDrawn[container] = drawing;
            return drawing.Token;
        }
    }

    private async Task ThumbnailAsync(Image image, SelectorItem container, int index, CancellationToken stop)
    {
        if (_pdf is not { } pdf) return;
        try
        {
            var picture = await DrawAsync(pdf, index, ThumbWidth, stop);
            // The list may have given the row to another page in the meantime.
            if (!stop.IsCancellationRequested && _thumbs.ItemFromContainer(container) is int now && now == index) image.Source = picture;
        }
        catch (Exception error) { Ignore(error, stop); }
    }
}
