using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace BeepBar.App;

/// <summary>A dialog of the boards' 640: a header, a body that scrolls and the buttons under it, which stay in sight.</summary>
internal sealed class Sheet
{
    private const double Width = 640, Edge = 24, Line = 1;
    private readonly Grid _layout = new() { RowDefinitions = { new() { Height = GridLength.Auto }, new() { Height = new GridLength(1, GridUnitType.Star) }, new() { Height = GridLength.Auto } } };
    private readonly Grid _buttons = new() { ColumnSpacing = 8 };
    private readonly ScrollViewer _scroll;
    private Button? _default;
    private XamlRoot? _root;

    public ContentDialog Dialog { get; }
    public Look Look { get; }
    public StackPanel Body { get; } = new() { Spacing = 12, Padding = new Thickness(Edge, 0, Edge, 20) };

    public Sheet(Look look, string id, string name, FrameworkElement header)
    {
        Look = look;
        Dialog = new ContentDialog { Background = look.Brush(look.IsDark ? "Surface2" : "LayerSolid"), BorderBrush = look.Brush("Hairline"), Content = _layout };
        // WinUI stops a dialog at 548 x 756 and pads it: here the buttons have a ground of their own, up to the edges.
        Dialog.Resources["ContentDialogMaxWidth"] = Width;
        Dialog.Resources["ContentDialogMaxHeight"] = 4000.0;
        Dialog.Resources["ContentDialogTopOverlay"] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Dialog.Resources["ContentDialogPadding"] = new Thickness(0);
        AutomationProperties.SetName(Dialog, name);
        AutomationProperties.SetAutomationId(_layout, id);

        header.Margin = new Thickness(Edge, 28, Edge, 12);
        _scroll = new ScrollViewer { Content = Body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var footer = new Border { Child = _buttons, Background = look.Brush("Fill2"), BorderBrush = look.Brush("Hairline"), BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(Edge) };
        AutomationProperties.SetAutomationId(footer, "dialog.sheet.actions");
        Add(header, 0);
        Add(_scroll, 1);
        Add(footer, 2);
        _layout.KeyDown += (_, e) =>
        {
            // Enter confirms, as in any dialog, unless it is on a button or in a field that has its own answer.
            // One press is one answer: a key held down would go on through the next step before anyone has read it.
            if (e.Key != VirtualKey.Enter || e.Handled || e.KeyStatus.WasKeyDown || _default is not { IsEnabled: true } button || e.OriginalSource is Button or TextBox) return;
            e.Handled = true;
            new ButtonAutomationPeer(button).Invoke();
        };
        _layout.Loaded += (_, _) =>
        {
            _root = _layout.XamlRoot;
            _root.Changed += Fit;
        };
        _layout.Unloaded += (_, _) => { if (_root is not null) _root.Changed -= Fit; };

        void Add(FrameworkElement part, int row)
        {
            Grid.SetRow(part, row);
            _layout.Children.Add(part);
        }
    }

    /// <summary>The same width at every step, and never more than the window has.</summary>
    public void Fit(XamlRoot root) => (_layout.Width, _layout.MaxHeight) = (Math.Min(Width, root.Size.Width - 2 * Edge) - 2 * Line, Math.Max(200, root.Size.Height - 2 * Edge));
    private void Fit(XamlRoot root, XamlRootChangedEventArgs e) => Fit(root);

    /// <summary>The buttons from the left: the first is the answer that goes on.</summary>
    /// <param name="equal">How many share the width; the others are as wide as their text.</param>
    public void Buttons(int equal, params Button[] buttons)
    {
        _buttons.Children.Clear();
        _buttons.ColumnDefinitions.Clear();
        for (int i = 0; i < buttons.Length; i++)
        {
            _buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = i < equal ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
            buttons[i].HorizontalAlignment = HorizontalAlignment.Stretch;
            AutomationProperties.SetAutomationId(buttons[i], $"dialog.sheet.button[{buttons.Length - 1 - i}]"); // the boards count from the right
            Grid.SetColumn(buttons[i], i);
            _buttons.Children.Add(buttons[i]);
        }
        _default = buttons[0];
    }

    public static Button Command(string title, Action click, bool primary = false, bool enabled = true)
    {
        var button = new Button { Content = new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center }, MinHeight = 32, IsEnabled = enabled };
        if (primary) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        AutomationProperties.SetName(button, title);
        button.Click += (_, _) => click();
        return button;
    }

    /// <summary>A button that asks once more. A second dialog cannot open over this one, so the question is beside the button.</summary>
    public Button Asking(string title, string question, string detail, string answer, Action click, bool primary = false, bool enabled = true)
    {
        var flyout = new Flyout { Placement = FlyoutPlacementMode.Top };
        var confirm = Command(answer, () => { flyout.Hide(); click(); }, primary: true);
        AutomationProperties.SetAutomationId(confirm, "dialog.confirm");
        flyout.Content = new StackPanel { Spacing = 8, MaxWidth = 320, Children = { Text(question, "BodyStrong"), Text(detail, "Body", "Secondary"), confirm } };
        var button = Command(title, () => { }, primary, enabled);
        button.Flyout = flyout;
        return button;
    }

    /// <summary>Text that goes on in the next line.</summary>
    public TextBlock Text(string text, string style, string ink = "Label")
    {
        var block = Look.Text(text, style, ink);
        (block.TextWrapping, block.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        return block;
    }

    public TextBlock Heading(string text)
    {
        var heading = Text(text, "DialogTitle");
        AutomationProperties.SetAutomationId(heading, "dialog.sheet.title");
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level1);
        return heading;
    }

    public static InfoBar Problem(string message) => new() { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Message = message };

    public StackPanel Waiting(string text) => Look.Line(8, new ProgressRing { Width = 20, Height = 20, MinWidth = 0, MinHeight = 0 }, Text(text, "Body", "Secondary"));

    // ----- The keyboard. What is drawn again would lose it. -----

    /// <summary>What has the keyboard in this sheet, by its automation id.</summary>
    public string? Focused() => Find(element => ReferenceEquals(element, _layout.XamlRoot is { } root ? FocusManager.GetFocusedElement(root) : null)) is { } focused ? AutomationProperties.GetAutomationId(focused) : null;

    /// <summary>Gives the keyboard to the first of <paramref name="ids"/> that can have it. False when none can: then it is on the default button.</summary>
    public bool Focus(params string?[] ids)
    {
        if (_layout.XamlRoot is null) return false;
        _layout.UpdateLayout();
        foreach (string? id in ids)
            if (id is { Length: > 0 } && Find(element => AutomationProperties.GetAutomationId(element) == id) is Control { IsEnabled: true } same && same.Focus(FocusState.Programmatic)) return true;
        if (_default is { IsEnabled: true } go) go.Focus(FocusState.Programmatic);
        else (FocusManager.FindFirstFocusableElement(_layout) as Control)?.Focus(FocusState.Programmatic);
        return false;
    }

    /// <summary>Narrator says it, wherever the keyboard is.</summary>
    public void Say(string words) => FrameworkElementAutomationPeer.CreatePeerForElement(Dialog)
        .RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent, words, "dialog.sheet");

    public void ScrollToTop() => _scroll.ChangeView(null, 0, null, disableAnimation: true);

    private DependencyObject? Find(Func<DependencyObject, bool> wanted) => Look.Below(_layout).FirstOrDefault(wanted);
}

/// <summary>Makes the rows of an ItemsRepeater, which has only the ones in sight.</summary>
internal sealed partial class RowFactory(Func<object, UIElement> make) : IElementFactory
{
    // A repeater never lets go of an element it had: the frame of a row that went out of sight takes the next one.
    private readonly Stack<Border> _free = [];

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        var frame = _free.TryPop(out var free) ? free : new Border();
        frame.Child = make(args.Data);
        return frame;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        var frame = (Border)args.Element;
        frame.Child = null;
        _free.Push(frame);
    }
}
