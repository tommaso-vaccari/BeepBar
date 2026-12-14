import SwiftUI
import BeepbarCore

/// News-specific layout values from .content, .scroll, .rcards and .row .m in app.css.
nonisolated enum NewsMetrics {
    static let contentInsets = EdgeInsets(top: 8, leading: 8, bottom: 16, trailing: 16)
    static let gap: CGFloat = 12
    static let scrollInset: CGFloat = 8
    static let scrollTop: CGFloat = 4
    static let metaFont: CGFloat = 12
    static let recordingRadius: CGFloat = 6
    /// Owner decision (4 Dec 2026, #343): no «Da risolvere» choice is highlighted, as today.
    /// The board highlights the first choice, but for a re-uploaded file that choice sends the
    /// new copy to the Trash, so a highlighted default would nudge users towards moving files.
    static let recommendedIndex: Int? = nil
    /// Below this width cards wrap, preserving readable choices at the shell's minimum width.
    static let minimumCardWidth: CGFloat = 240
    static func columns(width: CGFloat) -> Int {
        max(1, min(3, Int((width + gap) / (minimumCardWidth + gap))))
    }
}

/// The pending block wraps on narrow windows; only visible cards are instantiated.
struct NewsCardGrid<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var width: CGFloat = 0
    var body: some View {
        // Cap at the board's three columns: an uncapped adaptive grid allocates a fourth
        // empty column at 1008 pt, leaving the three board cards short of the right edge.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: NewsMetrics.gap),
                                 count: NewsMetrics.columns(width: width)),
                  alignment: .leading, spacing: NewsMetrics.gap) { content }
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { width = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, value in width = value }
                }
            }
    }
}

/// A presentation adapter over today's choice callbacks. The original complete record travels
/// with every click; disabled controls and the spinner follow the same global resolution lock.
struct NewsPendingCard: View {
    let pending: NewsPending
    let platform: String
    let locked: Bool
    let resolving: Bool
    let resolveConflict: (ConflictRecord, ConflictResolution) -> Void
    let resolveRemote: (RemoteChange, RemoteChangeAction) -> Void
    let reveal: () -> Void
    /// The owner can change the default to nil without changing action order or dispatch.
    var recommendedIndex: Int? = NewsMetrics.recommendedIndex
    var hueIndex: Int = 0
    var subtitleDot: ColorToken {
        let hue = CoursePalette.hues[hueIndex]
        return ColorToken(light: hue.light, dark: hue.dark)
    }

    var body: some View {
        ComponentResolutionCard(title: pending.name, subtitle: pending.cardSubtitle,
                                message: pending.message(platform: platform),
                                fileExtension: (pending.name as NSString).pathExtension,
                                subtitleDot: subtitleDot, note: pending.detectedText) {
            ForEach(Array(pending.choices.enumerated()), id: \.element.id) { index, choice in
                ComponentOption(title: choice.title(for: pending), subtitle: choice.subtitle(for: pending), recommended: index == recommendedIndex) {
                    pending.perform(choice, conflict: resolveConflict, remote: resolveRemote)
                }
                .accessibilityIdentifier("news-choice-\(choice.id)")
                .disabled(locked)
            }
        }
        .overlay { if resolving { ComponentSpinner() } }
        .contextMenu { Button(tr("Mostra nel Finder", "Show in Finder"), action: reveal) }
        .accessibilityElement(children: .contain)
    }
}

/// The board's neutral .row, with course identity, status word and sync time. Opening is an
/// explicit button; selection and arrow-key movement are owned by the page and open nothing.
struct NewsMaterialRow: View {
    let item: NewsItem
    let link: ShellCourseLink?
    let selected: Bool
    let problem: String?
    let time: String
    let open: () -> Void
    let reveal: () -> Void
    let course: () -> Void

    var body: some View {
        ComponentRow(title: item.title, subtitle: item.detailText, subtitleLineLimit: nil, problem: problem, selected: selected) {
            if item.isLesson {
                NewsRecordingIcon(hueIndex: link?.hueIndex ?? 0)
            } else {
                ComponentFileIcon(fileExtension: (item.title as NSString).pathExtension)
            }
            if let link { CourseAbbreviationBadge(text: link.abbreviation, hueIndex: link.hueIndex).help(link.name) }
        } trailing: {
            Pill(text: item.isLesson ? tr("Lezione nuova", "New lesson") : item.change.title,
                 style: item.change == .new ? .new : item.change == .failed || item.change == .courseFailure ? .warning : .neutral)
            Text(time).font(.system(size: NewsMetrics.metaFont)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .monospacedDigit().fixedSize()
            IconButton(systemImage: item.isLesson ? "play.fill" : ActivityClickAction(filename: item.title).systemImage,
                       label: item.isLesson ? tr("Riproduci", "Play") : ActivityClickAction(filename: item.title).title, action: open)
                .disabled(item.file == nil && !item.isLesson)
            IconButton(systemImage: "arrow.right", label: tr("Mostra nel corso", "Show in course"), action: course)
                .disabled(link == nil)
        }
        .help([item.detailText, problem].compactMap { $0 }.joined(separator: " · "))
        // A container that keeps its play and "show in course" buttons reachable, named by the whole row
        // (course, title, detail, problem) and carrying the status word the pill shows.
        .accessibilityElement(children: .contain)
        .accessibilityLabel([link?.name, item.title, item.detailText, problem].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(item.isLesson ? tr("Lezione nuova", "New lesson") : item.change.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if item.isLesson {
                Button(tr("Riproduci", "Play"), action: open)
            } else if let file = item.file {
                if ActivityClickAction(filename: file.name) == .open {
                    Button(ActivityClickAction.open.title, action: open)
                }
                Button(ActivityClickAction.showInFinder.title, action: reveal)
            }
        }
    }
}

/// The News prototype's lesson glyph uses the course colour and REC, not the document fallback.
struct NewsRecordingIcon: View {
    let hueIndex: Int
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: NewsMetrics.recordingRadius)
            .fill(BeepbarStyle.Tokens.surface2.color)
            .overlay(RoundedRectangle(cornerRadius: NewsMetrics.recordingRadius)
                .strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
            .overlay(alignment: .bottom) {
                Text(tr("REC", "REC")).font(.system(size: ComponentMetrics.fileLabel.font, weight: .heavy))
                    .foregroundStyle(ComponentTokens.white.color)
                    .padding(.horizontal, ComponentMetrics.fileLabel.horizontal)
                    .background(CoursePalette.hues[hueIndex].solid(for: scheme).color,
                                in: RoundedRectangle(cornerRadius: ComponentMetrics.fileLabel.radius))
                    .padding(.bottom, ComponentMetrics.file.bottom)
            }
            .frame(width: ComponentMetrics.file.width, height: ComponentMetrics.file.height)
            .accessibilityHidden(true)
    }
}

/// The same standing move/delete guarantee as today's pending-list footer.
struct NewsPendingFooter: View {
    var body: some View {
        Text(NewsPending.footer)
            .font(.system(size: NewsMetrics.metaFont)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
    }
}
