import SwiftUI
import BeepbarCore

/// The ⌘/ sheet (spec §5, mockup `.kbs`): every shortcut in three columns, read from
/// `ShellShortcutTable.groups`, which takes them from `ShellCommand.shortcut`, the table the app
/// menus use too. Drawn by `ComponentKeySheet` (the mockup's glass dialog, groups rising in one
/// after the other) and presented by `overlaySheet(kind: .keys)`, which animates it in and out.
struct ShortcutsSheet: View {
    private let dismiss = SheetDismiss()

    var body: some View {
        ComponentKeySheet(groups: ShellShortcutTable.groups.map { group in
            .init(id: group.id, title: group.title, rows: group.rows.map { .init(id: $0.id, title: $0.label, keys: $0.keys) })
        }, close: { dismiss() })
            .accessibilityElement(children: .contain)
    }
}
