using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace BeepBar.App;

/// <summary>The dialogs of the lessons that come from a Webex link.</summary>
internal sealed partial class ShellView
{
    private void AddLesson()
    {
        if (_content?.Model.HasWatchlist == true && _watched.CanAdd) AddLesson("", _page is { Kind: ShellPageKind.Course } page ? page.CourseId : null);
    }

    /// <param name="course">The one to offer first, null for none.</param>
    internal void AddLesson(string link, long? course)
    {
        if (IsDialogOpen) return;
        var look = Look.Of(this);
        var address = Field("webex_link_b0332f", "webex_link_b0332f", "https_politecnicomilano_webex_com_d87e6f", "dialog.addLesson.link");
        var title = Field("title_244663", "title_optional_ea4932", "seminar_scientific_machine_learning_80fd7d", "dialog.addLesson.title");
        address.Text = link;
        var courses = new ComboBox { MinWidth = 120 };
        AutomationProperties.SetName(courses, _text("course_optional_ef9e2d"));
        AutomationProperties.SetAutomationId(courses, "dialog.addLesson.course");
        courses.Items.Add(new ComboBoxItem { Content = _text("none_2b6bf6") });
        foreach (var (id, name) in _watched.Courses) courses.Items.Add(new ComboBoxItem { Content = name, Tag = id });
        courses.SelectedItem = courses.Items.Cast<ComboBoxItem>().FirstOrDefault(item => Equals(item.Tag, course)) ?? courses.Items[0];
        var problem = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Warning };
        AutomationProperties.SetAutomationId(problem, "dialog.addLesson.problem");

        var form = new Grid { RowSpacing = 10, ColumnSpacing = 12, ColumnDefinitions = { new() { Width = GridLength.Auto, MinWidth = 100 }, new() } };
        Line("webex_link_b0332f", address);
        Line("title_244663", title);
        Line("course_ca73fc", courses);
        var dialog = Question(_text("add_a_lesson_from_a_webex_link_f96cce"), _text("add_to_watchlist_1611e5"),
            new StackPanel { Spacing = 12, Children = { Wrapped(_text("works_with_recordings_of_courses_you_don_t_have_6f000e")), form, problem } });
        address.TextChanged += (_, _) =>
        {
            problem.IsOpen = false;
            Draw();
        };
        courses.SelectionChanged += (_, _) => problem.IsOpen = false;
        dialog.PrimaryButtonClick += (_, args) =>
        {
            string? refused = _watched.Add(address.Text, title.Text, (courses.SelectedItem as ComboBoxItem)?.Tag as long?);
            args.Cancel = refused is not null; // what was typed stays
            (problem.Message, problem.IsOpen) = (refused ?? "", refused is not null);
            if (refused is not null) FrameworkElementAutomationPeer.CreatePeerForElement(problem).RaiseNotificationEvent(AutomationNotificationKind.ActionAborted, AutomationNotificationProcessing.ImportantMostRecent, refused, "dialog.addLesson");
        };
        dialog.Resources["ContentDialogMaxWidth"] = 520.0;
        ShowQuestion(dialog, Draw);

        void Draw() => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(address.Text);

        TextBox Field(string label, string name, string placeholder, string id)
        {
            var field = new TextBox { PlaceholderText = _text(placeholder) };
            AutomationProperties.SetName(field, _text(name));
            AutomationProperties.SetAutomationId(field, id);
            return field;
        }

        void Line(string label, FrameworkElement field)
        {
            var words = look.Text(_text(label), "Body");
            words.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetRow(words, form.RowDefinitions.Count);
            Grid.SetRow(field, form.RowDefinitions.Count);
            Grid.SetColumn(field, 1);
            form.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            form.Children.Add(words);
            form.Children.Add(field);
        }
    }

    /// <summary>A lesson that was added with a link is nowhere else.</summary>
    private void AskToDelete(string title, Action delete) => Ask(Named("delete_cc09d4", title), _text("the_lesson_and_its_progress_are_removed_from_bee_782c08"), "delete_227e94", () => true, () =>
    {
        delete();
        return true;
    });
}
