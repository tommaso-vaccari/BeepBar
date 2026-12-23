using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace BeepBar.App;

/// <summary>The settings (#486): one tab at a time, each a list of cards.</summary>
internal sealed partial class SettingsView : UserControl
{
    private const double RowHeight = 68, Gap = 3, TileWidth = 236, PictureWidth = 224, PictureHeight = 126;

    private readonly SettingsSession _session;
    private readonly Func<string, string> _text;
    private readonly SelectorBar _tabs = new() { Margin = new Thickness(20, 2, 20, 4) };
    private readonly StackPanel _body = new() { Spacing = Gap, Padding = new Thickness(32, 4, 32, 24) };
    private Look _look;
    private readonly Dictionary<Palette, Look.Swatches> _palettes = [];
    private SettingsPage? _shown;
    /// <summary>What makes the controls show a choice that was made elsewhere, such as in the panel.</summary>
    private Action<SettingsPage>? _follow;
    private int _rows;
    private Button? _choose;

    public SettingsView(SettingsSession session, Func<string, string> text)
    {
        (_session, _text, _look) = (session, text, Look.Of(this));
        foreach (var (tab, key) in new[] { (SettingsTab.General, "general_f38b54"), (SettingsTab.Look, "appearance_7c05a2"), (SettingsTab.Account, "account_ea4b7f") })
        {
            var item = new SelectorBarItem { Text = text(key), Tag = tab };
            AutomationProperties.SetAutomationId(item, $"settings.tab[{(int)tab}]");
            _tabs.Items.Add(item);
        }
        AutomationProperties.SetName(_tabs, text("settings_456822"));
        _tabs.SelectionChanged += (bar, _) => { if (bar.SelectedItem?.Tag is SettingsTab tab && tab != _shown?.Tab) _session.Show(tab); };
        AutomationProperties.SetAutomationId(_body, "settings.body");
        var scroll = new ScrollViewer { Content = _body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 1);
        Content = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() }, Children = { _tabs, scroll } };

        ActualThemeChanged += (_, _) => { if (_shown is { } page) Draw(page, redraw: true); };
        // Not here: only a page that is in the window knows the window's theme, and would draw everything twice.
        Loading += (_, _) => { if (_shown is null) session.Open(page => Draw(page, redraw: false)); };
    }

    /// <summary>The controls keep what the user does to them; only another tab, another text or other colours make them again.</summary>
    private void Draw(SettingsPage page, bool redraw)
    {
        var before = _shown;
        _shown = page;
        _tabs.SelectedItem = _tabs.Items[(int)page.Tab];
        if (!redraw && before is not null && before with { Options = page.Options } == page && before.Options with { Panel = page.Options.Panel, Theme = page.Options.Theme, Palette = page.Options.Palette } == page.Options)
        {
            _follow?.Invoke(page);
            return;
        }
        // The control that made the change is made again too: the keyboard stays on it.
        var focused = _session.IsActive && XamlRoot is not null ? FocusManager.GetFocusedElement(XamlRoot) as Control : null;
        string? id = focused is not null && Look.Below(_body).Contains(focused) ? AutomationProperties.GetAutomationId(focused) : null;
        var state = focused?.FocusState ?? FocusState.Unfocused;
        _look = Look.Of(this);
        _body.Children.Clear();
        (_rows, _follow) = (0, null);
        if (page.Tab == SettingsTab.General) General(page);
        else if (page.Account is { } account) Account(account);
        else Appearance(page);
        // Narrator says what became of the folder just picked.
        if (page.Tab == SettingsTab.General && before?.Tab == page.Tab && (before.Folder, before.FolderDetail) != (page.Folder, page.FolderDetail))
            FrameworkElementAutomationPeer.CreatePeerForElement(_choose!).RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, $"{page.Folder}. {page.FolderDetail}", "settings.folder");
        if (string.IsNullOrEmpty(id)) return;
        UpdateLayout();
        var controls = Look.Below(_body).OfType<Control>().Where(control => control.IsEnabled).ToLookup(AutomationProperties.GetAutomationId);
        // Opening at login has two controls, and only one of them can be used.
        bool login = id is "settings.toggle[0]" or "settings.login.windows";
        var next = controls[id].Concat(login ? controls["settings.toggle[0]"].Concat(controls["settings.login.windows"]) : []).FirstOrDefault() ?? (Control)_tabs.SelectedItem;
        next.Focus(state == FocusState.Unfocused ? FocusState.Programmatic : state);
    }

    // ----- General -----

    private void General(SettingsPage page)
    {
        Title("SettingsStartup");
        var login = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0, IsOn = page.Options.Login == LoginItemStatus.Enabled, IsEnabled = page.Options.CanChangeLogin && !page.LoginNeedsWindows };
        AutomationProperties.SetName(login, _text("open_beepbar_at_login_4b4c8a"));
        AutomationProperties.SetAutomationId(login, "settings.toggle[0]");
        AutomationProperties.SetHelpText(login, page.LoginDetail);
        login.Toggled += (_, _) =>
        {
            bool isOn = _shown!.Options.Login == LoginItemStatus.Enabled;
            if (login.IsOn == isOn) return;
            _session.SetLogin(login.IsOn);
            login.IsOn = _shown.Options.Login == LoginItemStatus.Enabled; // a refusal turns it back
        };
        Card("open_beepbar_at_login_4b4c8a", page.LoginDetail, page.LoginNeedsWindows ? Look.Line(12, Button("SettingsOpenWindows", "settings.login.windows", _session.OpenWindowsStartup), login) : login);

        Title("materials_folder_2802cb");
        var choose = Button(page.Folder is null ? "choose_folder_73a02e" : "change_1a6c2e", "settings.folder.choose", _session.ChooseFolder);
        AutomationProperties.SetHelpText(choose, page.FolderDetail);
        _choose = choose;
        var folder = Card(null, page.FolderDetail, page.Folder is null ? choose : Look.Line(8, Button("show_fe2dfe", "settings.folder.show", _session.ShowFolder), choose), page.Folder ?? _text("no_folder_chosen_2e61c6"));
        ToolTipService.SetToolTip(folder, page.FolderPath);

        Title("SettingsPanel");
        Card("courses_e69edf", null, Choice("courses_e69edf", "settings.segment[0]", page => page.Options.Panel.Grid ? 1 : 0, index => _session.SetPanel(_shown!.Options.Panel with { Grid = index == 1 }), "list_ead496", "grid_a1b9db"));
        Card("progress_bd7c8a", _text("bars_and_pie_use_the_course_colour_the_state_is_3fc3df"), Choice("progress_bd7c8a", "settings.segment[1]", page => (int)page.Options.Panel.Progress,
            index => _session.SetPanel(_shown!.Options.Panel with { Progress = (PanelProgress)index }), "histogram_07b86a", "pie_23fe3d", "hidden_6b2a16"));
    }

    // ----- Account -----

    private void Account(SettingsAccount account)
    {
        Title(null, string.Format(_text("materials_b71c50"), account.Platform));
        var signOut = account.CanSignOut ? Button("sign_out_362571", "settings.account.signOut", ConfirmSignOut) : null;
        Button? signIn = null;
        if (account.SignIn is { } label)
        {
            signIn = new Button { Content = label, Style = (Style)Application.Current.Resources["AccentButtonStyle"], IsEnabled = !account.IsBusy };
            AutomationProperties.SetAutomationId(signIn, "settings.account.signIn");
            signIn.Click += (_, _) => _session.SignIn();
        }
        if (signOut is not null) signOut.IsEnabled = !account.IsBusy;
        var busy = account.IsBusy ? new ProgressRing { Width = 20, Height = 20, MinWidth = 0, MinHeight = 0 } : null;
        var dot = Look.Dot(8, _look.Brush(account.State switch { AccountState.Connected => "Ok", AccountState.Expired => "Warn", _ => "Tertiary" }));
        var picture = new PersonPicture { Width = 40, Height = 40, Initials = account.State == AccountState.NotConnected ? "" : ShellModelBuilder.Initials(account.Name) };
        AutomationProperties.SetAccessibilityView(picture, AccessibilityView.Raw);
        Card(null, account.Detail, Look.Line(12, busy, signOut, signIn), account.Name, picture, dot);
    }

    private async void ConfirmSignOut()
    {
        if (_shown?.Account is not { } account) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme,
            Title = string.Format(_text("sign_out_of_the_account_7ab7f0"), account.Platform),
            Content = new TextBlock { Text = _text("SettingsSignOutDetail"), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = _text("sign_out_a08d90"), CloseButtonText = _text("cancel_60cfce"), DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "settings.account.confirm");
        try { if (await dialog.ShowAsync() == ContentDialogResult.Primary) _session.SignOut(); }
        catch (System.Runtime.InteropServices.COMException error) { System.Diagnostics.Debug.WriteLine(error); } // another dialog is open
    }

    // ----- Appearance -----

    private void Appearance(SettingsPage page)
    {
        if (_palettes.Count == 0) foreach (var palette in Enum.GetValues<Palette>()) _palettes[palette] = new Look.Swatches(palette);
        var themes = Tiles("theme_11ef4f", "settings.theme", page => (int)page.Options.Theme, index => _session.SetTheme((ShellTheme)index), Enum.GetValues<ShellTheme>().Select(theme =>
        {
            string name = _text(theme switch { ShellTheme.Light => "light_ed9da6", ShellTheme.Dark => "dark_3854a6", _ => "automatic_0d46e3" });
            var label = _look.Text(name, "Body");
            label.HorizontalAlignment = HorizontalAlignment.Center;
            return (name, (FrameworkElement)new StackPanel { Width = 106, Spacing = 4, Children = { Picture(_palettes[page.Options.Palette], theme, 106, 60), label } });
        }));
        Card("theme_11ef4f", _text("SettingsThemeDetail"), themes);

        Title("palette_d22892");
        _body.Children.Add(Tiles("palette_d22892", "settings.palette", page => (int)page.Options.Palette, index => _session.SetPalette((Palette)index), _palettes.Select(entry =>
        {
            // The names are the same in every language, but for one.
            string name = entry.Key == Palette.Classica ? _text("classic_c4f52c") : entry.Key.ToString(), detail = _text(entry.Key == Palette.Carta ? "warm_ivory_and_terracotta_9aaf1b" : $"SettingsPalette{entry.Key}");
            var title = Look.Line(8, _look.Text(name, "BodyStrong"), entry.Key == default ? _look.Text(_text("SettingsPaletteDefault"), "Caption", "Secondary") : null);
            var words = new StackPanel { Spacing = 2, Margin = new Thickness(4, 6, 4, 4), Children = { title, _look.Text(detail, "Caption", "Secondary") } };
            return ($"{name}, {detail}", (FrameworkElement)new StackPanel { Width = PictureWidth, Children = { Picture(entry.Value, ShellTheme.System, PictureWidth, PictureHeight), words } });
        })));
        var note = _look.Text(_text("blue_is_reserved_for_new_status_colours_always_c_083876"), "Caption", "Secondary");
        (note.TextWrapping, note.Margin) = (TextWrapping.Wrap, new Thickness(0, 24, 0, 0));
        _body.Children.Add(note);
    }

    /// <summary>The window in small. With the theme of Windows its lower right half is dark.</summary>
    private static Border Picture(Look.Swatches palette, ShellTheme theme, double width, double height)
    {
        var canvas = new Canvas { Width = width, Height = height };
        double side = width * .24, top = height * .16, bar = Math.Max(2, height * .03);
        Window(theme == ShellTheme.Dark ? palette.Dark : palette.Light);
        if (theme == ShellTheme.System)
        {
            // Only the page shows on this side: the navigation stays in the light half.
            Fill(palette.Dark.Layer, new(width, 0), new(width, height), new(0, height));
            Box(palette.Dark.Course(1), width * .62, height * .5, width * .3, bar);
            Box(palette.Dark.Accent, width * .7, height * .74, width * .22, height * .1);
        }
        return new Border { Child = canvas, Width = width, Height = height, CornerRadius = Look.SmallRadius, Background = (theme == ShellTheme.Dark ? palette.Dark : palette.Light).Mica };

        void Window(Look.Swatch colors)
        {
            Fill(colors.Layer, new(side, top), new(width, top), new(width, height), new(side, height));
            for (int i = 0; i < 4; i++)
            {
                Box(colors.Course(i), width * .04, top + height * (.14 + .14 * i), bar * 1.6, bar * 1.6);
                Box(colors.Line, width * .09, top + height * (.15 + .14 * i), side * .5, bar);
            }
            Box(colors.Label, side + width * .05, top + height * .1, width * .16, bar * 1.4);
            for (int i = 0; i < 2; i++) Box(colors.Line, side + width * .05, top + height * (.24 + .12 * i), width * .3, bar);
            if (theme != ShellTheme.System) Box(colors.Accent, width * .7, height * .74, width * .22, height * .1);
        }

        void Box(Brush brush, double x, double y, double w, double h)
        {
            var box = new Rectangle { Width = w, Height = h, RadiusX = h / 2, RadiusY = h / 2, Fill = brush };
            Canvas.SetLeft(box, x);
            Canvas.SetTop(box, y);
            canvas.Children.Add(box);
        }

        void Fill(Brush brush, params Point[] corners)
        {
            var points = new PointCollection();
            foreach (var corner in corners) points.Add(corner);
            canvas.Children.Add(new Polygon { Points = points, Fill = brush });
        }
    }

    /// <summary>Pictures to choose one from.</summary>
    private GridView Tiles(string name, string id, Func<SettingsPage, int> chosen, Action<int> choose, IEnumerable<(string Name, FrameworkElement Content)> tiles)
    {
        var grid = new GridView { SelectionMode = ListViewSelectionMode.Single, IsMultiSelectCheckBoxEnabled = false, ItemContainerTransitions = null, Margin = new Thickness(-4, 0, 0, -12) };
        ScrollViewer.SetVerticalScrollMode(grid, ScrollMode.Disabled); // the page scrolls
        foreach (var (label, content) in tiles)
        {
            var item = new GridViewItem { Content = content, Padding = new Thickness(6), Margin = new Thickness(4, 0, 8, 12), Background = _look.Brush("Surface"), CornerRadius = Look.Radius };
            AutomationProperties.SetName(item, label);
            AutomationProperties.SetAutomationId(item, $"{id}[{grid.Items.Count}]");
            grid.Items.Add(item);
        }
        AutomationProperties.SetName(grid, _text(name));
        AutomationProperties.SetAutomationId(grid, id);
        grid.SelectedIndex = chosen(_shown!);
        grid.SelectionChanged += (_, _) =>
        {
            // Ctrl and a click take the selection away, and one of them is always in use.
            if (grid.SelectedIndex < 0) grid.SelectedIndex = chosen(_shown!);
            else if (grid.SelectedIndex != chosen(_shown!)) choose(grid.SelectedIndex);
        };
        _follow += page => grid.SelectedIndex = chosen(page);
        return grid;
    }

    // ----- Parts -----

    private void Title(string? key, string? name = null)
    {
        var title = _look.Text(name ?? _text(key!), "BodyStrongLarge");
        title.Margin = new Thickness(0, _body.Children.Count == 0 ? 8 : 24, 0, 8);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        _body.Children.Add(title);
    }

    private Border Card(string? key, string? detail, FrameworkElement? control, string? name = null, FrameworkElement? leading = null, FrameworkElement? dot = null)
    {
        var words = new StackPanel { Children = { _look.Text(name ?? _text(key!), "Body") } };
        if (detail is not null)
        {
            var text = _look.Text(detail, "Caption", "Secondary");
            text.TextWrapping = TextWrapping.Wrap;
            words.Children.Add(dot is null ? text : Look.Row(8, dot, text, null));
        }
        var card = new Border
        {
            Child = Look.Row(16, leading, words, control), MinHeight = RowHeight, Padding = new Thickness(18, 10, 18, 10), CornerRadius = Look.SmallRadius,
            Background = _look.Brush("Surface"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(card, $"settings.row[{_rows++}]");
        _body.Children.Add(card);
        return card;
    }

    private Button Button(string key, string id, Action click)
    {
        var button = new Button { Content = _text(key) };
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => click();
        return button;
    }

    private SelectorBar Choice(string name, string id, Func<SettingsPage, int> chosen, Action<int> choose, params string[] keys)
    {
        var bar = new SelectorBar();
        foreach (string key in keys) bar.Items.Add(new SelectorBarItem { Text = _text(key) });
        AutomationProperties.SetName(bar, _text(name));
        AutomationProperties.SetAutomationId(bar, id);
        bar.SelectedItem = bar.Items[chosen(_shown!)];
        bar.SelectionChanged += (_, _) => { if (bar.Items.IndexOf(bar.SelectedItem) is >= 0 and var index && index != chosen(_shown!)) choose(index); };
        _follow += page => bar.SelectedItem = bar.Items[chosen(page)];
        return bar;
    }
}
