#if DEBUG
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace BeepBar.App;

internal sealed partial class HomePreview
{
    private enum TrayStatus { Ready, Syncing, Cancelling, Offline, Saver }

    private TrayStatus trayStatus;

    private static TrayStatus TrayStatusForBoard(string? board) => board switch
    {
        "WinTraySyncing" => TrayStatus.Syncing,
        "WinTrayOffline" => TrayStatus.Offline,
        "WinTraySaver" => TrayStatus.Saver,
        _ => TrayStatus.Ready,
    };

    private TrayIconFrame TrayShellIcon => trayStatus switch
    {
        TrayStatus.Syncing or TrayStatus.Cancelling => new(Core.Interop.Contract.TrayIcon.Syncing, 0.75),
        TrayStatus.Offline or TrayStatus.Saver => new(Core.Interop.Contract.TrayIcon.Dimmed),
        _ => new(Core.Interop.Contract.TrayIcon.Idle),
    };

    private string TrayStatusTitle => S(trayStatus switch
    {
        TrayStatus.Syncing => "syncing_199db9",
        TrayStatus.Cancelling => "cancelling_9f2282",
        TrayStatus.Offline => "no_connection_bcca52",
        TrayStatus.Saver => "paused_data_saver_6018c6",
        _ => "up_to_date_3ccfe4",
    });

    private FrameworkElement BuildTrayHeader(Grid panel)
    {
        var host = new Border { Margin = new Thickness(16, 16, 16, 12) };
        AutomationProperties.SetAutomationId(host, "tray.header");
        var stop = new KeyboardAccelerator { Key = (VirtualKey)0xbe, Modifiers = VirtualKeyModifiers.Control }; // VK_OEM_PERIOD
        stop.Invoked += (_, e) =>
        {
            if (trayStatus != TrayStatus.Syncing) return;
            e.Handled = true;
            Stop();
        };
        panel.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        panel.KeyboardAccelerators.Add(stop);
        Render();
        return host;

        void Stop()
        {
            trayStatus = TrayStatus.Cancelling;
            Render();
        }

        void Render()
        {
            bool active = trayStatus is TrayStatus.Syncing or TrayStatus.Cancelling;
            string? detail = trayStatus switch
            {
                TrayStatus.Syncing or TrayStatus.Cancelling => Format("TrayPreviewFileProgress", 7, 11, "NAML"),
                TrayStatus.Offline => S("retrying_when_the_network_is_back_c4a2cb"),
                TrayStatus.Saver => S("waiting_for_wi_fi_c3216e"),
                _ => fixture.LastSync is null ? null : $"{fixture.LastSync} · {Format("new_files_4344f0", fixture.NewFilesTotal)}",
            };
            FrameworkElement glyph = trayStatus switch
            {
                TrayStatus.Syncing or TrayStatus.Cancelling => TraySyncIndicator(),
                TrayStatus.Offline or TrayStatus.Saver => TrayIcon(Symbol.Pause, "BbFill2Brush", "BbLabelBrush", 24),
                _ => TrayIcon(Symbol.Accept, "BbOkBrush", "BbOnAccentBrush", 24),
            };
            AutomationProperties.SetAccessibilityView(glyph, AccessibilityView.Raw);

            var title = Text(TrayStatusTitle, "BbBodyStrongLargeTextStyle");
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            var text = new Grid { ColumnSpacing = 6 };
            text.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            text.ColumnDefinitions.Add(new ColumnDefinition());
            AutomationProperties.SetAutomationId(title, "tray.status.title");
            text.Children.Add(title);
            if (detail is not null)
            {
                var subtitle = Text(detail, "BbCaptionTextStyle", secondary: true);
                subtitle.VerticalAlignment = VerticalAlignment.Center;
                subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
                Grid.SetColumn(subtitle, 1);
                AutomationProperties.SetAutomationId(subtitle, "tray.status.detail");
                text.Children.Add(subtitle);
                text.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                text.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                text.SizeChanged += (_, e) =>
                {
                    if (e.NewSize.Width <= 0) return;
                    bool stacked = e.NewSize.Width < 255;
                    title.MaxWidth = e.NewSize.Width;
                    Grid.SetColumnSpan(title, stacked ? 2 : 1);
                    Grid.SetColumn(subtitle, stacked ? 0 : 1);
                    Grid.SetColumnSpan(subtitle, stacked ? 2 : 1);
                    Grid.SetRow(subtitle, stacked ? 1 : 0);
                };
            }

            var command = active
                ? TrayButton(Symbol.Stop, S("stop_syncing_63cc0f"), trayStatus == TrayStatus.Syncing ? Stop : null, 36)
                : TrayButton(Symbol.Sync, S("sync_now_875b23"), null, 36);
            if (active)
                command.Content = new Rectangle { Width = 7, Height = 7, Fill = Brush("BbLabelBrush") };
            AutomationProperties.SetAutomationId(command, active ? "tray.stop" : "tray.sync");
            host.Child = TrayRow(glyph, text, command, 40);
        }
    }

    private Grid TraySyncIndicator()
    {
        // The circular track and short arc match the 24 DIP indicator in win.css.
        var indicator = new Grid { Width = 24, Height = 24 };
        var accent = Brush("BbNewBrush");
        indicator.Children.Add(new Ellipse { Width = 21, Height = 21, Stroke = accent, StrokeThickness = 2.25, Opacity = 0.2 });
        var figure = new PathFigure { StartPoint = new(21.375, 12) };
        figure.Segments.Add(new ArcSegment
        {
            Point = new(9.103, 20.916), Size = new(9.375, 9.375), SweepDirection = SweepDirection.Clockwise,
        });
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        indicator.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = geometry, Stroke = accent, StrokeThickness = 2.25,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
        });
        return indicator;
    }
}
#endif
