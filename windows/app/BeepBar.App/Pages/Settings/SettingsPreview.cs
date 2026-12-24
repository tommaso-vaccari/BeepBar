#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private readonly Dictionary<string, object> settingsValues = new(StringComparer.Ordinal);
    private const double TabMark = 3;
    private int settingsTab;
    private int settingsPalette;
    private bool settingsColorsOpen;
    private FrameworkElement? settingsPage;
    private Task? paletteArtworkReady;
    private static readonly string[] SettingsTabs = ["Generali", "Aspetto", "Sincronizzazione", "Lezioni", "Account", "Avanzate"];

    private FrameworkElement BuildSettingsPreview()
    {
        var root = new Grid { Margin = new Thickness(12, 0, 12, 0) };
        AutomationProperties.SetAutomationId(root, "settings.panel");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        var title = Text(S("settings_456822"), "BbPageTitleTextStyle");
        title.Margin = new Thickness(0, 0, 0, 9);
        root.Children.Add(title);
        var tabs = new Grid { ColumnSpacing = 4, RowSpacing = 4, HorizontalAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetAutomationId(tabs, "settings.tabs");
        Grid.SetRow(tabs, 1);
        root.Children.Add(tabs);
        var body = new StackPanel { Spacing = 22, Margin = new Thickness(0, 12, 0, 26) };
        var scroll = new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Grid.SetRow(scroll, 2);
        root.Children.Add(scroll);
        void Draw()
        {
            tabs.Children.Clear();
            for (int i = 0; i < SettingsTabs.Length; i++)
            {
                int index = i;
                var button = new Button
                {
                    MinHeight = 36, Padding = new Thickness(12, 4, 12, 4), BorderThickness = new Thickness(0),
                    Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    HorizontalContentAlignment = HorizontalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                };
                var name = Text(SettingsTabs[i], i == settingsTab ? "BbBodyStrongTextStyle" : "BbBodyTextStyle", secondary: i != settingsTab);
                var label = new StackPanel { Spacing = 4 };
                label.Children.Add(name);
                if (i == settingsTab) label.Children.Add(new Border { Background = Brush("BbAccentBrush"), Height = TabMark, CornerRadius = new CornerRadius((TabMark - .5) / 2) });
                button.Content = label;
                AutomationProperties.SetName(button, SettingsTabs[i]);
                AutomationProperties.SetAutomationId(button, $"settings.tab[{i}]");
                button.Click += (_, _) => { settingsTab = index; Draw(); scroll.ChangeView(null, 0, null); };
                tabs.Children.Add(button);
            }
            ArrangeTabs(root.ActualWidth);
            body.Children.Clear();
            void Group(string name, params FrameworkElement[] rows)
            {
                var group = new StackPanel { Spacing = 2 };
                var label = Text(name, "BbHeadingTextStyle");
                label.Margin = new Thickness(0, 8, 0, 10);
                group.Children.Add(label);
                foreach (var row in rows) group.Children.Add(row);
                body.Children.Add(group);
            }
            FrameworkElement Line(string name, string? detail, FrameworkElement control, bool folder = false)
            {
                var words = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                words.Children.Add(Text(name, "BbBodyStrongTextStyle"));
                if (detail is not null)
                {
                    var description = Text(detail, "BbCaptionTextStyle", secondary: true);
                    description.TextWrapping = TextWrapping.Wrap;
                    words.Children.Add(description);
                }
                var grid = new Grid { ColumnSpacing = 16, MinHeight = useLiveSettings ? 40 : 68 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                // Star: a single line takes the whole MinHeight and centers in it.
                grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                if (folder)
                {
                    var icon = OnboardingFolderIcon(24);
                    icon.VerticalAlignment = VerticalAlignment.Center;
                    grid.Children.Add(TrayRow(icon, words, null, 36));
                }
                else grid.Children.Add(words);
                control.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(control, 1);
                grid.Children.Add(control);
                grid.SizeChanged += (_, e) =>
                {
                    bool stacked = e.NewSize.Width < 440;
                    grid.ColumnSpacing = stacked ? 0 : 16;
                    grid.RowSpacing = stacked ? 8 : 0;
                    grid.ColumnDefinitions[1].Width = stacked ? new GridLength(0) : GridLength.Auto;
                    Grid.SetColumn(control, stacked ? 0 : 1);
                    Grid.SetRow(control, stacked ? 1 : 0);
                };
                return Surface(grid, "settings.row", new Thickness(18, 14, 18, 14));
            }
            FrameworkElement Toggle(string name, string? detail, bool initial)
            {
                var toggle = new ToggleSwitch { IsOn = settingsValues.TryGetValue(name, out var value) ? (bool)value : initial,
                    OnContent = "", OffContent = "", MinWidth = 48 };
                AutomationProperties.SetName(toggle, name);
                toggle.Toggled += (_, _) => settingsValues[name] = toggle.IsOn;
                return Line(name, detail, toggle);
            }
            FrameworkElement Pick(string name, string? detail, string initial, params string[] options)
            {
                var combo = new ComboBox { MinWidth = 110 };
                AutomationProperties.SetName(combo, name);
                foreach (var option in options) combo.Items.Add(option);
                combo.SelectedItem = settingsValues.TryGetValue(name, out var value) ? value : initial;
                combo.SelectionChanged += (_, _) => { if (combo.SelectedItem is string selected) settingsValues[name] = selected; };
                return Line(name, detail, combo);
            }
            FrameworkElement Segments(string name, string? detail, string initial, params string[] options)
            {
                var controls = SegmentTrack();
                string selected = name == "Corsi" ? (trayGrid ? "Griglia" : "Elenco")
                    : settingsValues.TryGetValue(name, out var value) ? (string)value : initial;
                foreach (string option in options)
                    controls.Children.Add(CourseToggle(option, selected == option, () =>
                    {
                        settingsValues[name] = option;
                        if (name == "Corsi")
                        {
                            trayGrid = option == "Griglia";
                            refreshTrayLayout?.Invoke();
                        }
                        else if (name == "Avanzamento")
                        {
                            trayProgressMode = option switch
                            {
                                "Torta" => TrayProgressMode.Pie,
                                "Nascosto" => TrayProgressMode.Hidden,
                                _ => TrayProgressMode.Histogram,
                            };
                            refreshTrayLayout?.Invoke();
                        }
                        Draw();
                    }));
                return Line(name, detail, controls);
            }
            FrameworkElement Actions(string name, string? detail, bool folder, params string[] actions)
            {
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                foreach (var action in actions)
                {
                    // Fixture actions deliberately do not access accounts, files or the network.
                    buttons.Children.Add(new Button { Content = action, IsEnabled = false });
                }
                return Line(name, detail, buttons, folder);
            }
            FrameworkElement Action(string name, string? detail, params string[] actions) => Actions(name, detail, false, actions);
            if (useLiveSettings)
            {
                body.Children.Add(LiveSettingsNotice());
                if (settingsTab is 0 or 2 or 4)
                {
                    if (liveSettingsSnapshot is { } snapshot)
                        DrawLiveSettings(snapshot, Group, Line);
                    if (settingsTab == 0)
                    {
                        Group(S("SettingsStartupPreview"), Toggle(S("open_beepbar_at_login_4b4c8a"), S("HybridSettingsExamples"), true));
                        Group(S("HybridSettingsDemoTray"),
                            Segments("Corsi", null, "Elenco", "Elenco", "Griglia"),
                            Segments("Avanzamento", null, "Istogramma", "Istogramma", "Torta", "Nascosto"));
                    }
                    return;
                }
            }
            switch (settingsTab)
            {
                case 0:
                    Group("Avvio", Toggle("Apri BeepBar al login", "Resta nell'area di notifica e controlla le novità.", true),
                        Pick("Lingua", null, "Italiano", "Italiano", "English"));
                    Group("Cartella dei materiali", Actions(@"Documenti\Polimi", "Una sottocartella per corso. Per spostarla usa «Cambia…»: spostarla in Esplora file interrompe la sincronizzazione.", true, "Mostra", "Cambia…"));
                    Group("Pannello nell'area di notifica", Segments("Corsi", null, "Elenco", "Elenco", "Griglia"),
                        Segments("Avanzamento", "Le barre e la torta usano il colore del corso; lo stato è il pallino con la parola.", "Istogramma", "Istogramma", "Torta", "Nascosto"));
                    break;
                case 1:
                    var theme = new ComboBox { MinWidth = 110 };
                    AutomationProperties.SetName(theme, "Tema");
                    AutomationProperties.SetAutomationId(theme, "settings.theme");
                    theme.Items.Add(new ComboBoxItem { Content = "Chiaro", Tag = ElementTheme.Light });
                    theme.Items.Add(new ComboBoxItem { Content = "Scuro", Tag = ElementTheme.Dark });
                    theme.Items.Add(new ComboBoxItem { Content = "Sistema", Tag = ElementTheme.Default });
                    theme.SelectedItem = theme.Items.OfType<ComboBoxItem>().First(item => Equals(item.Tag, previewTheme));
                    theme.SelectionChanged += (_, _) =>
                    {
                        if (theme.SelectedItem is ComboBoxItem { Tag: ElementTheme selected }) SelectPreviewTheme(selected);
                    };
                    Group("Tema", Line("Tema", "Chiaro, scuro o come il resto di Windows. Le miniature usano i colori della palette scelta qui sotto.", theme));
                    Group("Palette", BuildPaletteCards(Draw));
                    var expand = new Button { Content = settingsColorsOpen ? "Nascondi i corsi" : "Mostra i corsi" };
                    expand.Click += (_, _) => { settingsColorsOpen = !settingsColorsOpen; Draw(); };
                    Group("Colori dei corsi", Line("Colori dei corsi", "Dieci colori per palette: cambiando palette i corsi li seguono e le tue scelte restano.", expand));
                    if (settingsColorsOpen)
                        foreach (var id in courses.Keys) Group(CourseName(id), Pick("Colore " + id, null, "Palette", "Palette", "Blu", "Viola", "Verde", "Rosa"));
                    break;
                case 2:
                    Group("Quando", Pick("Controlla le novità", "Ultima sincronizzazione oggi alle 10:42. Sincronizza ora con Ctrl+R.", "Ogni ora", "Ogni ora", "Ogni 30 minuti", "Manuale"),
                        Toggle("Risparmio dati", "Su hotspot o rete a consumo aspetto il Wi-Fi per i file grandi.", false),
                        Toggle("Notifiche", "Materiali nuovi, scelte da fare, accesso scaduto, piattaforma non raggiungibile.", true));
                    Group("Corsi", Action("Elenco dei corsi", "Preso da WeBeep oggi alle 9:10 · 4 sincronizzati, 2 no. Togli o riattiva un corso con il tasto destro nella barra laterale.", "Aggiorna i corsi"),
                        Action("File esclusi", "2 file che hai spostato nel Cestino: non vengono più scaricati.", "Mostra…"),
                        Action("Organizzazione delle cartelle", "Organizzazione predefinita", "Organizza…"));
                    break;
                case 3:
                    Group("Registrazioni", Toggle("Mostra le lezioni registrate", "Serve l'accesso Polimi (vedi Account). Senza, BeepBar sincronizza solo i materiali.", true),
                        Pick("Segna come fatta oltre il", "Le lezioni che segni «In aula» contano sempre come fatte.", "90%", "75%", "80%", "90%", "100%"));
                    Group("Player", Pick("Velocità predefinita", null, "1,5×", "1×", "1,25×", "1,5×", "2×"),
                        Pick("Audio migliorato", "Livella la voce del docente o la isola dal rumore dell'aula. Usa ffmpeg, già installato.", "Voce livellata", "Disattivato", "Voce livellata", "Isola voce"),
                        Pick("Salti con ← →", null, "10 secondi", "5 secondi", "10 secondi", "30 secondi"),
                        Toggle("Mostra nei controlli multimediali", "Play, pausa e titolo della lezione nei controlli multimediali di Windows.", true));
                    break;
                case 4:
                    Group("WeBeep · materiali", Action("Fabio Zorloni", "Collegato · fabio.zorloni@mail.polimi.it", "Verifica", "Esci"));
                    Group("Polimi · registrazioni delle lezioni", Action("Accesso Polimi", "Scade tra 7 giorni. Quando scade le lezioni restano, ma per riprodurle devi accedere di nuovo.", "Accedi di nuovo"),
                        Action("Email del Politecnico", "Per riconoscere i corsi delle registrazioni.", "Modifica…"));
                    Group("Dati di studio", Action("Lezioni fatte, watchlist e posizioni nei video", "Restano solo su questo PC.", "Dimentica…"));
                    break;
                case 5:
                    Group("Aggiornamenti", Action("BeepBar 2.4", "Ultimo controllo oggi alle 9:00 · sei aggiornato.", "Cerca aggiornamenti…"),
                        Toggle("Installa gli aggiornamenti da solo", null, true));
                    Group("Riga di comando", Action("Comando «beepbar»", "Sincronizza e controlla lo stato da PowerShell: beepbar sync, beepbar status.", "Installa il comando"));
                    Group("Privacy", Action("L'accesso resta su questo PC, cifrato da Windows", "BeepBar parla solo con WeBeep e Polimi. Nessuna statistica d'uso.", "Informativa sulla privacy"),
                        Toggle("Sposta anche i file con le tue note", "«I tuoi file» restano comunque dove li hai messi.", false));
                    break;
            }
        }
        void ArrangeTabs(double width)
        {
            int columns = width >= 585 ? 6 : width >= 435 ? 3 : 2;
            if (tabs.ColumnDefinitions.Count != columns)
            {
                tabs.ColumnDefinitions.Clear();
                tabs.RowDefinitions.Clear();
                for (int i = 0; i < columns; i++)
                    tabs.ColumnDefinitions.Add(new ColumnDefinition { Width = columns == 6 ? GridLength.Auto : new GridLength(1, GridUnitType.Star) });
                for (int i = 0; i < SettingsTabs.Length / columns; i++)
                    tabs.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }
            for (int i = 0; i < tabs.Children.Count; i++)
            {
                var tab = (FrameworkElement)tabs.Children[i];
                Grid.SetColumn(tab, i % columns);
                Grid.SetRow(tab, i / columns);
            }
        }
        root.SizeChanged += (_, e) => ArrangeTabs(e.NewSize.Width);
        Draw();
        if (useLiveSettings) liveSettingsLoad ??= LoadLiveSettings(Draw);
        return root;
    }
    private Grid BuildPaletteCards(Action redraw)
    {
        (string Name, string? Artwork, string Detail)[] palettes =
        [
            ("Politecnico", "politecnico", "Blu d’ateneo e cielo lombardo"),
            ("Classica", "classica", "Grafite sobrio, come Windows"),
            ("Carta", "carta", "Avorio caldo e terracotta"),
            ("Nebbia", "nebbia", "Ardesia fredda, quieta e tecnica"),
            ("Nitido", "nitido", "Neutri puliti, contrasto alto"),
            ("Aurora", "aurora", "Pastelli lilla, pesca e menta"),
            ("Personalizzata", null, "Scegli accento, neutri e sfondo"),
        ];
        var cards = new Grid { ColumnSpacing = 12, RowSpacing = 12 };
        var artworkLoads = new List<Task>();
        AutomationProperties.SetAutomationId(cards, "settings.palette");
        for (int i = 0; i < palettes.Length; i++)
        {
            int index = i;
            var (name, artwork, detail) = palettes[i];
            var labels = new StackPanel { Spacing = 6 };
            var thumbnail = new Border
            {
                Height = 96, CornerRadius = Radius, Background = Brush("BbFill2Brush"),
                BorderThickness = new Thickness(1), BorderBrush = Brush("BbHairlineBrush"),
            };
            if (artwork is null)
            {
                thumbnail.Child = new FontIcon
                {
                    Glyph = "\uE710", FontSize = (double)Application.Current.Resources["BbTypeDialogTitleSize"], Foreground = Brush("BbSecondaryBrush"),
                };
            }
            else
            {
                var artReady = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var source = new SvgImageSource();
                source.Opened += (_, _) => artReady.TrySetResult();
                source.OpenFailed += (_, _) => artReady.TrySetException(new InvalidOperationException($"Could not load palette artwork {artwork}."));
                artworkLoads.Add(artReady.Task);
                source.UriSource = new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "SettingsPalettes", $"{artwork}.svg"));
                thumbnail.Child = new Image
                {
                    Source = source,
                    Stretch = Stretch.UniformToFill,
                };
            }
            var preview = new Grid { Children = { thumbnail } };
            if (settingsPalette == index)
            {
                const double mark = 18;
                preview.Children.Add(new Border
                {
                    Width = mark, Height = mark, CornerRadius = new CornerRadius(mark / 2), Margin = new Thickness(6),
                    HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                    Background = Brush("BbAccentBrush"),
                    Child = new FontIcon { Glyph = "\uE73E", FontSize = (double)Application.Current.Resources["BbTypeCaptionSize"], Foreground = Brush("BbOnAccentBrush") },
                });
            }
            labels.Children.Add(preview);
            labels.Children.Add(Text(name, "BbBodyStrongTextStyle"));
            var caption = Text(detail, "BbCaptionTextStyle", secondary: true);
            caption.TextWrapping = TextWrapping.Wrap;
            labels.Children.Add(caption);
            var card = new ToggleButton
            {
                Content = labels, IsChecked = settingsPalette == index,
                BorderThickness = new Thickness(2),
                BorderBrush = Brush(settingsPalette == index ? "BbAccentBrush" : "BbHairlineBrush"),
                HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Top,
                Padding = new Thickness(6), CornerRadius = Radius, Background = Brush("BbSurfaceBrush"),
            };
            foreach (string state in new[] { "", "PointerOver", "Pressed" })
            {
                card.Resources[$"ToggleButtonBackgroundChecked{state}"] = Brush("BbSurfaceBrush");
                card.Resources[$"ToggleButtonBorderBrushChecked{state}"] = Brush("BbAccentBrush");
            }
            AutomationProperties.SetName(card, name);
            card.Click += (_, _) => { settingsPalette = index; redraw(); };
            cards.Children.Add(card);
        }
        paletteArtworkReady = Task.WhenAll(artworkLoads);

        int visibleColumns = 0;
        void Arrange(double width)
        {
            int columns = Math.Clamp((int)(width + cards.ColumnSpacing) / 160, 1, 4);
            if (visibleColumns == columns) return;
            visibleColumns = columns;
            cards.ColumnDefinitions.Clear();
            cards.RowDefinitions.Clear();
            for (int i = 0; i < columns; i++) cards.ColumnDefinitions.Add(new ColumnDefinition());
            for (int i = 0; i < palettes.Length; i += columns)
                cards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            for (int i = 0; i < cards.Children.Count; i++)
            {
                var card = (FrameworkElement)cards.Children[i];
                Grid.SetColumn(card, i % columns);
                Grid.SetRow(card, i / columns);
            }
        }
        cards.SizeChanged += (_, e) => Arrange(e.NewSize.Width);
        Arrange(640);
        return cards;
    }
}
#endif
