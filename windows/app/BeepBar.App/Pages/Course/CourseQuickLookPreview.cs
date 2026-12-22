#if DEBUG
using System.Numerics;
using System.Text.RegularExpressions;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private const string QuickLookSample = "Lecture 15 - Gradient descent.pdf";
    private const double QuickLookWidth = 780;
    private const double QuickLookHeight = 640;
    private readonly Grid quickLookLayer = new() { Visibility = Visibility.Collapsed };
    private ResourceDictionary? quickLookPaper;
    private bool initialQuickLook;

    private bool IsQuickLookOpen => quickLookLayer.Visibility == Visibility.Visible;

    private void AttachQuickLookLayer(Grid root)
    {
        Grid.SetRowSpan(quickLookLayer, 2);
        root.Children.Add(quickLookLayer);
    }

    private void OpenSampleQuickLook()
    {
        if (courseFilter is not long id) return;
        var course = courses[id];
        var files = CourseMaterialFixtures(course);
        if (files.FirstOrDefault(file => file.Name == QuickLookSample) is { } sample)
            OpenCourseMaterialPreview(course, sample, files, null);
    }

    private Task ShowPreviewMaterialPath(Course course, PreviewMaterialId id, FrameworkElement anchor, string command) =>
        ShowCourseMessage(anchor, command, $@"{PreviewCoursePath(course)}\{materialEdits.Folder(id)}\{materialEdits.Name(id)}");

    private void OpenCourseMaterialPreview(Course course, CourseMaterial selected, IReadOnlyList<CourseMaterial> visibleFiles,
        FrameworkElement? anchor)
    {
        if (IsQuickLookOpen || materialDialogOpen || organizeLayer.Visibility == Visibility.Visible) return;
        var files = visibleFiles.Where(file => !materialEdits.IsExcluded(MaterialId(course.CourseId, file))).ToArray();
        int index = Array.IndexOf(files, selected);
        if (index < 0) return;
        var paper = quickLookPaper ??= new ResourceDictionary { Source = new Uri("ms-appx:///Theme/QuickLookPaper.xaml") };
        var panel = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
            CornerRadius = Radius, Background = Brush("BbLayerSolidBrush"), BorderBrush = Brush("BbHairlineBrush"),
            BorderThickness = new Thickness(1), Shadow = new ThemeShadow(), Translation = new Vector3(0, 0, 24),
            TabFocusNavigation = KeyboardNavigationMode.Cycle,
        };
        AutomationProperties.SetAutomationId(panel, "quickLook");
        AutomationProperties.SetName(panel, S("quick_look_6c4cab"));
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        panel.Child = layout;

        var title = Text(string.Empty, "BbBodyStrongTextStyle");
        var subtitle = Text(string.Empty, "BbCaptionTextStyle", secondary: true);
        title.MaxWidth = 230;
        title.TextTrimming = subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(title, "quickLook.title");
        var heading = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left };
        heading.Children.Add(title);
        heading.Children.Add(subtitle);

        var commands = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right };
        var previous = IconCommand(Symbol.Back, "previous", S("previous_file_d97d25"));
        var next = IconCommand(Symbol.Forward, "next", S("next_file_81c0ab"));
        var rename = IconCommand(Symbol.Edit, "rename", S("rename_4133b8"));
        var trash = IconCommand(Symbol.Delete, "trash", S("move_to_trash_c226bf"));
        string revealLabel = culture.TwoLetterISOLanguageName == "it" ? "Mostra in Esplora file" : "Show in File Explorer";
        var reveal = IconCommand(Symbol.Folder, "reveal", revealLabel);
        var open = new Button { Content = S("open_50fe3c"), MinHeight = 32, Padding = new Thickness(10, 0, 10, 0) };
        AutomationProperties.SetAutomationId(open, "quickLook.open");
        ToolTipService.SetToolTip(open, S("open_with_default_app_3ac5d7"));
        var close = IconCommand(Symbol.Cancel, "close", S("close_c35e5c"));
        foreach (var command in new FrameworkElement[] { previous, next,
            new Border { Width = 1, Height = 20, Background = Brush("BbHairlineBrush"), Margin = new Thickness(3, 0, 3, 0) },
            rename, trash, reveal, open, close }) commands.Children.Add(command);

        var header = new Grid
        {
            MinHeight = 52, Padding = new Thickness(15, 0, 5, 0),
            BorderThickness = new Thickness(0, 0, 0, 1), BorderBrush = Brush("BbHairlineBrush"),
        };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.RowDefinitions.Add(new RowDefinition());
        header.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetColumn(commands, 1);
        header.Children.Add(heading);
        header.Children.Add(commands);
        AutomationProperties.SetAutomationId(header, "quickLook.header");
        layout.Children.Add(header);

        var body = new Grid { Background = Brush("BbFillBrush"), Padding = new Thickness(11), ColumnSpacing = 12 };
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(84) });
        body.ColumnDefinitions.Add(new ColumnDefinition());
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.RowDefinitions.Add(new RowDefinition());
        var thumbnails = new StackPanel { Spacing = 8 };
        var thumbnailScroll = new ScrollViewer { Content = thumbnails, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        AutomationProperties.SetAutomationId(thumbnailScroll, "quickLook.thumbnails");
        Grid.SetRowSpan(thumbnailScroll, 2);
        var document = new Border
        {
            Background = (Brush)paper["BbQuickLookPaperBrush"], BorderBrush = Brush("BbHairlineBrush"),
            BorderThickness = new Thickness(1), CornerRadius = (CornerRadius)Application.Current.Resources["BbRadiusControl"],
        };
        AutomationProperties.SetAutomationId(document, "quickLook.document");
        Grid.SetColumn(document, 1);
        Grid.SetRowSpan(document, 2);
        body.Children.Add(thumbnailScroll);
        body.Children.Add(document);
        Grid.SetRow(body, 1);
        layout.Children.Add(body);

        int page = 1;
        previous.Click += (_, _) => Step(-1);
        next.Click += (_, _) => Step(1);
        rename.Click += (_, _) => Rename();
        trash.Click += async (_, _) => await Trash();
        reveal.Click += async (_, _) => await ShowPath(revealLabel);
        open.Click += async (_, _) => await ShowPath(S("open_with_default_app_3ac5d7"));
        close.Click += (_, _) => Close();
        CourseMaterial File() => files[index];
        PreviewMaterialId Id() => MaterialId(course.CourseId, File());
        bool HasSlide() => File().Name == QuickLookSample;
        int Pages() => HasSlide() ? 3 : 1;
        string Position(int current, int total) => culture.TwoLetterISOLanguageName == "it" ? $"{current} di {total}" : $"{current} of {total}";
        string PageLabel(int page) => culture.TwoLetterISOLanguageName == "it" ? $"Pagina {page}" : $"Page {page}";

        void Draw()
        {
            var file = File();
            var id = Id();
            title.Text = materialEdits.Name(id);
            subtitle.Text = string.Join(" · ", new[] { course.ShortName, materialEdits.Folder(id), file.Size,
                files.Length > 1 ? Position(index + 1, files.Length) : string.Empty }.Where(value => value.Length > 0));
            previous.IsEnabled = next.IsEnabled = files.Length > 1;
            DrawDocument();
            DrawThumbnails();
        }

        void DrawDocument()
        {
            string name = title.Text;
            string folder = materialEdits.Folder(Id());
            document.Child = BuildQuickLookPage(paper, course, File(), name, folder, page,
                HasSlide(), PageLabel(page) + $" · {Position(page, Pages())}");
        }

        void DrawThumbnails()
        {
            thumbnails.Children.Clear();
            for (int i = 1; i <= Pages(); i++)
            {
                int target = i;
                var style = (CornerRadius)Application.Current.Resources["BbRadiusControl"];
                var lines = new StackPanel { Spacing = 5, Margin = new Thickness(10, 8, 8, 0) };
                foreach (double length in new[] { 38.0, 57, 48 })
                    lines.Children.Add(new Border { Width = length, Height = 3, CornerRadius = new CornerRadius(style.TopLeft / 4),
                        Background = (Brush)paper["BbQuickLookContourBrush"], HorizontalAlignment = HorizontalAlignment.Left });
                var button = new Button
                {
                    Content = lines, Padding = new Thickness(0), Height = 52, Width = 84,
                    VerticalContentAlignment = VerticalAlignment.Top, HorizontalContentAlignment = HorizontalAlignment.Left,
                    Background = (Brush)paper["BbQuickLookThumbnailBrush"], CornerRadius = style,
                    BorderBrush = Brush(target == page ? "BbAccentBrush" : "BbHairlineBrush"),
                    BorderThickness = new Thickness(target == page ? 2 : 1),
                };
                AutomationProperties.SetName(button, PageLabel(target));
                AutomationProperties.SetAutomationId(button, $"quickLook.page[{target}]");
                button.Click += (_, _) => SetPage(target, restoreFocus: true);
                var number = Text(target.ToString(culture), "BbCaptionTextStyle", secondary: true);
                number.FontSize = (double)paper["BbQuickLookCounterSize"];
                number.HorizontalAlignment = HorizontalAlignment.Center;
                var thumb = new StackPanel { Spacing = 8, Children = { button, number } };
                thumbnails.Children.Add(thumb);
            }
        }

        void SetPage(int value, bool restoreFocus = false)
        {
            int target = Math.Clamp(value, 1, Pages());
            if (page == target) return;
            page = target;
            DrawDocument();
            DrawThumbnails();
            if (restoreFocus && thumbnails.Children[page - 1] is StackPanel thumb && thumb.Children[0] is Button button)
                button.Focus(FocusState.Programmatic);
        }

        void Step(int delta)
        {
            if (files.Length < 2) return;
            index = (index + delta + files.Length) % files.Length;
            page = 1;
            Draw();
        }

        void Resize(double width, double height)
        {
            panel.Width = Math.Min(QuickLookWidth, Math.Max(0, width - 32));
            panel.Height = Math.Min(QuickLookHeight, Math.Max(0, height - 32));
            double left = (width - panel.Width) / 2;
            double top = (height - panel.Height) / 2;
            panel.Margin = new Thickness(left + Math.Clamp(left - 32, 0, 26), Math.Max(16, top - 14), 0, 0);

            bool stackedHeader = panel.Width < 595;
            Grid.SetRow(commands, stackedHeader ? 1 : 0);
            Grid.SetColumn(commands, stackedHeader ? 0 : 1);
            Grid.SetColumnSpan(commands, stackedHeader ? 2 : 1);
            commands.Spacing = panel.Width < 390 ? 2 : 6;
            commands.Margin = stackedHeader ? new Thickness(0, 4, 0, 4) : new Thickness(0);
            heading.Margin = stackedHeader ? new Thickness(0, 5, 0, 0) : new Thickness(0);
            title.MaxWidth = stackedHeader ? Math.Max(0, panel.Width - 40) : 230;

            bool compact = panel.Width < 590 || panel.Height < 400;
            thumbnails.Orientation = compact ? Orientation.Horizontal : Orientation.Vertical;
            thumbnailScroll.HorizontalScrollBarVisibility = compact ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled;
            thumbnailScroll.HorizontalScrollMode = compact ? ScrollMode.Auto : ScrollMode.Disabled;
            thumbnailScroll.VerticalScrollBarVisibility = compact ? ScrollBarVisibility.Disabled : ScrollBarVisibility.Auto;
            thumbnailScroll.VerticalScrollMode = compact ? ScrollMode.Disabled : ScrollMode.Auto;
            body.ColumnDefinitions[0].Width = new GridLength(compact ? 0 : 84);
            body.RowSpacing = compact ? 8 : 0;
            Grid.SetColumnSpan(thumbnailScroll, compact ? 2 : 1);
            Grid.SetRowSpan(thumbnailScroll, compact ? 1 : 2);
            Grid.SetColumn(document, compact ? 0 : 1);
            Grid.SetColumnSpan(document, compact ? 2 : 1);
            Grid.SetRowSpan(document, compact ? 1 : 2);
            Grid.SetRow(document, compact ? 1 : 0);
        }

        void LayerResized(object sender, SizeChangedEventArgs e) => Resize(e.NewSize.Width, e.NewSize.Height);
        void Close(bool restoreFocus = true)
        {
            quickLookLayer.SizeChanged -= LayerResized;
            quickLookLayer.Children.Clear();
            quickLookLayer.Visibility = Visibility.Collapsed;
            navigation.IsHitTestVisible = true;
            if (restoreFocus && anchor is Control control) control.Focus(FocusState.Programmatic);
        }

        void Rename()
        {
            var id = Id();
            Close(restoreFocus: false);
            if (currentView != View.Course || courseFilter != course.CourseId) SelectCourse(course.CourseId);
            BeginMaterialRename(course, id);
        }

        async Task Trash()
        {
            if (await RequestMaterialTrash(course, Id(), panel)) Close(restoreFocus: false);
        }

        Task ShowPath(string command) => ShowPreviewMaterialPath(course, Id(), panel, command);

        Button IconCommand(Symbol icon, string id, string label)
        {
            var button = new Button
            {
                Content = new FontIcon { Glyph = char.ConvertFromUtf32((int)icon),
                    FontSize = (double)Application.Current.Resources["BbTypeBodySize"] },
                Width = 32, Height = 32, Padding = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0),
            };
            AutomationProperties.SetAutomationId(button, $"quickLook.{id}");
            AutomationProperties.SetName(button, label);
            ToolTipService.SetToolTip(button, label);
            return button;
        }

        void Key(VirtualKey key, Action invoke, VirtualKeyModifiers modifiers = VirtualKeyModifiers.None,
            bool preserveButtonActivation = false)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers, ScopeOwner = panel };
            accelerator.Invoked += (_, e) =>
            {
                if (materialDialogOpen || (preserveButtonActivation
                    && FocusManager.GetFocusedElement(panel.XamlRoot) is Button focused && focused != close)) return;
                e.Handled = true;
                invoke();
            };
            panel.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
            panel.KeyboardAccelerators.Add(accelerator);
        }
        Key(VirtualKey.Left, () => Step(-1));
        Key(VirtualKey.Right, () => Step(1));
        Key(VirtualKey.PageUp, () => SetPage(page - 1));
        Key(VirtualKey.PageDown, () => SetPage(page + 1));
        Key(VirtualKey.Escape, () => Close());
        Key(VirtualKey.Space, () => Close(), preserveButtonActivation: true);
        Key(VirtualKey.Enter, async () => await ShowPath(S("open_with_default_app_3ac5d7")), preserveButtonActivation: true);
        Key(VirtualKey.R, async () => await ShowPath(revealLabel), VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu);
        Key(VirtualKey.F2, Rename);
        Key(VirtualKey.Delete, async () => await Trash());

        quickLookLayer.Background = new SolidColorBrush(Colors.Transparent);
        quickLookLayer.Visibility = Visibility.Visible;
        quickLookLayer.SizeChanged += LayerResized;
        quickLookLayer.Children.Add(panel);
        navigation.IsHitTestVisible = false;
        Draw();
        Resize(quickLookLayer.ActualWidth, quickLookLayer.ActualHeight);
        if (!capturePlayer) panel.Loaded += (_, _) => close.Focus(FocusState.Programmatic);
    }

    private FrameworkElement BuildQuickLookPage(ResourceDictionary paper, Course course, CourseMaterial file,
        string displayName, string folder, int page, bool sample, string pageLabel)
    {
        var ink = (Brush)paper["BbQuickLookInkBrush"];
        var secondary = (Brush)paper["BbQuickLookSecondaryBrush"];
        var accent = (Brush)SlidePalette[CourseColor(course)];
        var content = new StackPanel { Spacing = 16, VerticalAlignment = VerticalAlignment.Center };
        var scroll = new ScrollViewer
        {
            Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalContentAlignment = VerticalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetAutomationId(scroll, "quickLook.pageContent");
        AutomationProperties.SetName(scroll, pageLabel);
        scroll.SizeChanged += (_, e) =>
        {
            double width = e.NewSize.Width;
            double height = e.NewSize.Height;
            double sides = Math.Clamp(width * .09, 14, 60);
            double top = Math.Clamp(height * .07, 12, 40);
            content.Padding = new Thickness(sides, top, sides, top);
        };

        var kicker = PaperText($"{course.ShortName} · {folder}", "BbCaptionStrongTextStyle", accent);
        kicker.CharacterSpacing = 80;
        content.Children.Add(kicker);
        bool italian = culture.TwoLetterISOLanguageName == "it";
        string title = Regex.Replace(System.IO.Path.GetFileNameWithoutExtension(displayName), @"^Lecture \d+ - ", string.Empty);
        if (sample && page == 2) title = "Momentum";
        if (sample && page == 3) title = italian ? "Convergenza" : "Convergence";
        var heading = PaperText(title, "BbPageTitleTextStyle", ink);
        heading.FontSize = (double)paper["BbQuickLookTitleSize"];
        content.Children.Add(heading);
        if (!sample)
        {
            content.Children.Add(PaperText(string.Join(" · ", new[] { file.Size, Day(file.Date, "d MMM yyyy") }
                .Where(value => value.Length > 0)), "BbBodyTextStyle", secondary));
            content.Children.Add(PaperText(italian ? "Contenuto non disponibile nell’anteprima demo."
                : "This file’s content is unavailable in the demo.", "BbBodyTextStyle", secondary));
            return scroll;
        }

        var caption = PaperText(page switch
        {
            2 => italian ? "Il termine di momentum combina il gradiente corrente con la direzione dell’ultimo aggiornamento."
                : "The momentum term combines the current gradient with the direction of the previous update.",
            3 => italian ? "Il passo e il coefficiente di momentum determinano la velocità della discesa lungo la valle."
                : "The step size and momentum coefficient determine the speed of descent along the valley.",
            _ => italian ? "Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle."
                : "Momentum dampens oscillations in steep directions and accelerates descent along the valley.",
        }, "BbBodyTextStyle", secondary);
        caption.MaxWidth = 250;
        caption.VerticalAlignment = VerticalAlignment.Center;
        caption.HorizontalAlignment = HorizontalAlignment.Left;
        var drawing = new Viewbox { Stretch = Stretch.Uniform, StretchDirection = StretchDirection.Both,
            Child = QuickLookDiagram(paper, accent), MaxWidth = 240, HorizontalAlignment = HorizontalAlignment.Left };
        var figure = new Grid { ColumnSpacing = 20, RowSpacing = 8 };
        figure.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(.44, GridUnitType.Star) });
        figure.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(.56, GridUnitType.Star) });
        figure.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        figure.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetColumn(caption, 1);
        figure.Children.Add(drawing);
        figure.Children.Add(caption);
        figure.SizeChanged += (_, e) =>
        {
            bool narrow = e.NewSize.Width < 390;
            Grid.SetColumnSpan(drawing, narrow ? 2 : 1);
            Grid.SetColumn(caption, narrow ? 0 : 1);
            Grid.SetColumnSpan(caption, narrow ? 2 : 1);
            Grid.SetRow(caption, narrow ? 1 : 0);
            drawing.MaxWidth = narrow ? 156 : 240;
        };
        content.Children.Add(figure);
        var equation = PaperText("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)", "BbPageTitleTextStyle", ink);
        equation.FontFamily = new FontFamily("Times New Roman");
        equation.FontWeight = Microsoft.UI.Text.FontWeights.Normal;
        equation.FontStyle = Windows.UI.Text.FontStyle.Italic;
        content.Children.Add(equation);
        return scroll;

        TextBlock PaperText(string value, string style, Brush brush)
        {
            var text = Text(value, style);
            text.Foreground = brush;
            text.TextWrapping = TextWrapping.Wrap;
            return text;
        }
    }

    private static Canvas QuickLookDiagram(ResourceDictionary paper, Brush accent)
    {
        // The three contours and the two traces are the paths from the WinQuickLook mockup.
        var diagram = new Canvas { Width = 220, Height = 150 };
        foreach (var (rx, ry) in new[] { (66, 26), (46, 17), (26, 9) })
        {
            var contour = new Ellipse { Width = 2 * rx, Height = 2 * ry, Stroke = (Brush)paper["BbQuickLookContourBrush"],
                StrokeThickness = 1, RenderTransform = new RotateTransform { Angle = -18, CenterX = rx, CenterY = ry } };
            Canvas.SetLeft(contour, 150 - rx);
            Canvas.SetTop(contour, 80 - ry);
            diagram.Children.Add(contour);
        }
        diagram.Children.Add(LectureTrace((Brush)paper["BbQuickLookGuideBrush"], 1, dashed: true,
            new(30, 40), new(58, 118), new(74, 52), new(98, 104), new(112, 66), new(128, 92), new(140, 76), new(150, 80)));
        diagram.Children.Add(LectureTrace(accent, 1, dashed: false,
            new(30, 40), new(62, 96), new(96, 86), new(124, 82), new(142, 80), new(150, 80)));
        var dot = new Ellipse { Width = 7, Height = 7, Fill = accent };
        Canvas.SetLeft(dot, 146.5);
        Canvas.SetTop(dot, 76.5);
        diagram.Children.Add(dot);
        return diagram;
    }
}
#endif
