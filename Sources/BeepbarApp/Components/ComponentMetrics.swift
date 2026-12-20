import AppKit
import SwiftUI

/// Plain dimensions consumed by the component views. ComponentCSSParityTests compares each
/// supplied field with app.css; omitted fields belong to the parent layout, never an implicit size.
nonisolated struct ComponentDimensions: Sendable {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var radius: CGFloat = 0
    var horizontal: CGFloat = 0
    var vertical: CGFloat = 0
    var padding: CGFloat = 0
    var gap: CGFloat = 0
    var font: CGFloat = 0
    var top: CGFloat = 0
    var left: CGFloat = 0
    var bottom: CGFloat = 0
}

/// Page-content metrics from app.css (#336). Shell metrics remain owned by wave 2.
nonisolated enum ComponentMetrics {
    static let popupPadding = EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 6)
    static let paneHeaderPadding = EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 12)
    static let ctaPadding = EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 12)
    static let coverButtonPadding = EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 14)
    static let coverGhostPadding = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
    static let markPadding = EdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 12)
    static let undoPadding = EdgeInsets(top: 0, leading: 11, bottom: 0, trailing: 11)
    static let toastPadding = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 6)
    static let alertPadding = EdgeInsets(top: 20, leading: 16, bottom: 16, trailing: 16)
    static let keySheetPadding = EdgeInsets(top: 20, leading: 24, bottom: 24, trailing: 24)
    static let menuItemPadding = EdgeInsets(top: 2, leading: 9, bottom: 2, trailing: 9)
    static let menuSubtitlePadding: CGFloat = 5
    static let toggleTravel: CGFloat = 16
    static let togglePressedTravel: CGFloat = 12
    static let togglePressedWidth: CGFloat = 22
    static let focusWidth: CGFloat = 3
    static let focusOffset: CGFloat = 1
    /// SwiftUI centres strokes; CSS outlines start beyond the edge by outline-offset.
    static let focusInset = focusOffset + focusWidth / 2

    static let button = ComponentDimensions(height: 28, radius: 14, horizontal: 12, gap: 6, font: 13)
    static let largeButton = ComponentDimensions(height: 32, radius: 16, horizontal: 14)
    static let icon = ComponentDimensions(width: 28, height: 28, radius: 14)
    static let footerIcon = ComponentDimensions(width: 32, height: 32)
    static let segment = ComponentDimensions(radius: 9, padding: 2, gap: 2)
    static let segmentItem = ComponentDimensions(height: 24, radius: 7, horizontal: 10, gap: 6, font: 12)
    static let segBadge = ComponentDimensions(width: 16, height: 16, horizontal: 5, font: 10.5)
    static let tabs = ComponentDimensions(radius: 14, padding: 3, gap: 2)
    static let tab = ComponentDimensions(width: 92, height: 50, radius: 11, gap: 3, font: 11)
    static let checkbox = ComponentDimensions(width: 24, height: 24, radius: 12)
    static let checkmark = ComponentDimensions(width: 20, height: 20, radius: 10)
    static let radio = ComponentDimensions(width: 18, height: 18)
    static let toggle = ComponentDimensions(width: 38, height: 22, radius: 11)
    static let thumb = ComponentDimensions(width: 18, height: 18, top: 2, left: 2)
    static let popup = ComponentDimensions(height: 24, radius: 7, gap: 8, font: 13)
    static let field = ComponentDimensions(height: 28, radius: 8, horizontal: 10)
    static let pill = ComponentDimensions(height: 18, radius: 9, horizontal: 7, font: 11)
    static let keycap = ComponentDimensions(width: 20, height: 20, radius: 5, horizontal: 5, font: 11.5)
    static let keys = ComponentDimensions(gap: 3)
    static let row = ComponentDimensions(height: 40, radius: 8, horizontal: 8, gap: 10)
    static let badge = ComponentDimensions(width: 50, height: 18, radius: 5, horizontal: 6, font: 10.5)
    static let progress = ComponentDimensions(width: 44, height: 4, radius: 2)
    static let file = ComponentDimensions(width: 22, height: 26, bottom: 3)
    static let fileLabel = ComponentDimensions(radius: 2, horizontal: 2, font: 8)
    static let folder = ComponentDimensions(width: 22, height: 18)
    static let disclosure = ComponentDimensions(width: 16, height: 16)
    static let header = ComponentDimensions(height: 28, horizontal: 16, gap: 10, font: 11)
    static let footer = ComponentDimensions(height: 36, horizontal: 16, gap: 8, font: 11)
    static let group = ComponentDimensions(font: 12)
    static let pane = ComponentDimensions(radius: 14)
    static let paneHeader = ComponentDimensions(height: 48, gap: 8)
    static let coverButton = ComponentDimensions(height: 32, radius: 16, gap: 8)
    static let playDisc = ComponentDimensions(width: 22, height: 22)
    static let videoChip = ComponentDimensions(height: 28, radius: 14, horizontal: 10, gap: 6, font: 12)
    static let sheet = ComponentDimensions(radius: 18, padding: 20, gap: 14)
    /// `.frm`: a sheet's label / field grid: a 120 pt label column, 10 pt between rows, 12 pt between columns.
    static let form = ComponentDimensions(width: 120, horizontal: 12, vertical: 10)
    /// The width of the «Aggiungi una lezione» sheet: set inline on the prototype's markup
    /// (`style="width: 520px"`), not in app.css, so ComponentCSSParityTests cannot read it.
    static let addSheetWidth: CGFloat = 520
    /// `.content gap`: the space around and between a page's panes.
    static let contentGap: CGFloat = 12
    /// `.scroll padding: 0 8px 8px`: the inset of a pane's scrolling list.
    static let scrollPadding: CGFloat = 8
    static let alert = ComponentDimensions(width: 300, radius: 18, gap: 8)
    static let alertIcon = ComponentDimensions(width: 56, height: 56, radius: 14)
    static let alertTitle = ComponentDimensions(font: 13)
    static let alertMessage = ComponentDimensions(font: 11)
    static let toast = ComponentDimensions(height: 40, radius: 20, gap: 10, font: 12)
    static let menu = ComponentDimensions(width: 236, radius: 12, padding: 5)
    static let menuSeparatorVertical: CGFloat = 4
    static let menuItem = ComponentDimensions(height: 24, radius: 6, gap: 8, font: 13)
    static let menuKey = ComponentDimensions(font: 12.5)
    static let avatar = ComponentDimensions(width: 30, height: 30, font: 11)
    static let card = ComponentDimensions(radius: 16, padding: 12, gap: 8)
    static let histogram = ComponentDimensions(height: 18, gap: 2)
    /// Home cards' bars stop at 10 pt wide (18 pt tall): slim bars, not squares, for short courses.
    static let homeHistogramMaxBar: CGFloat = 10
    static let histogramBar = ComponentDimensions(radius: 2)
    static let pie = ComponentDimensions(width: 18, height: 18)
    static let dot = ComponentDimensions(width: 6, height: 6)
    /// .cdot: the course-colour dot before a file's course name.
    static let courseDot = ComponentDimensions(width: 8, height: 8)
    /// .home gap 12 (the three panes), .hcards gap 10 (the cards), .pca .th 34 pt with a 9 pt radius.
    static let homeGap: CGFloat = 12
    /// .home columns 2fr / 3fr (the 40 / 60 split) and .hright rows 1.2fr / 1fr.
    static let homeColumns: (left: CGFloat, right: CGFloat) = (2, 3)
    static let homeRows: (top: CGFloat, bottom: CGFloat) = (1.2, 1)
    static let homeChevron: CGFloat = 12
    static let homeCardGap: CGFloat = 10
    /// `.hcards .pcard{max-height}`: a Home card grows to share the pane, never past this.
    static let homeCardMaxHeight: CGFloat = 176
    /// `.dot`: the 6 pt status dot (the amber one before «file da risolvere»).
    static let statusDot: CGFloat = 6
    static let cardTile = ComponentDimensions(width: 34, height: 34, radius: 9)
    static let cta = ComponentDimensions(height: 32, radius: 16, gap: 8)
    static let mark = ComponentDimensions(height: 32, radius: 16, gap: 5, font: 12)
    static let option = ComponentDimensions(radius: 10, horizontal: 12, vertical: 8, gap: 1)
    static let choice = ComponentDimensions(radius: 12, horizontal: 14, vertical: 12, gap: 12)
    static let resolve = ComponentDimensions(radius: 14, padding: 14, gap: 10)
    static let groupBox = ComponentDimensions(radius: 12)
    /// `.gt`: the small caption above a settings group box.
    static let settingsGroupTitle = ComponentDimensions(horizontal: 4, font: 11, bottom: 6)
    /// `.setb`: the settings body's padding and the gap between its groups.
    static let settingsBody = ComponentDimensions(horizontal: 24, gap: 16, top: 16, bottom: 24)
    static let formRow = ComponentDimensions(height: 44, horizontal: 14, vertical: 8, gap: 12)
    static let calm = ComponentDimensions(height: 36, radius: 12, gap: 10, font: 12)
    static let selection = ComponentDimensions(height: 48, radius: 24, gap: 8)
    static let keySheet = ComponentDimensions(width: 920, radius: 20, gap: 16)
    static let keyRow = ComponentDimensions(height: 28, gap: 8, font: 12)
    static let search = ComponentDimensions(width: 200, horizontal: 12, gap: 6)
    static let capsule = ComponentDimensions(height: 36, radius: 18)
    static let viewToggle = ComponentDimensions(width: 28, height: 20, radius: 7)
    /// Four icon choices beside the 28 pt course refresh button.
    static let homeLayoutToggle = ComponentDimensions(width: 24, height: 24, radius: 7)
    static let banner = ComponentDimensions(height: 44, radius: 14, gap: 10)
    static let statusIcon = ComponentDimensions(width: 16, height: 16)
    static let resume = ComponentDimensions(radius: 12, padding: 12, gap: 12)
    static let player = ComponentDimensions(height: 44, radius: 22, horizontal: 8, gap: 4)
    static let scrubber = ComponentDimensions(height: 20)
    static let steps = ComponentDimensions(gap: 18, font: 11)
    static let step = ComponentDimensions(width: 18, height: 18, font: 10)
    static let tree = ComponentDimensions(radius: 10, horizontal: 10, vertical: 8, gap: 3, font: 12)
    static let cover = ComponentDimensions(height: 124, radius: 14, padding: 16, gap: 12)
    /// `.course` page (`.split`): the cover, then two equal panes, all 12 pt apart (issue #339).
    static let courseGap: CGFloat = 12
    /// `.content`: the room around a page's cover and panes (top 8, right 16, bottom 16, left 8).
    static let contentPadding = EdgeInsets(top: 8, leading: 8, bottom: 16, trailing: 16)
    /// `.cover .cm`: the status, counts and folder path sit 12 pt apart on one line.
    static let coverMetaGap: CGFloat = 12
    static let brand = ComponentDimensions(width: 72, height: 72, radius: 18)
    static let brandSmall = ComponentDimensions(width: 24, height: 24, radius: 7)
    /// `.logo.big .ic` / `.logo.sm .ic`: the cap glyph's box.
    static let brandGlyph: CGFloat = 44
    static let brandGlyphSmall: CGFloat = 15
    static let quickLook = ComponentDimensions(width: 780, height: 640, radius: 16)
    static let quickHeader = ComponentDimensions(height: 48, horizontal: 10, gap: 6)
    static let quickBody = ComponentDimensions(padding: 12, gap: 12)
    static let quickThumbs = ComponentDimensions(width: 84, gap: 8)
    static let quickThumb = ComponentDimensions(height: 52, radius: 6)
    static let videoMenu = ComponentDimensions(width: 248, radius: 12, padding: 5)
    static let nextCard = ComponentDimensions(width: 220, radius: 14, padding: 10, gap: 10)
    static let swatches = ComponentDimensions(gap: 6)
    static let swatch = ComponentDimensions(width: 16, height: 16)
    static let materialChip = ComponentDimensions(height: 20, radius: 10, horizontal: 7, gap: 4, font: 11)
    static let doneSummary = ComponentDimensions(height: 32, horizontal: 10, gap: 7, font: 12)
}

/// CSS interaction values consumed by actual button styles; tests cover disabled/Reduce Motion.
nonisolated enum ComponentInteraction {
    static let buttonScale: CGFloat = 0.97
    static let iconScale: CGFloat = 0.97
    static let checkboxScale: CGFloat = 0.86
    static let tileScale: CGFloat = 0.97
    static let disabledOpacity: Double = 0.45
    static let primaryHoverOpacity: Double = 0.9
    static let choiceDisabledOpacity: Double = 0.5

    /// Disabled controls never shrink; Reduce Motion suppresses geometric feedback.
    static func scale(pressed: Bool, enabled: Bool, reduceMotion: Bool, amount: CGFloat) -> CGFloat {
        pressed && enabled && !reduceMotion ? amount : 1
    }
}

/// CSS `line-height` for SwiftUI text. A browser gives every line `size × multiple` points and
/// splits the extra space above and below; SwiftUI gives the font's natural height. Without this,
/// two-line rows and paragraphs come out 2–4 pt shorter than the boards (AppOnboarding1–3, #346).
nonisolated enum CSSLineHeight {
    /// `.mac`'s inherited `line-height` for all text that sets none of its own.
    static let body: CGFloat = 1.35

    /// The height SwiftUI gives one line of the system font at `size` (16 pt at 13 pt).
    static func natural(_ size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// What CSS adds to each line on top of the natural height; never negative.
    static func extra(_ size: CGFloat, _ multiple: CGFloat) -> CGFloat {
        max(0, size * multiple - natural(size))
    }
}

extension View {
    /// Lays text out with CSS `line-height: multiple` at font `size`: the extra space goes
    /// between lines and, halved, above the first and below the last, as a browser does.
    func cssLineHeight(_ multiple: CGFloat = CSSLineHeight.body, size: CGFloat) -> some View {
        let extra = CSSLineHeight.extra(size, multiple)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}
