using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>The sheet «Cartelle dei moduli»: a folder for each module of the course, the Mac's ModuleDestinationsSheet.</summary>
internal sealed class ModuleFoldersView
{
    private readonly ModuleFoldersSession _session;
    private readonly Func<string, string> _text;
    private readonly Look _look;
    private readonly TextBlock _course;
    private readonly StackPanel _top = new() { Spacing = 12 }, _lists = new() { Spacing = 8 };
    private ModuleFoldersPage? _shown;
    private ItemsRepeater? _modules;
    /// <summary>What had the keyboard before the engine began to work and every button of the list went off.</summary>
    private string? _lost;

    public Sheet Sheet { get; }

    public ModuleFoldersView(ModuleFoldersSession session, Look look, Func<string, string> text)
    {
        (_session, _look, _text) = (session, look, text);
        _course = look.Text("", "Body", "Secondary");
        var header = new StackPanel { Spacing = 2 };
        Sheet = new Sheet(look, "dialog.sheet", text("organize_folders_4af10b"), header);
        header.Children.Add(Sheet.Heading(text("organize_folders_4af10b")));
        header.Children.Add(_course);
        Sheet.Body.Children.Add(_top);
        Sheet.Body.Children.Add(_lists);
        Sheet.Buttons(1, Sheet.Command(text("close_c35e5c"), session.Close));
    }

    public void Draw(ModuleFoldersPage page)
    {
        var before = _shown;
        _shown = page;
        string? focused = before is null ? null : Sheet.Focused();
        _course.Text = page.Course;
        if (before is null || before.Problem != page.Problem || before.IsLoading != page.IsLoading || before.Plan != page.Plan || before.IsWorking != page.IsWorking || before.CanChange != page.CanChange) Top(page);
        // The rows only when they change: the list would go back to its first row.
        bool again = before is null || !before.Modules.Equals(page.Modules) || !before.Gone.Equals(page.Gone) || before.IsLoading != page.IsLoading || before.Editing != page.Editing || before.CanChange != page.CanChange;
        if (again) Lists(page);
        if (before is null) return;
        if (page.Plan is not null && page.Plan != before.Plan)
        {
            Sheet.ScrollToTop();
            _lost = null;
            Sheet.Focus("modules.plan.apply");
            Sheet.Say($"{page.Plan.Title}. {page.Plan.Summary}");
            return;
        }
        string? wanted = page.Editing != before.Editing ? page.Editing is { } opened ? $"modules.folder[{opened}]" : $"modules.edit[{before.Editing}]" : _lost ?? focused;
        if (wanted is null) return;
        if (again && (page.Editing ?? Module(wanted)) is { } module) Bring(page, module);
        _lost = Sheet.Focus(wanted, page.Editing is { } editing ? $"modules.folder[{editing}]" : null) ? null : wanted;

        static long? Module(string id) => id.IndexOf('[') is > 0 and var at && long.TryParse(id.AsSpan(at + 1).TrimEnd(']'), out long found) ? found : null;
    }

    /// <summary>A list that is made again starts from its first row, and makes only the rows in sight.</summary>
    private void Bring(ModuleFoldersPage page, long module)
    {
        int index = page.Modules.ToList().FindIndex(row => row.Id == module);
        if (_modules is not { XamlRoot: not null } list || index < 0) return;
        list.UpdateLayout();
        var row = list.GetOrCreateElement(index);
        list.UpdateLayout();
        row.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false, VerticalAlignmentRatio = .5 });
        list.UpdateLayout();
    }

    private void Top(ModuleFoldersPage page)
    {
        _top.Children.Clear();
        if (page.Problem is { } problem) _top.Children.Add(Sheet.Problem(problem));
        _top.Children.Add(Sheet.Text(_text("choose_a_folder_relative_to_the_course_folder_wi_0493dd"), "Body", "Secondary"));
        if (page.IsLoading) _top.Children.Add(Sheet.Waiting(_text("loading_moodle_modules_a8ca7f")));
        if (page.Plan is not { } plan)
        {
            if (page.IsWorking) _top.Children.Add(Sheet.Waiting(_text("applying_31a062")));
            return;
        }
        var discard = Sheet.Command(_text("discard_f91783"), _session.Discard, enabled: !page.IsWorking);
        AutomationProperties.SetAutomationId(discard, "modules.plan.discard");
        var apply = Sheet.Asking(_text(page.IsWorking ? "applying_31a062" : "confirm_preview_075869"), _text("move_the_module_s_files_12c778"), _text("locally_modified_files_are_moved_without_being_o_f3a762"), _text("confirm_move_707e99"),
            _session.Apply, primary: true, page.CanChange);
        AutomationProperties.SetAutomationId(apply, "modules.plan.apply");
        var words = new StackPanel { Spacing = 6, Children = { Sheet.Text(plan.Title, "BodyStrong"), Sheet.Text(plan.Summary, "Body", "Secondary") } };
        foreach (string note in plan.Notes) words.Children.Add(Sheet.Text(note, "Caption", "Secondary"));
        var buttons = Look.Line(8, discard, apply);
        (buttons.HorizontalAlignment, buttons.Margin) = (HorizontalAlignment.Right, new Thickness(0, 6, 0, 0));
        words.Children.Add(buttons);
        var card = Card(words);
        AutomationProperties.SetAutomationId(card, "modules.plan");
        _top.Children.Add(card);
    }

    private void Lists(ModuleFoldersPage page)
    {
        _lists.Children.Clear();
        _modules = null;
        if (page.IsLoading || page is { Problem: not null, Modules.Count: 0, Gone.Count: 0 }) return;
        Title("available_modules_7440f6");
        if (page.Modules.Count == 0) _lists.Children.Add(Card(Sheet.Text(_text("no_modules_available_d96e1d"), "Body", "Secondary")));
        else _modules = List(page.Modules, row => Module(row, page), "available_modules_7440f6");
        if (page.Gone.Count == 0) return;
        Title("rules_for_modules_no_longer_present_b6378f");
        List(page.Gone, row => Gone(row, page), "rules_for_modules_no_longer_present_b6378f");

        void Title(string key)
        {
            var title = Sheet.Text(_text(key), "BodyStrong");
            title.Margin = new Thickness(0, 6, 0, 0);
            AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
            _lists.Children.Add(title);
        }

        ItemsRepeater List(Values<ModuleRow> rows, Func<ModuleRow, UIElement> make, string key)
        {
            var list = new ItemsRepeater { ItemsSource = rows, ItemTemplate = new RowFactory(row => make((ModuleRow)row)), Layout = new StackLayout { Spacing = 4 } };
            AutomationProperties.SetName(list, _text(key));
            _lists.Children.Add(list);
            return list;
        }
    }

    private Border Module(ModuleRow module, ModuleFoldersPage page)
    {
        bool editing = page.Editing == module.Id;
        Control? action = null;
        if (module.Folder is not null)
        {
            var menu = new MenuFlyout { Items = { Item("change_destination_83154c", "\uE70F", () => _session.Edit(module.Id)), Item("restore_moodle_layout_380009", "\uE7A7", () => _session.Restore(module.Id)) } };
            action = new DropDownButton { Content = _text("edit_247dba"), Flyout = menu };
            AutomationProperties.SetName(action, $"{_text("edit_247dba")}, {module.Name}");
        }
        else if (!editing)
        {
            action = Sheet.Command(_text("customize_7f5418"), () => _session.Edit(module.Id));
            AutomationProperties.SetName(action, $"{_text("customize_7f5418")}, {module.Name}");
        }
        if (action is not null)
        {
            action.IsEnabled = page.CanChange;
            AutomationProperties.SetAutomationId(action, $"modules.edit[{module.Id}]");
        }
        var row = Row(module, Glyph(module.Type), module.Folder, action);
        return Card(editing ? new StackPanel { Spacing = 10, Children = { row, Field(module, page) } } : row);

        MenuFlyoutItem Item(string key, string glyph, Action click)
        {
            var item = new MenuFlyoutItem { Text = _text(key), Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => click();
            return item;
        }
    }

    private Grid Field(ModuleRow module, ModuleFoldersPage page)
    {
        string hint = _text("folder_for_example_materials_slides_d6decb");
        var field = new TextBox { PlaceholderText = hint, Text = _session.Draft, IsReadOnly = page.IsWorking, SelectionStart = _session.Draft.Length };
        AutomationProperties.SetName(field, $"{hint}, {module.Name}");
        AutomationProperties.SetAutomationId(field, $"modules.folder[{module.Id}]");
        var preview = Sheet.Command(_text("preview_5419f1"), _session.Preview, primary: true, CanPreview());
        AutomationProperties.SetAutomationId(preview, "modules.folder.preview");
        var cancel = Sheet.Command(_text("cancel_60cfce"), _session.CancelEdit, enabled: !page.IsWorking);
        AutomationProperties.SetAutomationId(cancel, "modules.folder.cancel");
        field.TextChanged += (_, _) =>
        {
            _session.Draft = field.Text;
            preview.IsEnabled = CanPreview();
        };
        field.KeyDown += (_, e) =>
        {
            // Esc leaves the field, not the sheet.
            if (e.Key == VirtualKey.Enter) _session.Preview();
            else if (e.Key == VirtualKey.Escape && !page.IsWorking) _session.CancelEdit();
            else return;
            e.Handled = true;
        };
        return Look.Row(8, null, field, Look.Line(8, preview, cancel));

        bool CanPreview() => page.CanChange && !string.IsNullOrWhiteSpace(_session.Draft);
    }

    private Border Gone(ModuleRow module, ModuleFoldersPage page)
    {
        var delete = Sheet.Asking(_text("remove_rule_b0c06b"), _text("remove_this_rule_c390ab"), _text("local_files_won_t_be_moved_or_deleted_e1cd0f"), _text("remove_rule_b0c06b"), () => _session.DeleteRule(module.Id), enabled: page.CanChange);
        AutomationProperties.SetName(delete, $"{_text("remove_rule_b0c06b")}, {module.Name}");
        AutomationProperties.SetAutomationId(delete, $"modules.delete[{module.Id}]");
        return Card(Row(module, "\uE9CE", null, delete)); // its folder is in the detail already
    }

    private Grid Row(ModuleRow module, string glyph, string? folder, FrameworkElement? action)
    {
        var icon = Look.Dot(28, _look.Brush(folder is null ? "Fill2" : "Accent"), Look.Icon(glyph, 14, _look.Brush(folder is null ? "Secondary" : "OnAccent")));
        icon.CornerRadius = Look.SmallRadius;
        var words = new StackPanel { Spacing = 2, Children = { Sheet.Text(module.Name, "Body"), _look.Text(module.Detail, "Caption", "Secondary") } };
        if (folder is not null)
        {
            words.Children.Add(Look.Row(4, Look.Icon("\uE8DE", 10, _look.Brush("NewInk")), _look.Text(folder, "CaptionStrong", "NewInk"), null));
            ToolTipService.SetToolTip(words, folder);
        }
        return Look.Row(12, icon, words, action);
    }

    private Border Card(UIElement child) => new()
    {
        Child = child, Background = _look.Brush("Surface"), BorderBrush = _look.Brush("Hairline"), BorderThickness = new Thickness(1), CornerRadius = Look.SmallRadius, Padding = new Thickness(14, 10, 14, 10),
    };

    private static string Glyph(string type) => type switch
    {
        "resource" => "\uE8A5",
        "folder" => "\uE8B7",
        "url" => "\uE71B",
        "page" => "\uE7C3",
        "assign" => "\uE898",
        _ => "\uE81E",
    };
}
