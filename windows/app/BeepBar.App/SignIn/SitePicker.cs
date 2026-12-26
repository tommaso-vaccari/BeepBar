using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>
/// The university and, where it has more than one Moodle, the area. Only a click or Enter in an open list chooses: the engine
/// forgets the courses that were chosen on the site it leaves.
/// </summary>
internal sealed partial class SitePicker : StackPanel
{
    private readonly IReadOnlyList<MoodleUniversity> _universities;
    private readonly ComboBox _university, _area;
    private MoodleSite? _shown;
    private bool _canChoose;

    /// <param name="hasTitle">False where the row around it already says what the first list is.</param>
    /// <param name="choose">False when the choice was refused, and the old one comes back.</param>
    public SitePicker(Func<string, string> text, IReadOnlyList<MoodleUniversity> universities, string id, bool hasTitle, Func<string, bool> choose)
    {
        _universities = universities;
        Spacing = 8;
        _university = Box("university_733946", "university", hasTitle);
        _university.ItemsSource = universities.Select(university => university.Name).ToArray();
        // The first area, until the user chooses one. The same university keeps the area it has.
        _university.SelectionChanged += (_, _) =>
        {
            if (_university.SelectedIndex >= 0 && _universities[_university.SelectedIndex] is var chosen && chosen != _shown?.University) Ask(chosen.Sites[0]);
        };
        _area = Box("moodle_area_ecd1cf", "area", true);
        _area.SelectionChanged += (_, _) =>
        {
            if (_area.SelectedIndex >= 0 && _shown is { } shown && shown.University.Sites[_area.SelectedIndex] is var chosen && chosen != shown) Ask(chosen);
        };

        ComboBox Box(string key, string name, bool isTitled)
        {
            var box = new Choice { Header = isTitled ? text(key) : null, HorizontalAlignment = HorizontalAlignment.Stretch };
            AutomationProperties.SetName(box, text(key));
            AutomationProperties.SetAutomationId(box, $"{id}.{name}");
            Children.Add(box);
            return box;
        }

        void Ask(MoodleSite site) { if (!choose(site.Id)) Show(_shown, _canChoose); }
    }

    /// <summary>A closed list of Windows takes the next entry at every arrow, letter or turn of the wheel. This one opens, or stays as it is.</summary>
    private sealed partial class Choice : ComboBox
    {
        protected override void OnKeyDown(KeyRoutedEventArgs e)
        {
            if (!IsDropDownOpen && e.Key is VirtualKey.Up or VirtualKey.Down or VirtualKey.Left or VirtualKey.Right or VirtualKey.Home or VirtualKey.End or VirtualKey.PageUp or VirtualKey.PageDown) IsDropDownOpen = e.Handled = true;
            else base.OnKeyDown(e);
        }

        protected override void OnCharacterReceived(CharacterReceivedRoutedEventArgs e)
        {
            if (!IsDropDownOpen && char.IsLetterOrDigit(e.Character)) IsDropDownOpen = true;
            base.OnCharacterReceived(e);
        }

        protected override void OnPointerWheelChanged(PointerRoutedEventArgs e)
        {
            if (IsDropDownOpen) base.OnPointerWheelChanged(e);
        }
    }

    public void Show(MoodleSite? site, bool canChoose)
    {
        bool isOther = site?.University != _shown?.University;
        (_shown, _canChoose) = (site, canChoose); // first, or the boxes below would take it for a choice
        (_university.IsEnabled, _area.IsEnabled) = (canChoose, canChoose);
        _university.SelectedIndex = site is null ? -1 : _universities.TakeWhile(university => university != site.University).Count() is var index && index < _universities.Count ? index : -1;
        var areas = site?.University.Sites ?? [];
        _area.Visibility = areas.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        if (isOther) _area.ItemsSource = areas.Select(area => area.Name).ToArray();
        _area.SelectedIndex = site is null ? -1 : areas.TakeWhile(area => area != site).Count();
    }
}
