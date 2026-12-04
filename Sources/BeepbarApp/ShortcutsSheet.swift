import SwiftUI
import BeepbarCore

/// The ⌘/ sheet (spec §5, mockup `.keys`): every shortcut in three columns, read from
/// `ShellShortcutTable.groups`, which takes them from `ShellCommand.shortcut`, the table the app
/// menus use too.
struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(tr("Scorciatoie da tastiera", "Keyboard Shortcuts"))
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .semibold))
                Spacer()
                Button(tr("Fine", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            HStack(alignment: .top, spacing: 28) {
                ForEach(ShellShortcutTable.groups) { group in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(group.title.uppercased())
                            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.micro, .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(group.rows) { row in
                            HStack(spacing: 10) {
                                Text(row.label)
                                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                HStack(spacing: 3) {
                                    ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in Keycap(text: key) }
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(width: 228, alignment: .topLeading)
                }
            }
        }
        .padding(22)
    }
}

/// One key, drawn as a small cap.
private struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .medium))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 19)
            .background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .hairlineRing(cornerRadius: 5)
    }
}
