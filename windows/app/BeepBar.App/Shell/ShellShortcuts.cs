namespace BeepBar.App;

internal sealed record ShortcutRow(string Label, IReadOnlyList<string> Keys);
internal sealed record ShortcutGroup(string Title, IReadOnlyList<ShortcutRow> Rows);

/// <summary>The sheet of keyboard shortcuts: the Mac's table with the keys of Windows (board WinShortcuts).</summary>
internal static class ShellShortcuts
{
    public static IReadOnlyList<ShortcutGroup> Groups(Func<string, string> text)
    {
        const string ctrl = "Ctrl", alt = "Alt", left = "←", right = "→";
        string shift = text("KeyShift"), space = text("space_4492b2"), click = text("click_4ba126");
        ShortcutRow Row(string label, params string[] keys) => new(label, keys);
        return
        [
            new(text("everywhere_daa683"),
            [
                Row(text("sync_now_dabead"), ctrl, "R"),
                Row(text("stop_syncing_bdfb67"), ctrl, "."),
                Row(text("search_dd9969"), ctrl, "F"),
                Row(text("home_watchlist_what_s_new_034ee4"), ctrl, "1–3"),
                Row(text("back_bb3730"), alt, left),
                Row(text("undo_524dfc"), ctrl, "Z"),
                Row(text("settings_456822"), ctrl, ","),
                Row(text("open_the_courses_folder_6fe6b3"), ctrl, shift, "O"),
                Row(text("these_shortcuts_01f09c"), ctrl, "/"),
            ]),
            new(text("files_b9bd97"),
            [
                Row(text("quick_look_6c4cab"), space),
                Row(text("previous_next_820653"), left, right),
                Row(text("open_50fe3c"), text("KeyEnter")),
                Row(text("rename_4133b8"), "F2"),
                Row(text("move_to_trash_c226bf"), text("KeyDelete")),
                Row(text("ShellShowInExplorer"), ctrl, alt, "R"),
                Row(text("select_several_files_b29040"), ctrl, click),
                Row(text("ShellFileRange"), shift, click),
            ]),
            new(text("lessons_fd7e5a"),
            [
                Row(text("play_pause_b91eda"), space),
                Row(text("back_forward_10_s_46f542"), left, right),
                Row(text("speed_92834a"), "<", ">"),
                Row(text("mark_as_done_fa58b8"), shift, "F"),
                Row(text("add_to_watchlist_d43743"), ctrl, "D"),
                Row(text("full_screen_aa85dd"), "F"),
                Row(text("zoom_d8db85"), ctrl, "+ −"),
                Row(text("select_several_lessons_1de0b6"), ctrl, click),
                Row(text("add_from_webex_link_6ca650"), ctrl, "N"),
            ]),
        ];
    }
}
