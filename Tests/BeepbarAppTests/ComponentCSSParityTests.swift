import XCTest
import AppKit
import BeepbarCore
import SwiftUI
import Foundation
import Testing
@testable import BeepbarApp

/// Reads the design on every test run. This is separate from the shell parser and never edits
/// DesignCSSParityTests. Missing selectors/properties fail rather than silently skipping a check.
@Suite struct ComponentCSSParityTests {
    fileprivate static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    fileprivate static let css = ComponentCSS(try! String(contentsOf: root.appendingPathComponent("docs/new-ui/design/app.css"), encoding: .utf8))

    /// Materials header, row and footer share real CSS column widths; the prototype's inline
    /// child indent is checked against the markup so an edit cannot silently flatten the tree.
    @Test func materialsTableGeometryFollowsCSS() throws {
        let checks: [(String, String, CGFloat)] = [
            (".thead .cw", "width", ComponentMaterialsMetrics.dateWidth),
            (".thead .cs", "width", ComponentMaterialsMetrics.sizeWidth),
            (".frow .m.cs", "width", ComponentMaterialsMetrics.sizeWidth),
            (".slide", "gap", ComponentMaterialsMetrics.slideGap),
            (".slide .fig", "gap", ComponentMaterialsMetrics.figureGap),
            (".row .acts", "gap", ComponentMaterialsMetrics.actionGap),
            (".row .acts", "padding-left", ComponentMaterialsMetrics.actionLeading),
            (".row .acts", "right", ComponentMaterialsMetrics.actionRight),
            (".msep", "margin", ComponentMetrics.menuSeparatorVertical),
        ]
        for (selector, property, expected) in checks {
            let raw = try #require(Self.css.value(selector, property))
            #expect(try Self.css.numbers(raw).first == expected)
        }
        let markup = try String(contentsOf: Self.root.appendingPathComponent("docs/new-ui/design/Prototipo.dc.html"), encoding: .utf8)
        #expect(markup.contains("padding-left: \(Int(ComponentMaterialsMetrics.fileIndent))px"))
        #expect(Self.css.value(".slide", "padding") == "\(Int(ComponentMaterialsMetrics.slideVertical * 100))% \(Int(ComponentMaterialsMetrics.slideHorizontal * 100))%")
        #expect(Self.css.value(".slide", "color") == "#1d1d24")
        #expect(ComponentMaterialsMetrics.paperInk == RGBA(hex: 0x1d1d24))
    }

    /// New Lecture frames/timestamps consume these values. A CSS change must update the
    /// component, rather than letting page-specific literal dimensions drift from the boards.
    @Test func lectureFramesMatchCSS() throws {
        let checks: [(String, String, CGFloat, Int)] = [
            (".lect", "gap", LectureMetrics.gap, 0),
            (".video", "border-radius", LectureMetrics.videoRadius, 0),
            (".lmeta h1", "font-size", LectureMetrics.title, 0),
            (".lmeta small", "font-size", LectureMetrics.meta, 0),
            (".lmeta small", "gap", LectureMetrics.metaGap, 0),
            (".vt", "padding", LectureMetrics.timePadding, 1),
            (".pfull .vctl", "width", LectureMetrics.fullscreenWidth, 0),
            (".pfull .vctl", "height", LectureMetrics.fullscreenHeight, 0),
            (".pfull .vctl", "border-radius", LectureMetrics.fullscreenRadius, 0),
            (".pfull .vctl", "bottom", LectureMetrics.fullscreenBottom, 0),
            (".ptop", "height", LectureMetrics.fullscreenTop, 0),
            (".ptop", "padding", LectureMetrics.fullscreenHorizontal, 1),
            (".pfull .slide", "inset", LectureMetrics.slideTop, 0),
            (".pfull .slide", "inset", LectureMetrics.slideHorizontal, 1),
            (".pfull .slide", "inset", LectureMetrics.slideBottom, 2),
        ]
        for (selector, property, expected, index) in checks {
            let raw = try #require(Self.css.value(selector, property))
            // `border-radius:50%` (the round checkbox, 7 Dec) is half of the same rule's width.
            if raw.hasSuffix("%"), let percent = Double(raw.dropLast()), property == "border-radius" {
                let width = try Self.css.numbers(try #require(Self.css.value(selector, "width")))[0]
                #expect(CGFloat(percent) / 100 * width == expected, "\(selector) \(property)")
                continue
            }
            let numbers = try Self.css.numbers(raw)
            let actual = try #require(numbers.indices.contains(index) ? numbers[index] : nil)
            #expect(actual == expected)
        }
        #expect(Self.css.value(".lect", "grid-template-columns") == "minmax(0,1fr) \(Int(LectureMetrics.sidebar))px")
        #expect(Self.css.value(".video", "aspect-ratio") == "16/9")
        #expect(LectureMetrics.videoRatio == CGFloat(16) / 9)
        #expect(try Self.css.colour(".video", "background", dark: false) == LectureMetrics.videoBackground)
        #expect(try Self.css.colour(".pfull", "background", dark: true) == LectureMetrics.fullscreenBackground)
        #expect(try Self.css.colour(".vt", "color", dark: false) == LectureMetrics.timeInk)
    }

    /// News owns only layout glue; its insets, card gap and timestamp type follow the board CSS.
    @Test func newsLayoutFollowsCSS() throws {
        #expect(try Self.css.numbers(try #require(Self.css.value(".rcards", "gap"))).first == NewsMetrics.gap)
        #expect(try Self.css.numbers(try #require(Self.css.value(".row .m", "font-size"))).first == NewsMetrics.metaFont)
        let content = try Self.css.numbers(try #require(Self.css.value(".content", "padding")))
        #expect(content == [NewsMetrics.contentInsets.top, NewsMetrics.contentInsets.trailing,
                            NewsMetrics.contentInsets.bottom, NewsMetrics.contentInsets.leading])
        let scroll = try Self.css.numbers(try #require(Self.css.value(".scroll", "padding")))
        #expect(scroll == [0, NewsMetrics.scrollInset, NewsMetrics.scrollInset])
        let source = try String(contentsOf: Self.root.appendingPathComponent("docs/new-ui/design/Prototipo.dc.html"), encoding: .utf8)
        let start = try #require(source.range(of: "<sc-if value=\"{{isNews}}\""))
        let end = try #require(source[start.lowerBound...].range(of: "</section>"))
        let news = String(source[start.lowerBound..<end.upperBound])
        let radiusPattern = try NSRegularExpression(pattern: #"--x: \{\{n.col\}\}; border-radius: ([0-9]+)px"#)
        let radius = try #require(radiusPattern.firstMatch(in: news, range: NSRange(news.startIndex..., in: news)))
        let number = String(news[try #require(Range(radius.range(at: 1), in: news))])
        #expect(Double(number) == Double(NewsMetrics.recordingRadius))
        #expect(news.contains("padding-top: \(Int(NewsMetrics.scrollTop))px"))
    }

    /// Onboarding-specific layout and aura values are checked against the real selectors,
    /// including the dark palette. This covers the new frame, action row and folder recipe.
    @Test func onboardingRecipesFollowCSS() throws {
        let checks: [(String, String, CGFloat, Int)] = [
            (".obw", "width", OnboardingMetrics.width, 0),
            (".obw", "height", OnboardingMetrics.height, 0),
            (".obw", "border-radius", OnboardingMetrics.radius, 0),
            (".obb", "gap", OnboardingMetrics.gap, 0),
            (".obb", "padding", OnboardingMetrics.top, 0),
            (".obb", "padding", OnboardingMetrics.horizontal, 1),
            (".obb h1", "font-size", OnboardingMetrics.title, 0),
            (".obb p", "font-size", OnboardingMetrics.paragraph, 0),
            (".obb p", "max-width", OnboardingMetrics.paragraphWidth, 0),
            (".chooser", "gap", OnboardingMetrics.chooserGap, 0),
            (".obf", "padding", OnboardingMetrics.footerVertical, 0),
            (".obf", "padding", OnboardingMetrics.footerHorizontal, 1),
            (".obf small", "font-size", OnboardingMetrics.footerFont, 0),
            (".choice .ct", "gap", OnboardingMetrics.choiceTextGap, 0),
            (".obw .aura i", "width", OnboardingPaint.blobWidth, 0),
            (".obw .aura i", "height", OnboardingPaint.blobHeight, 0)
        ]
        for (selector, property, actual, index) in checks {
            let raw = try #require(Self.css.value(selector, property))
            let values = try Self.css.numbers(raw)
            #expect(actual == values[index], "\(selector) \(property)")
        }
        #expect(Self.css.value(".choice.on", "box-shadow") == "0 0 0 2px var(--accent)")
        #expect(OnboardingMetrics.selectedRing == 2)
        #expect(Self.css.value(".obb p", "line-height") == "1.5")
        #expect(OnboardingMetrics.paragraphLineHeight == 1.5)
        // A paragraph line is 19.5 pt as in the browser: natural height plus the CSS extra.
        #expect(CSSLineHeight.natural(OnboardingMetrics.paragraph) + CSSLineHeight.extra(OnboardingMetrics.paragraph, 1.5) == 19.5)
        #expect(Self.css.value(".obb h1", "letter-spacing") == "-.01em")
        #expect(OnboardingMetrics.titleLetterSpacing == -OnboardingMetrics.title * 0.01)
        #expect(Self.css.value(".aura i", "filter") == "blur(70px)")
        #expect(OnboardingPaint.blur == 70)
        #expect(Double(try Self.css.numbers(try #require(Self.css.value(".aura i", "opacity")))[0]) == OnboardingPaint.lightOpacity)
        #expect(Double(try Self.css.numbers(try #require(Self.css.value(".mac.dark .aura i", "opacity")))[0]) == OnboardingPaint.darkOpacity)
        for (index, token) in OnboardingPaint.aura.enumerated() {
            for dark in [false, true] {
                // The inherited --aN value is resolved through the corresponding blob.
                let expected = try Self.css.colour(".aura .b\(index + 1)", "background", dark: dark)
                #expect(token.value(for: dark ? .dark : .light) == expected)
            }
        }
        let source = try String(contentsOf: Self.root.appendingPathComponent("docs/new-ui/design/Prototipo.dc.html"), encoding: .utf8)
        let folder = try #require(source.range(of: #"<span class="fold" style="--c: #0a7aff;[^\n]+"#, options: .regularExpression))
        let recipe = String(source[folder])
        #expect(recipe.contains("width: \(Int(OnboardingMetrics.folderWidth))px"))
        #expect(recipe.contains("height: \(Int(OnboardingMetrics.folderHeight))px"))
        #expect(recipe.contains("margin-top: \(Int(OnboardingMetrics.folderTop))px"))
    }

    /// CSS flex:none keeps the segment intrinsic even when its parent offers extra space.
    /// Check the policy used by the item frames without depending on system font measurements.
    @MainActor @Test func segmentsUseContentWidthByDefault() {
        let segment = ComponentSegment(items: [], selection: .constant(""))
        #expect(Self.css.value(".seg", "flex") == "none")
        #expect(segment.sizing.maxWidth == nil)
        #expect(ComponentSegment.Sizing.fill.maxWidth == .infinity)
    }

    /// The course page (#339) takes every colour from `BeepbarStyle.Tokens` and every size from
    /// `ComponentMetrics`: its sources hold no `Color(...)`, hex or named system colour. Guards against a literal
    /// paint that would not follow dark mode, the accent or the course's colour.
    @Test func courseLessonsSourcesHoldNoLiteralColours() throws {
        let files = ["CourseLessonsScreen", "CourseLessonsStates", "CourseScreen", "Components/ComponentLessonList"]
        let forbidden = try [#"Color\("#, #"Color\.(red|green|blue|orange|yellow|gray|black|white|pink|purple)\b"#, #"NSColor\."#, #"\.(red|green|orange|yellow)\b"#,
                             #"#[0-9A-Fa-f]{6}\b"#, #"0x[0-9A-Fa-f]{6}"#, #"\.foregroundColor\("#].map { try NSRegularExpression(pattern: $0) }
        for name in files {
            let url = Self.root.appendingPathComponent("Sources/BeepbarApp/\(name).swift")
            let source = try String(contentsOf: url, encoding: .utf8)
            for line in source.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                let text = String(line)
                for pattern in forbidden {
                    #expect(pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil, "\(name): literal colour in `\(text)`")
                }
            }
        }
    }

    /// Every size/padding/font consumed by the component recipes must follow the actual CSS.
    /// A CSS edit or a Swift metric edit fails this test, including inherited body type.
    @Test func componentDimensionsFollowCSS() throws {
        let checks: [(String, String, CGFloat, Int)] = [
            (".btn", "height", ComponentMetrics.button.height, -1),
            (".btn", "border-radius", ComponentMetrics.button.radius, -1),
            (".btn", "padding", ComponentMetrics.button.horizontal, 1),
            (".btn", "gap", ComponentMetrics.button.gap, -1),
            (".mac", "font-size", ComponentMetrics.button.font, -1),
            (".btn.lg2", "height", ComponentMetrics.largeButton.height, -1),
            (".btn.lg2", "border-radius", ComponentMetrics.largeButton.radius, -1),
            (".btn.lg2", "padding", ComponentMetrics.largeButton.horizontal, 1),
            (".icb", "width", ComponentMetrics.icon.width, -1),
            (".icb", "height", ComponentMetrics.icon.height, -1),
            (".icb", "border-radius", ComponentMetrics.icon.radius, -1),
            (".tile", "width", ComponentMetrics.footerIcon.width, -1),
            (".tile", "height", ComponentMetrics.footerIcon.height, -1),
            (".seg", "border-radius", ComponentMetrics.segment.radius, -1),
            (".seg", "padding", ComponentMetrics.segment.padding, 0),
            (".seg", "gap", ComponentMetrics.segment.gap, -1),
            (".seg button", "height", ComponentMetrics.segmentItem.height, -1),
            (".seg button", "padding", ComponentMetrics.segmentItem.horizontal, 1),
            (".seg button", "border-radius", ComponentMetrics.segmentItem.radius, -1),
            (".seg button", "font-size", ComponentMetrics.segmentItem.font, -1),
            (".seg button", "gap", ComponentMetrics.segmentItem.gap, -1),
            (".bdg", "padding", ComponentMetrics.segBadge.horizontal, 1),
            (".seg .bdg", "height", ComponentMetrics.segBadge.height, -1),
            (".seg .bdg", "min-width", ComponentMetrics.segBadge.width, -1),
            (".seg .bdg", "font-size", ComponentMetrics.segBadge.font, -1),
            (".tabs", "padding", ComponentMetrics.tabs.padding, 0),
            (".tabs", "border-radius", ComponentMetrics.tabs.radius, -1),
            (".tabs", "gap", ComponentMetrics.tabs.gap, -1),
            (".tab", "width", ComponentMetrics.tab.width, -1),
            (".tab", "height", ComponentMetrics.tab.height, -1),
            (".tab", "border-radius", ComponentMetrics.tab.radius, -1),
            (".tab", "gap", ComponentMetrics.tab.gap, -1),
            (".tab", "font-size", ComponentMetrics.tab.font, -1),
            (".chk", "width", ComponentMetrics.checkbox.width, -1),
            (".chk", "height", ComponentMetrics.checkbox.height, -1),
            (".chk", "border-radius", ComponentMetrics.checkbox.radius, -1),
            (".chk i", "width", ComponentMetrics.checkmark.width, -1),
            (".chk i", "height", ComponentMetrics.checkmark.height, -1),
            (".chk i", "border-radius", ComponentMetrics.checkmark.radius, -1),
            (".radio", "width", ComponentMetrics.radio.width, -1),
            (".radio", "height", ComponentMetrics.radio.height, -1),
            (".tg", "width", ComponentMetrics.toggle.width, -1),
            (".tg", "height", ComponentMetrics.toggle.height, -1),
            (".tg", "border-radius", ComponentMetrics.toggle.radius, -1),
            (".tg::after", "width", ComponentMetrics.thumb.width, -1),
            (".tg::after", "height", ComponentMetrics.thumb.height, -1),
            (".tg::after", "top", ComponentMetrics.thumb.top, -1),
            (".tg::after", "left", ComponentMetrics.thumb.left, -1),
            (".pop", "height", ComponentMetrics.popup.height, -1),
            (".pop", "border-radius", ComponentMetrics.popup.radius, -1),
            (".pop", "gap", ComponentMetrics.popup.gap, -1),
            (".pop", "font-size", ComponentMetrics.popup.font, -1),
            (".fld", "height", ComponentMetrics.field.height, -1),
            (".fld", "border-radius", ComponentMetrics.field.radius, -1),
            (".fld", "padding", ComponentMetrics.field.horizontal, 1),
            (".pill", "height", ComponentMetrics.pill.height, -1),
            (".pill", "border-radius", ComponentMetrics.pill.radius, -1),
            (".pill", "padding", ComponentMetrics.pill.horizontal, 1),
            (".pill", "font-size", ComponentMetrics.pill.font, -1),
            (".k", "min-width", ComponentMetrics.keycap.width, -1),
            (".k", "height", ComponentMetrics.keycap.height, -1),
            (".k", "border-radius", ComponentMetrics.keycap.radius, -1),
            (".k", "padding", ComponentMetrics.keycap.horizontal, 1),
            (".k", "font-size", ComponentMetrics.keycap.font, -1),
            (".kk", "gap", ComponentMetrics.keys.gap, -1),
            (".row", "height", ComponentMetrics.row.height, -1),
            (".row", "border-radius", ComponentMetrics.row.radius, -1),
            (".row", "padding", ComponentMetrics.row.horizontal, 1),
            (".row", "gap", ComponentMetrics.row.gap, -1),
            (".cab", "height", ComponentMetrics.badge.height, -1),
            (".cab", "min-width", ComponentMetrics.badge.width, -1),
            (".cab", "border-radius", ComponentMetrics.badge.radius, -1),
            (".cab", "padding", ComponentMetrics.badge.horizontal, 1),
            (".cab", "font-size", ComponentMetrics.badge.font, -1),
            (".prog", "width", ComponentMetrics.progress.width, -1),
            (".prog", "height", ComponentMetrics.progress.height, -1),
            (".prog", "border-radius", ComponentMetrics.progress.radius, -1),
            (".fi", "width", ComponentMetrics.file.width, -1),
            (".fi", "height", ComponentMetrics.file.height, -1),
            (".fi", "padding-bottom", ComponentMetrics.file.bottom, -1),
            (".fi b", "font-size", ComponentMetrics.fileLabel.font, -1),
            (".fi b", "border-radius", ComponentMetrics.fileLabel.radius, -1),
            (".fi b", "padding", ComponentMetrics.fileLabel.horizontal, 1),
            (".fold", "width", ComponentMetrics.folder.width, -1),
            (".fold", "height", ComponentMetrics.folder.height, -1),
            (".disc", "width", ComponentMetrics.disclosure.width, -1),
            (".disc", "height", ComponentMetrics.disclosure.height, -1),
            (".thead", "height", ComponentMetrics.header.height, -1),
            (".thead", "padding", ComponentMetrics.header.horizontal, 1),
            (".thead", "font-size", ComponentMetrics.header.font, -1),
            (".thead", "gap", ComponentMetrics.header.gap, -1),
            (".tfoot", "height", ComponentMetrics.footer.height, -1),
            (".tfoot", "padding", ComponentMetrics.footer.horizontal, 1),
            (".tfoot", "font-size", ComponentMetrics.footer.font, -1),
            (".tfoot", "gap", ComponentMetrics.footer.gap, -1),
            (".grp", "font-size", ComponentMetrics.group.font, -1),
            (".pane", "border-radius", ComponentMetrics.pane.radius, -1),
            (".ph", "min-height", ComponentMetrics.paneHeader.height, -1),
            (".ph", "gap", ComponentMetrics.paneHeader.gap, -1),
            (".cbtn", "height", ComponentMetrics.coverButton.height, -1),
            (".cbtn", "border-radius", ComponentMetrics.coverButton.radius, -1),
            (".cbtn", "gap", ComponentMetrics.coverButton.gap, -1),
            (".cbtn .pl", "width", ComponentMetrics.playDisc.width, -1),
            (".cbtn .pl", "height", ComponentMetrics.playDisc.height, -1),
            (".vchip", "height", ComponentMetrics.videoChip.height, -1),
            (".vchip", "border-radius", ComponentMetrics.videoChip.radius, -1),
            (".vchip", "padding", ComponentMetrics.videoChip.horizontal, 1),
            (".vchip", "font-size", ComponentMetrics.videoChip.font, -1),
            (".vchip", "gap", ComponentMetrics.videoChip.gap, -1),
            (".sheet", "border-radius", ComponentMetrics.sheet.radius, -1),
            (".sheet", "padding", ComponentMetrics.sheet.padding, 0),
            (".sheet", "gap", ComponentMetrics.sheet.gap, -1),
            (".content", "gap", ComponentMetrics.contentGap, -1),
            (".scroll", "padding", ComponentMetrics.scrollPadding, 1),
            (".frm", "gap", ComponentMetrics.form.vertical, 0),
            (".frm", "gap", ComponentMetrics.form.horizontal, 1),
            (".alert", "width", ComponentMetrics.alert.width, -1),
            (".alert", "border-radius", ComponentMetrics.alert.radius, -1),
            (".alert", "gap", ComponentMetrics.alert.gap, -1),
            (".alert .ai", "width", ComponentMetrics.alertIcon.width, -1),
            (".alert .ai", "height", ComponentMetrics.alertIcon.height, -1),
            (".alert .ai", "border-radius", ComponentMetrics.alertIcon.radius, -1),
            (".alert h2", "font-size", ComponentMetrics.alertTitle.font, -1),
            (".alert p", "font-size", ComponentMetrics.alertMessage.font, -1),
            (".toast", "height", ComponentMetrics.toast.height, -1),
            (".toast", "border-radius", ComponentMetrics.toast.radius, -1),
            (".toast", "gap", ComponentMetrics.toast.gap, -1),
            (".toast", "font-size", ComponentMetrics.toast.font, -1),
            (".dd", "min-width", ComponentMetrics.menu.width, -1),
            (".dd", "padding", ComponentMetrics.menu.padding, 0),
            (".dd", "border-radius", ComponentMetrics.menu.radius, -1),
            (".mi", "min-height", ComponentMetrics.menuItem.height, -1),
            (".mi", "border-radius", ComponentMetrics.menuItem.radius, -1),
            (".mi", "gap", ComponentMetrics.menuItem.gap, -1),
            (".mi", "font-size", ComponentMetrics.menuItem.font, -1),
            (".mi .ks", "font-size", ComponentMetrics.menuKey.font, -1),
            (".av", "width", ComponentMetrics.avatar.width, -1),
            (".av", "height", ComponentMetrics.avatar.height, -1),
            (".av", "font-size", ComponentMetrics.avatar.font, -1),
            (".pcard", "border-radius", ComponentMetrics.card.radius, -1),
            (".pcard", "padding", ComponentMetrics.card.padding, 0),
            (".pcard", "gap", ComponentMetrics.card.gap, -1),
            (".hist", "height", ComponentMetrics.histogram.height, -1),
            (".hist", "gap", ComponentMetrics.histogram.gap, -1),
            (".hb", "border-radius", ComponentMetrics.histogramBar.radius, -1),
            (".pie", "width", ComponentMetrics.pie.width, -1),
            (".pie", "height", ComponentMetrics.pie.height, -1),
            (".dot", "width", ComponentMetrics.dot.width, -1),
            (".dot", "height", ComponentMetrics.dot.height, -1),
            (".cta", "height", ComponentMetrics.cta.height, -1),
            (".cta", "border-radius", ComponentMetrics.cta.radius, -1),
            (".cta", "gap", ComponentMetrics.cta.gap, -1),
            (".mk", "height", ComponentMetrics.mark.height, -1),
            (".mk", "border-radius", ComponentMetrics.mark.radius, -1),
            (".mk", "font-size", ComponentMetrics.mark.font, -1),
            (".mk", "gap", ComponentMetrics.mark.gap, -1),
            (".opt", "border-radius", ComponentMetrics.option.radius, -1),
            (".opt", "padding", ComponentMetrics.option.vertical, 0),
            (".opt", "padding", ComponentMetrics.option.horizontal, 1),
            (".opt", "gap", ComponentMetrics.option.gap, -1),
            (".choice", "border-radius", ComponentMetrics.choice.radius, -1),
            (".choice", "padding", ComponentMetrics.choice.vertical, 0),
            (".choice", "padding", ComponentMetrics.choice.horizontal, 1),
            (".choice", "gap", ComponentMetrics.choice.gap, -1),
            (".rc", "border-radius", ComponentMetrics.resolve.radius, -1),
            (".rc", "padding", ComponentMetrics.resolve.padding, 0),
            (".rc", "gap", ComponentMetrics.resolve.gap, -1),
            (".grpbox", "border-radius", ComponentMetrics.groupBox.radius, -1),
            (".gt", "font-size", ComponentMetrics.settingsGroupTitle.font, -1),
            (".gt", "padding", ComponentMetrics.settingsGroupTitle.horizontal, 1),
            (".gt", "padding", ComponentMetrics.settingsGroupTitle.bottom, 2),
            (".setb", "padding", ComponentMetrics.settingsBody.top, 0),
            (".setb", "padding", ComponentMetrics.settingsBody.horizontal, 1),
            (".setb", "padding", ComponentMetrics.settingsBody.bottom, 2),
            (".setb", "gap", ComponentMetrics.settingsBody.gap, -1),
            (".fr", "min-height", ComponentMetrics.formRow.height, -1),
            (".fr", "padding", ComponentMetrics.formRow.vertical, 0),
            (".fr", "padding", ComponentMetrics.formRow.horizontal, 1),
            (".fr", "gap", ComponentMetrics.formRow.gap, -1),
            (".calm", "min-height", ComponentMetrics.calm.height, -1),
            (".calm", "border-radius", ComponentMetrics.calm.radius, -1),
            (".calm", "font-size", ComponentMetrics.calm.font, -1),
            (".calm", "gap", ComponentMetrics.calm.gap, -1),
            (".selbar", "height", ComponentMetrics.selection.height, -1),
            (".selbar", "border-radius", ComponentMetrics.selection.radius, -1),
            (".selbar", "gap", ComponentMetrics.selection.gap, -1),
            (".kbs", "width", ComponentMetrics.keySheet.width, -1),
            (".kbs", "border-radius", ComponentMetrics.keySheet.radius, -1),
            (".kbs", "gap", ComponentMetrics.keySheet.gap, -1),
            (".kr", "height", ComponentMetrics.keyRow.height, -1),
            (".kr", "font-size", ComponentMetrics.keyRow.font, -1),
            (".kr", "gap", ComponentMetrics.keyRow.gap, -1),
            (".srch", "width", ComponentMetrics.search.width, -1),
            (".srch", "gap", ComponentMetrics.search.gap, -1),
            (".srch", "padding", ComponentMetrics.search.horizontal, 1),
            (".cap", "height", ComponentMetrics.capsule.height, -1),
            (".cap", "border-radius", ComponentMetrics.capsule.radius, -1),
            (".vtg button", "width", ComponentMetrics.viewToggle.width, -1),
            (".vtg button", "height", ComponentMetrics.viewToggle.height, -1),
            (".vtg button", "border-radius", ComponentMetrics.viewToggle.radius, -1),
            (".bn", "min-height", ComponentMetrics.banner.height, -1),
            (".bn", "border-radius", ComponentMetrics.banner.radius, -1),
            (".bn", "gap", ComponentMetrics.banner.gap, -1),
            (".hi", "width", ComponentMetrics.statusIcon.width, -1),
            (".hi", "height", ComponentMetrics.statusIcon.height, -1),
            (".resume", "padding", ComponentMetrics.resume.padding, 0),
            (".resume", "border-radius", ComponentMetrics.resume.radius, -1),
            (".resume", "gap", ComponentMetrics.resume.gap, -1),
            (".vctl", "height", ComponentMetrics.player.height, -1),
            (".vctl", "border-radius", ComponentMetrics.player.radius, -1),
            (".vctl", "gap", ComponentMetrics.player.gap, -1),
            (".vctl", "padding", ComponentMetrics.player.horizontal, 1),
            (".scrub", "height", ComponentMetrics.scrubber.height, -1),
            (".osteps", "gap", ComponentMetrics.steps.gap, -1),
            (".osteps", "font-size", ComponentMetrics.steps.font, -1),
            (".osteps i", "width", ComponentMetrics.step.width, -1),
            (".osteps i", "height", ComponentMetrics.step.height, -1),
            (".osteps i", "font-size", ComponentMetrics.step.font, -1),
            (".tree", "border-radius", ComponentMetrics.tree.radius, -1),
            (".tree", "padding", ComponentMetrics.tree.vertical, 0),
            (".tree", "padding", ComponentMetrics.tree.horizontal, 1),
            (".tree", "gap", ComponentMetrics.tree.gap, -1),
            (".tree", "font-size", ComponentMetrics.tree.font, -1),
            (".cover", "height", ComponentMetrics.cover.height, -1),
            (".cover", "border-radius", ComponentMetrics.cover.radius, -1),
            (".cover", "padding", ComponentMetrics.cover.padding, 0),
            (".cover", "gap", ComponentMetrics.cover.gap, -1),
            // The course page (#339): cover and panes, and the cover's status and counts.
            (".split", "gap", ComponentMetrics.courseGap, -1),
            (".cover .cm", "gap", ComponentMetrics.coverMetaGap, -1),
            (".logo.big", "width", ComponentMetrics.brand.width, -1),
            (".logo.big", "height", ComponentMetrics.brand.height, -1),
            (".logo.big", "border-radius", ComponentMetrics.brand.radius, -1),
            (".logo.sm", "width", ComponentMetrics.brandSmall.width, -1),
            (".logo.sm", "height", ComponentMetrics.brandSmall.height, -1),
            (".logo.sm", "border-radius", ComponentMetrics.brandSmall.radius, -1),
            (".ql", "width", ComponentMetrics.quickLook.width, -1),
            (".ql", "height", ComponentMetrics.quickLook.height, -1),
            (".ql", "border-radius", ComponentMetrics.quickLook.radius, -1),
            (".qlh", "height", ComponentMetrics.quickHeader.height, -1),
            (".qlh", "padding", ComponentMetrics.quickHeader.horizontal, 1),
            (".qlh", "gap", ComponentMetrics.quickHeader.gap, -1),
            (".qlb", "padding", ComponentMetrics.quickBody.padding, 0),
            (".qlb", "gap", ComponentMetrics.quickBody.gap, -1),
            (".thumbs", "width", ComponentMetrics.quickThumbs.width, -1),
            (".thumbs", "gap", ComponentMetrics.quickThumbs.gap, -1),
            (".thumbs button", "height", ComponentMetrics.quickThumb.height, -1),
            (".thumbs button", "border-radius", ComponentMetrics.quickThumb.radius, -1),
            (".vpop", "width", ComponentMetrics.videoMenu.width, -1),
            (".vpop", "padding", ComponentMetrics.videoMenu.padding, 0),
            (".vpop", "border-radius", ComponentMetrics.videoMenu.radius, -1),
            (".nxt", "width", ComponentMetrics.nextCard.width, -1),
            (".nxt", "padding", ComponentMetrics.nextCard.padding, 0),
            (".nxt", "border-radius", ComponentMetrics.nextCard.radius, -1),
            (".nxt", "gap", ComponentMetrics.nextCard.gap, -1),
            (".swr", "gap", ComponentMetrics.swatches.gap, -1),
            (".swr button", "width", ComponentMetrics.swatch.width, -1),
            (".swr button", "height", ComponentMetrics.swatch.height, -1),
            (".ppl button", "height", ComponentMetrics.materialChip.height, -1),
            (".ppl button", "padding", ComponentMetrics.materialChip.horizontal, 1),
            (".ppl button", "border-radius", ComponentMetrics.materialChip.radius, -1),
            (".ppl button", "font-size", ComponentMetrics.materialChip.font, -1),
            (".ppl button", "gap", ComponentMetrics.materialChip.gap, -1),
            (".pdone", "height", ComponentMetrics.doneSummary.height, -1),
            (".pdone", "padding", ComponentMetrics.doneSummary.horizontal, 1),
            (".pdone", "font-size", ComponentMetrics.doneSummary.font, -1),
            (".pdone", "gap", ComponentMetrics.doneSummary.gap, -1),
        ]
        for (selector, property, actual, index) in checks {
            let declaration = try #require(Self.css.value(selector, property), "Missing \(selector) { \(property) }")
            // `border-radius:50%` is half of the rule's own width.
            if declaration.hasSuffix("%"), property == "border-radius", let percent = Double(declaration.dropLast()),
               let width = Self.css.value(selector, "width") {
                #expect(CGFloat(percent) / 100 * (try Self.css.numbers(width))[0] == actual, "\(selector) { border-radius } CSS \(declaration), Swift \(actual)")
                continue
            }
            let values = try Self.css.numbers(declaration)
            let expected = try #require(values.indices.contains(max(0, index)) ? values[max(0, index)] : nil,
                                        "Unreadable \(selector) { \(property): \(declaration) }")
            #expect(actual == expected, "\(selector) { \(property) } CSS \(expected), Swift \(actual)")
        }
    }

    /// Expand CSS's one-to-four padding shorthand so every asymmetric edge is checked.
    /// A change to either the prototype or the metric fails, including inherited zero edges.
    @Test func asymmetricPaddingAndToggleMotionFollowCSS() throws {
        let checks: [(String, EdgeInsets)] = [
            (".pop", ComponentMetrics.popupPadding), (".ph", ComponentMetrics.paneHeaderPadding),
            (".cta", ComponentMetrics.ctaPadding), (".cbtn", ComponentMetrics.coverButtonPadding),
            (".cbtn.gl", ComponentMetrics.coverGhostPadding), (".mk", ComponentMetrics.markPadding),
            (".mk.undo", ComponentMetrics.undoPadding), (".toast", ComponentMetrics.toastPadding),
            (".alert", ComponentMetrics.alertPadding), (".kbs", ComponentMetrics.keySheetPadding),
            (".mi", ComponentMetrics.menuItemPadding), (".content", ComponentMetrics.contentPadding)
        ]
        for (selector, actual) in checks {
            let raw = try #require(Self.css.value(selector, "padding"))
            let values = try Self.css.numbers(raw)
            try #require((1...4).contains(values.count))
            let top = values[0]
            let right = values.count > 1 ? values[1] : top
            let bottom = values.count > 2 ? values[2] : top
            let left = values.count > 3 ? values[3] : right
            #expect(actual.top == top && actual.trailing == right && actual.bottom == bottom && actual.leading == left,
                    "\(selector) padding differs from \(raw)")
        }
        let width = try #require(Self.css.value(".tg:active::after", "width"))
        #expect(ComponentMetrics.togglePressedWidth == (try Self.css.numbers(width))[0])
        for (selector, travel) in [(".tg.on::after", ComponentMetrics.toggleTravel), (".tg.on:active::after", ComponentMetrics.togglePressedTravel)] {
            let transform = try #require(Self.css.value(selector, "transform"))
            try #require(transform.hasPrefix("translateX(") && transform.hasSuffix(")"))
            #expect(travel == (try Self.css.numbers(String(transform.dropFirst(11).dropLast())))[0])
        }
    }

    /// Component-specific literal paints and semantic references, including dark overrides.
    /// Guards against accidentally using the light switch thumb or an opaque video chip.
    @Test func componentColoursAndStatesFollowCSS() throws {
        let checks: [(String, String, ColorToken)] = [
            (".btn", "background", BeepbarStyle.Tokens.fill2),
            (".btn:hover", "background", BeepbarStyle.Tokens.selectionStrong),
            (".btn.prim", "background", BeepbarStyle.Tokens.accent),
            (".btn.prim", "color", BeepbarStyle.Tokens.onAccent),
            (".btn.bad", "color", BeepbarStyle.Tokens.badInk),
            (".btn.ghost:hover", "background", BeepbarStyle.Tokens.fill),
            (".icb", "color", BeepbarStyle.Tokens.secondary),
            (".icb:hover", "color", BeepbarStyle.Tokens.label),
            (".icb:hover", "background", BeepbarStyle.Tokens.fill2),
            (".icb.bad:hover", "color", BeepbarStyle.Tokens.badInk),
            (".icb.bad:hover", "background", BeepbarStyle.Tokens.badBackground),
            (".seg", "background", BeepbarStyle.Tokens.fill2),
            (".seg button", "color", BeepbarStyle.Tokens.secondary),
            (".seg button.on", "color", BeepbarStyle.Tokens.label),
            (".tab:hover", "background", BeepbarStyle.Tokens.fill),
            (".tab.on", "background", BeepbarStyle.Tokens.selectionStrong),
            (".tg.on", "background", BeepbarStyle.Tokens.accent),
            (".pop", "background", BeepbarStyle.Tokens.surface2),
            (".fld", "background", BeepbarStyle.Tokens.field),
            (".pill.new", "background", BeepbarStyle.Tokens.newBackground),
            (".pill.new", "color", BeepbarStyle.Tokens.newInk),
            (".pill.warn", "background", BeepbarStyle.Tokens.warnBackground),
            (".pill.warn", "color", BeepbarStyle.Tokens.warnInk),
            (".pill.upd", "background", BeepbarStyle.Tokens.fill2),
            (".k", "background", BeepbarStyle.Tokens.surface2),
            (".row:hover", "background", BeepbarStyle.Tokens.rowHover),
            (".row.sel", "background", BeepbarStyle.Tokens.rowSelected),
            (".chk.on i", "color", ComponentTokens.checkInk),
            (".prog", "background", BeepbarStyle.Tokens.fill2),
            (".fi", "background", BeepbarStyle.Tokens.surface2),
            (".pane", "background", BeepbarStyle.Tokens.surface),
            (".pcard", "background-color", BeepbarStyle.Tokens.fill),
            (".pcard:hover", "background-color", BeepbarStyle.Tokens.fill2),
            (".hb", "background", BeepbarStyle.Tokens.fill2),
            (".vchip", "background", ComponentTokens.videoChip),
            (".vchip:hover", "background", ComponentTokens.videoChipHover),
            (".cbtn", "background", ComponentTokens.coverButton),
            (".cbtn", "color", ComponentTokens.coverInk),
            (".cbtn.gl", "background", ComponentTokens.coverGhost),
            (".cta", "background", ComponentTokens.cta),
            (".mi .ic", "color", BeepbarStyle.Tokens.secondary),
            (".mi:hover .ic", "color", ComponentTokens.white),
            (".mk", "background", BeepbarStyle.Tokens.okBackground),
            (".mk", "color", BeepbarStyle.Tokens.okInk),
            (".mk.undo", "background", BeepbarStyle.Tokens.fill2),
            (".opt", "background", BeepbarStyle.Tokens.fill),
            (".opt:hover", "background", BeepbarStyle.Tokens.fill2),
            (".opt.def", "background", BeepbarStyle.Tokens.accent),
            (".choice", "background", BeepbarStyle.Tokens.surface),
            (".grpbox", "background", BeepbarStyle.Tokens.surface),
            (".calm", "background", BeepbarStyle.Tokens.fill),
            (".calm:hover", "background", BeepbarStyle.Tokens.fill2),
            (".bn", "background", BeepbarStyle.Tokens.warnBackground),
            (".tree", "background", BeepbarStyle.Tokens.fill),
            (".mi:hover", "background", BeepbarStyle.Tokens.new),
            (".mi.bad:hover", "background", BeepbarStyle.Tokens.bad),
            (".mi.dis", "color", BeepbarStyle.Tokens.tertiary),
            (".lnk", "color", BeepbarStyle.Tokens.newInk),
            (".lgm", "background", ComponentTokens.glassMenu),
            (".vctl .icb", "color", ComponentTokens.white),
            (".vctl .icb:hover", "background", ComponentTokens.videoIconHover),
            (".vpop", "background", ComponentTokens.videoMenu),
        ]
        // The ticked checkbox fills with a gradient that ends in the `ok` token (the old flat
        // `.chk.on i` background moved to `.chk i::before`); the ring on press uses `ok` too.
        let fill = try #require(Self.css.value(".chk i::before", "background"))
        #expect(fill.contains(",var(--ok) 70%)"), "the ticked checkbox no longer ends its gradient in the ok colour")
        for (selector, property, token) in checks {
            for dark in [false, true] {
                let expected = try Self.css.colour(selector, property, dark: dark)
                let actual = token.value(for: dark ? .dark : .light)
                #expect(actual == expected, "\(selector) \(property), dark \(dark): \(actual) vs \(expected)")
            }
        }
        // The helper resolves exact selectors, not arbitrary CSS specificity. Assert dark
        // hover against the higher-specificity .mac.dark .cta rule explicitly (#336).
        #expect(try Self.css.colour(".cta:hover", "background", dark: false) == ComponentTokens.ctaHover.light)
        #expect(try Self.css.colour(".mac.dark .cta", "background", dark: true) == ComponentTokens.ctaHover.dark)
        #expect(try Self.css.colour(".mac.dark .tg.on::after", "background", dark: true) == ComponentTokens.toggleThumb.dark)
        #expect(try Self.css.colour(".mac.dark .seg button.on", "background", dark: true) == ComponentTokens.segmentSelected.dark)
        #expect(try Self.css.colour(".seg button.on", "background", dark: false) == ComponentTokens.segmentSelected.light)
        #expect(Self.css.value(".btn:disabled", "opacity") == String(ComponentInteraction.disabledOpacity).replacingOccurrences(of: "0.", with: "."))
        #expect(Self.css.value(".choice:disabled", "opacity") == String(ComponentInteraction.choiceDisabledOpacity).replacingOccurrences(of: "0.", with: "."))
        // 7 Dec: one shared `:is(.btn,.icb,…):not(:disabled):active` rule; the reader splits a selector
        // list at every comma, so a member such as `.icb` carries its declarations.
        #expect(Self.css.value(".icb", "scale") == String(Double(ComponentInteraction.buttonScale)).replacingOccurrences(of: "0.", with: "."))
        #expect(Self.css.value(".chk:active i", "scale") == String(Double(ComponentInteraction.checkboxScale)).replacingOccurrences(of: "0.", with: "."))
        let outline = try #require(Self.css.value(":where(.mac) button:focus-visible", "outline"))
        let width = try #require(outline.split(separator: " ").first)
        #expect(ComponentMetrics.focusWidth == (try Self.css.numbers(String(width)))[0])
        let offset = try #require(Self.css.value(":where(.mac) button:focus-visible", "outline-offset"))
        #expect(ComponentMetrics.focusOffset == (try Self.css.numbers(offset))[0])
        #expect(ComponentMetrics.focusInset == (try Self.css.numbers(offset))[0] + (try Self.css.numbers(String(width)))[0] / 2)
    }

    /// Presses cannot alter disabled controls or override the user's Reduce Motion preference.
    @Test func pressFeedbackIsBoundedByAccessibilityAndEnabledState() {
        #expect(ComponentInteraction.scale(pressed: true, enabled: true, reduceMotion: false, amount: 0.97) == 0.97)
        #expect(ComponentInteraction.scale(pressed: true, enabled: false, reduceMotion: false, amount: 0.97) == 1)
        #expect(ComponentInteraction.scale(pressed: true, enabled: true, reduceMotion: true, amount: 0.97) == 1)
        #expect(ComponentInteraction.scale(pressed: false, enabled: true, reduceMotion: false, amount: 0.97) == 1)
    }

    /// The prototype ext() helper uses document colours, not the semantic red/green palette.
    /// A PDF using --bad, a violet ZIP using the old hue, or a missing notebook label fails here.
    @Test func documentColoursMatchPrototypeExamples() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("docs/new-ui/design/Prototipo.dc.html"), encoding: .utf8)
        // Extract just ext(name), so unrelated prototype code cannot satisfy these assertions.
        let helper = try #require(source.range(of: #"ext\(name\)\s*\{[^\n]+"#, options: .regularExpression))
        let mapping = String(source[helper])
        let entries = try NSRegularExpression(pattern: #"(\w+):\s*\['([^']+)',\s*'#([0-9a-fA-F]{6})'\]"#)
        let matches = entries.matches(in: mapping, range: NSRange(mapping.startIndex..., in: mapping))
        try #require(matches.count == 4)
        for match in matches {
            let ext = String(mapping[try #require(Range(match.range(at: 1), in: mapping))])
            let label = String(mapping[try #require(Range(match.range(at: 2), in: mapping))])
            let hex = String(mapping[try #require(Range(match.range(at: 3), in: mapping))])
            let colour = RGBA(hex: try #require(UInt32(hex, radix: 16)))
            for spelling in [ext, ext.uppercased()] {
                #expect(FileKindColor.label(for: spelling) == label)
                #expect(FileKindColor.rgba(for: spelling) == colour)
            }
        }
        let fallbackPattern = try NSRegularExpression(pattern: #"\|\|\s*\['([^']+)',\s*'#([0-9a-fA-F]{6})'\]"#)
        let fallback = try #require(fallbackPattern.firstMatch(in: mapping, range: NSRange(mapping.startIndex..., in: mapping)))
        let label = String(mapping[try #require(Range(fallback.range(at: 1), in: mapping))])
        let hex = String(mapping[try #require(Range(fallback.range(at: 2), in: mapping))])
        #expect(FileKindColor.label(for: "unknown") == label)
        #expect(FileKindColor.rgba(for: "unknown") == RGBA(hex: try #require(UInt32(hex, radix: 16))))
    }

    /// Repeated declarations, comma lists, and dark inheritance are real CSS behaviours.
    /// Nested animation/media blocks must not overwrite base metrics or be read as selectors.
    @Test func parserFailsClosedAndHandlesTheCascade() throws {
        let css = ComponentCSS(".mac{--fill:#fff}.mac.dark{--fill:rgba(1,2,3,.5)}.a,.b{height:20px;background:var(--fill)}@media(x){.a{height:999px}}.a{height:24px}")
        #expect(css.value(".a", "height") == "24px")
        #expect(css.value(".b", "height") == "20px")
        #expect(try css.colour(".a", "background", dark: true) == RGBA(1,2,3,0.5))
        #expect(css.value(".missing", "height") == nil)
        #expect(throws: ComponentCSS.ParseError.self) { try css.numbers("invalid") }
        #expect(throws: ComponentCSS.ParseError.self) { try css.colour(".missing", "color", dark: false) }
    }
}

/// A balanced, top-level CSS reader for metrics and colours, independent of production code.
private struct ComponentCSS {
    enum ParseError: Error { case unreadable(String) }
    private var rules: [String: [String: String]] = [:]
    init(_ source: String) {
        let source = source.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        var cursor = source.startIndex
        while cursor < source.endIndex, let open = source[cursor...].firstIndex(of: "{") {
            let selector = source[cursor..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            var end = source.index(after: open), depth = 1
            while end < source.endIndex && depth > 0 {
                if source[end] == "{" { depth += 1 }
                if source[end] == "}" { depth -= 1 }
                if depth > 0 { end = source.index(after: end) }
            }
            guard depth == 0 else { break }
            if !selector.hasPrefix("@") {
                var declarations: [String: String] = [:]
                for part in source[source.index(after: open)..<end].split(separator: ";") {
                    guard let colon = part.firstIndex(of: ":") else { continue }
                    declarations[part[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)] = part[part.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                for item in selector.split(separator: ",") {
                    rules[item.trimmingCharacters(in: .whitespacesAndNewlines), default: [:]].merge(declarations) { _, last in last }
                }
            }
            cursor = source.index(after: end)
        }
    }
    func value(_ selector: String, _ property: String) -> String? { rules[selector]?[property] }
    func numbers(_ value: String) throws -> [CGFloat] {
        try value.split(separator: " ").map { part in
            let raw = part.hasSuffix("px") ? String(part.dropLast(2)) : String(part)
            guard let number = Double(raw) else { throw ParseError.unreadable(value) }
            return CGFloat(number)
        }
    }
    func colour(_ selector: String, _ property: String, dark: Bool) throws -> RGBA {
        guard var raw = (dark ? value(".mac.dark " + selector, property) : nil) ?? value(selector, property) else { throw ParseError.unreadable(selector + property) }
        if raw.hasPrefix("var(--"), raw.hasSuffix(")") {
            let name = String(raw.dropFirst(4).dropLast())
            guard let resolved = (dark ? value(".mac.dark", name) : nil) ?? value(".mac", name) else { throw ParseError.unreadable(raw) }
            raw = resolved
        }
        if raw == "#fff" { raw = "#ffffff" }
        if raw.hasPrefix("#"), let hex = UInt32(raw.dropFirst(), radix: 16) { return RGBA(hex: hex) }
        if raw.hasPrefix("rgba("), raw.hasSuffix(")") {
            let numbers = raw.dropFirst(5).dropLast().split(separator: ",").compactMap { Double($0) }
            if numbers.count == 4 { return RGBA(numbers[0], numbers[1], numbers[2], numbers[3]) }
        }
        throw ParseError.unreadable(raw)
    }
}

extension ComponentCSSParityTests {
    /// A page must be able to wire Quick Look's visible Open action; a decorative empty button fails.
    @MainActor @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func quickLookOpenDispatchesTheCallersAction() async throws {
        var opened = 0
        let host = NSHostingView(rootView: ComponentQuickLook(title: "Lecture 15.pdf", subtitle: "1 / 3", pages: 3,
            selectedPage: .constant(0), open: { opened += 1 }) { Color.white })
        let window = componentTestWindow(host: host, size: NSSize(width: 780, height: 640))
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        var button: AnyObject?
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            button = componentAccessibilityElements(window).first { $0.accessibilityIdentifier?() == "component-quicklook-open" }
            if button != nil { break }
        }
        let open = try #require(button)
        #expect(open.accessibilityPerformPress?() == true)
        #expect(opened == 1)
    }

    /// .alert .ab .btn spans the 268 pt inner width, including primary and secondary actions.
    /// This catches a full-width stack whose buttons still have their intrinsic widths.
    @MainActor @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func alertButtonsFillTheDialog() async throws {
        let host = NSHostingView(rootView: ComponentAlert(title: tr("Non sincronizzare più NAML?", "Stop syncing NAML?"),
            message: tr("I file restano sul Mac.", "Files stay on your Mac.")) {
                Color.clear
            } actions: {
                ComponentButton(title: tr("Non sincronizzare", "Stop syncing"), kind: .primary).accessibilityIdentifier("alert-primary")
                ComponentButton(title: tr("Annulla", "Cancel")).accessibilityIdentifier("alert-cancel")
            })
        let window = componentTestWindow(host: host, size: host.fittingSize)
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        var buttons: [AnyObject] = []
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            buttons = componentAccessibilityElements(window).filter { ($0.accessibilityIdentifier?() ?? "").hasPrefix("alert-") }
            if buttons.count == 2 { break }
        }
        try #require(buttons.count == 2)
        for button in buttons {
            let frame = try #require(button.accessibilityFrame?())
            #expect(abs(frame.width - 268) < 1, "Alert button width \(frame.width), expected 268")
        }
    }

    /// The sheet form's label column is 120 pt in the CSS (`.frm`), read here because the grid
    /// template mixes a length with `minmax(...)`, which the dimension table cannot parse.
    @Test func sheetFormLabelColumnFollowsCSS() {
        #expect(Self.css.value(".frm", "grid-template-columns")?.hasPrefix("\(Int(ComponentMetrics.form.width))px ") == true)
        #expect(Self.css.value(".frm label", "text-align") == "right")
    }

    /// The rendered card's intrinsic height uses the same dimensions the CSS reader checks.
    @MainActor @Test func renderedGridCardUsesItsCSSMetrics() {
        let host = NSHostingView(rootView: CourseTile(model: StyleGallerySamples.courses[0], variant: .grid).frame(width: 360))
        #expect(host.fittingSize.height == 34 + ComponentMetrics.card.gap + ComponentMetrics.histogram.height + 2 * ComponentMetrics.card.padding)
        #expect(CourseTile.metrics(for: .grid).radius == ComponentMetrics.card.radius)
    }
}

@MainActor private func componentTestWindow<Content: View>(host: NSHostingView<Content>, size: NSSize) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFront(nil)
    return window
}

@MainActor private func componentAccessibilityElements(_ element: Any, depth: Int = 0) -> [AnyObject] {
    guard depth < 40 else { return [] }
    let object = element as AnyObject
    let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
    return [object] + children.flatMap { componentAccessibilityElements($0, depth: depth + 1) }
}

/// Home (slice 3a, issue #338): the layout constants it takes from `app.css`, and the rule that
/// its two source files carry no literal colour or fixed size of their own.
extension ComponentCSSParityTests {
    /// The 40 / 60 split, the pane and card gaps and the card tile follow the CSS.
    /// Guards against: a Swift edit to the proportions that the mockup does not have.
    @Test func homeLayoutFollowsCSS() throws {
        let css = Self.css
        func fr(_ value: String?) throws -> [CGFloat] {
            let text = try #require(value)
            return text.replacingOccurrences(of: "minmax(0,", with: "").replacingOccurrences(of: ")", with: "").split(separator: " ")
                .map { CGFloat(Double($0.replacingOccurrences(of: "fr", with: "")) ?? -1) }
        }
        let columns = try fr(css.value(".home", "grid-template-columns"))
        #expect(columns == [ComponentMetrics.homeColumns.left, ComponentMetrics.homeColumns.right])
        let rows = try fr(css.value(".hright", "grid-template-rows"))
        #expect(rows == [ComponentMetrics.homeRows.top, ComponentMetrics.homeRows.bottom])
        #expect(try css.numbers(#require(css.value(".home", "gap"))) == [ComponentMetrics.homeGap])
        #expect(try css.numbers(#require(css.value(".hright", "gap"))) == [ComponentMetrics.homeGap])
        #expect(try css.numbers(#require(css.value(".hcards", "gap"))) == [ComponentMetrics.homeCardGap])
        #expect(try css.numbers(#require(css.value(".pca .th", "width"))) == [ComponentMetrics.cardTile.width])
        #expect(try css.numbers(#require(css.value(".pca .th", "height"))) == [ComponentMetrics.cardTile.height])
        #expect(try css.numbers(#require(css.value(".pca .th", "border-radius"))) == [ComponentMetrics.cardTile.radius])
        // The card's rhythm: padding, row gap, the three rows' heights and the cap the cards grow to.
        let card = ComponentMetrics.card
        #expect(try css.numbers(#require(css.value(".pcard", "padding"))) == [card.padding])
        #expect(try css.numbers(#require(css.value(".pcard", "gap"))) == [card.gap])
        #expect(try css.numbers(#require(css.value(".pcard", "border-radius"))) == [card.radius])
        #expect(try css.numbers(#require(css.value(".pca", "height"))) == [ComponentMetrics.cardTile.height])
        #expect(try css.numbers(#require(css.value(".hist", "height"))) == [ComponentMetrics.histogram.height])
        #expect(try css.numbers(#require(css.value(".mk", "height"))) == [ComponentMetrics.mark.height])
        #expect(try css.numbers(#require(css.value(".hcards .pcard", "max-height"))) == [ComponentMetrics.homeCardMaxHeight])
        #expect(css.value(".hcards .pcard", "justify-content") == "space-between")
        #expect(css.value(".hcards .pcard", "flex") == "1 1 0")
        #expect(try css.numbers(#require(css.value(".dot", "width"))) == [ComponentMetrics.statusDot])
        #expect(try css.numbers(#require(css.value(".cdot", "width"))) == [ComponentMetrics.courseDot.width])
        #expect(try css.numbers(#require(css.value(".cdot", "height"))) == [ComponentMetrics.courseDot.height])
    }

    /// Home is built only from components and tokens: no `Color(`, white/black, hex or RGBA
    /// literal, no `.system(size:)` font and no `frame(width:|height:)` with a number in its two
    /// files. Guards against a hand-picked colour or size creeping in beside the tokens.
    @Test func homeSourcesHaveNoLiteralColoursOrSizes() throws {
        let sources = Self.root.appendingPathComponent("Sources/BeepbarApp")
        for name in ["HomeScreen.swift", "HomeModel.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for pattern in [#"\bColor\("#, #"\bNSColor\b"#, #"\.(white|black|red|green|blue|orange|yellow|gray|pink|purple)\b"#, #"RGBA\("#, #"hex:"#, #"#colorLiteral"#,
                            #"\.system\(size:"#, #"\.frame\([^)]*\b(width|height): *[0-9]"#] {
                #expect(code.range(of: pattern, options: .regularExpression) == nil, "\(name) matches \(pattern)")
            }
        }
    }
}

/// Review regressions exercise real SwiftUI composition and actions with synthetic data only.
extension ProbeHostedUI {
@MainActor @Suite(.serialized) struct CourseMaterialsPresentationTests {
    /// Polls an element's accessibility frame until `landed` holds (at most two seconds): the overlays
    /// slide in with the 7 Dec motion, so a frame read right after the element appears is mid-flight.
    /// The one real-time wait of these overlay tests; a frame that never lands fails the caller's own `#expect`.
    private func settleFrame(of element: AnyObject, _ landed: (CGRect) -> Bool) async {
        for _ in 0..<750 {
            if let frame = element.accessibilityFrame?(), landed(frame) { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    #if DEBUG
    /// Use the real shell, CourseScreen HSplitView, materials slot and both overlay scopes.
    /// Injecting only the fixture state avoids relying on launch arguments in the test runner.
    private func materialsShell(state: String, scheme: ColorScheme) -> some View {
        let controller = ShellPreview.sampleController()
        let router = ShellRouter()
        router.go(.course(101))
        return BeepbarShellView(authentication: controller, recordings: controller.recordings, router: router)
            .environment(\.courseMaterialsPreviewState, state)
            .preferredColorScheme(scheme)
    }

    #endif

    /// Quick Look must open from the harness fixture itself in both appearances, centred
    /// above the real split pane. Closing it must also update the deferred preference host.
    @Test func quickLookFloatsAbovePane() async throws {
        #if DEBUG
        for scheme in [ColorScheme.light, .dark] {
            let probe = QuickLookLayoutProbe()
            let host = NSHostingView(rootView: materialsShell(state: "quicklook", scheme: scheme)
                .environment(\.quickLookProbe, probe))
            let window = componentTestWindow(host: host, size: NSSize(width: 1280, height: 760))
            AssistiveClient.acquire()
            defer { window.close(); AssistiveClient.release() }
            for size in [NSSize(width: 1280, height: 760), NSSize(width: 1100, height: 700)] {
                window.setContentSize(size)
                host.layoutSubtreeIfNeeded()
                // The overlay host covers the detail column: the window minus the sidebar column.
                // Centring on the whole window (or clipping to Materials) fails these checks.
                var page = host.convertToScreenBounds()
                let windowSize = page.size
                page.origin.x += ShellMetrics.columnWidth; page.size.width -= ShellMetrics.columnWidth
                // 7 Dec: the panel keeps the mockup's offset from the window corner (`.ql { left: 300px;
                // top: 70px }` on a 1280 × 820 board), not the page centre, clamped inside the page. The
                // vertical offset is down, so in AppKit's bottom-up screen space it lowers `midY`.
                // Mutation: drop `quickLookShift` (centred again) or its clamp.
                let size = CGSize(width: min(ComponentMetrics.quickLook.width, page.width), height: min(ComponentMetrics.quickLook.height, page.height))
                let wantedLeft: CGFloat = 300 + (windowSize.width - 1280) / 2 - ShellMetrics.columnWidth
                // The page host's top edge sits 16 pt below the window's top edge in this shell
                // (`panelRadius`-high band above the content), measured with the real layout.
                let wantedTop: CGFloat = 70 + (windowSize.height - 820) / 2 - ShellMetrics.panelRadius
                let left: CGFloat = max(0, min(wantedLeft, page.width - size.width))
                let top: CGFloat = max(0, min(wantedTop, page.height - size.height))
                let shiftX: CGFloat = left - (page.width - size.width) / 2
                let shiftY: CGFloat = top - (page.height - size.height) / 2
                let expected = CGPoint(x: page.midX + shiftX, y: page.midY - shiftY)
                let bounds = host.convertToScreenBounds()
                let landed = XCTestExpectation(description: "Quick Look reached its final frame")
                probe.changed = { local in
                    guard let local, abs(local.width - size.width) < 1, abs(local.height - size.height) < 1,
                          abs(bounds.minX + local.midX - expected.x) < 1,
                          abs(bounds.maxY - local.midY - expected.y) < 1 else { return }
                    landed.fulfill()
                }
                probe.changed?(probe.frame)
                let result = await XCTWaiter.fulfillment(of: [landed], timeout: 10)
                try #require(result == .completed, "Quick Look missing or misplaced for \(scheme), \(windowSize), last frame \(String(describing: probe.frame)), expected screen center \(expected)")
                let local = try #require(probe.frame)
                let frame = CGRect(x: bounds.minX + local.minX, y: bounds.maxY - local.maxY,
                                   width: local.width, height: local.height)
                #expect(abs(frame.width - min(ComponentMetrics.quickLook.width, page.width)) < 1)
                #expect(abs(frame.height - min(ComponentMetrics.quickLook.height, page.height)) < 1)
                #expect(abs(frame.midX - expected.x) < 1)
                #expect(abs(frame.midY - expected.y) < 1)
                #expect(page.contains(frame))
                #expect(frame.width > 420) // Cannot be a panel clipped/sized to Materials.
            }
            let close = try #require(componentAccessibilityElements(window).first {
                $0.accessibilityLabel?() == tr("Chiudi", "Close") && $0.accessibilityRole?() == .button
            }, "Missing Quick Look Close button")
            let changed = XCTestExpectation(description: "Quick Look disappeared")
            probe.changed = { if $0 == nil { changed.fulfill() } }
            try #require(close.accessibilityPerformPress?() == true)
            let result = await XCTWaiter.fulfillment(of: [changed], timeout: 10)
            #expect(result == .completed && probe.frame == nil, "Quick Look remained mounted after Close")
        }
        #endif
    }

    /// The actual shell/harness path must align Rename with Lecture 22, as on AppCourseCtx.
    /// Centring the entire tall menu on the row puts it over Slide and fails this assertion.
    /// Native right-click anchoring remains AppKit-owned; no synthetic gestures are needed.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func contextMenuFollowsRow() async throws {
        #expect(ComponentMenu.opaqueColor.light.alpha == 1)
        #expect(ComponentMenu.opaqueColor.dark.alpha == 1)
        #if DEBUG
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: materialsShell(state: "context", scheme: scheme))
            let window = componentTestWindow(host: host, size: NSSize(width: 1280, height: 760))
            AssistiveClient.acquire()
            defer { window.close(); AssistiveClient.release() }
            for size in [NSSize(width: 1280, height: 760), NSSize(width: 1100, height: 700)] {
                window.setContentSize(size)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
                let menu = try await element("materials-context", host: host, window: window)
                let row = try await element("materials-file-l22", host: host, window: window)
                let rename = try await element("component-menu-item-rename", host: host, window: window)
                // Wait for the position asserted below: near the page's edge the menu is clamped
                // and never lines up with the row.
                for _ in 0..<100 {
                    let menuFrame = try #require(menu.accessibilityFrame?())
                    let rowFrame = try #require(row.accessibilityFrame?())
                    let renameFrame = try #require(rename.accessibilityFrame?())
                    let page = host.convertToScreenBounds()
                    let expectedY = min(max(rowFrame.midY, page.minY + renameFrame.midY - menuFrame.minY),
                                        page.maxY - (menuFrame.maxY - renameFrame.midY))
                    if abs(renameFrame.midY - expectedY) < 2 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let menuFrame = try #require(menu.accessibilityFrame?())
                let rowFrame = try #require(row.accessibilityFrame?())
                let renameFrame = try #require(rename.accessibilityFrame?())
                let page = host.convertToScreenBounds()
                let expectedY = min(max(rowFrame.midY, page.minY + renameFrame.midY - menuFrame.minY),
                                    page.maxY - (menuFrame.maxY - renameFrame.midY))
                #expect(abs(renameFrame.midY - expectedY) < 2, "page \(page) menu \(menuFrame), row \(rowFrame), rename \(renameFrame)")
                #expect(menuFrame.intersects(rowFrame))
                #expect(host.convertToScreenBounds().contains(menuFrame))
                for destination in ["Esercitazioni", "Problem set", "Esami", "I tuoi file"] {
                    let item = try await element("component-menu-item-move:" + destination, host: host, window: window)
                    #expect(item.isAccessibilityEnabled?() == false)
                }
            }
        }
        #endif
    }

    /// A narrow page wraps the whole message above the footer instead of clipping it inside
    /// the materials pane; no text is elided and Undo remains disabled for this fixture.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func trashBannerClearsFooter() async throws {
        let sentence = tr("«Problem set 8.pdf» nel Cestino · non verrà più scaricato", "“Problem set 8.pdf” in Trash · will no longer be downloaded")
        let bannerView = UndoBanner(text: sentence, icon: .trash, wraps: true, undo: {})
        #expect(bannerView.text == sentence)
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            Color.clear.frame(width: 80) // Synthetic sidebar: the toast must not centre in the pane.
            Color.clear
                .preference(key: ComponentMaterialsOverlayKey.self, value: [.init(kind: .trash, content: { _ in
                    AnyView(bannerView
                        .disabled(true).accessibilityIdentifier("materials-trash"))
                })])
                .frame(width: 140, height: 300).modifier(ComponentMaterialsOverlayHost(scope: .page))
        }.frame(width: 220, height: 300).modifier(ComponentMaterialsOverlayHost(scope: .window)))
        let window = componentTestWindow(host: host, size: NSSize(width: 220, height: 300))
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        let banner = try await element("materials-trash", host: host, window: window)
        let page = host.convertToScreenBounds()
        // The banner slides in (7 Dec motion pass); measure it once it has landed above the footer.
        await settleFrame(of: banner) { $0.minY >= page.minY + ComponentMetrics.footer.height }
        let frame = try #require(banner.accessibilityFrame?())
        #expect(abs(frame.midX - page.midX) < 1)
        #expect(frame.minY >= page.minY + ComponentMetrics.footer.height)
        #expect(frame.width <= page.width)
        #expect(frame.height > ComponentMetrics.toast.height)
        // Hosted SwiftUI Text has no AX label; identify the rendered message and check its
        // supplied model above. Its full wrapped bounds must remain inside the banner.
        let message = try await element("component-undo-message", host: host, window: window)
        let messageFrame = try #require(message.accessibilityFrame?())
        #expect(frame.contains(messageFrame))
        let undo = try await labelled(tr("Annulla", "Undo"), host: host, window: window)
        #expect(undo.isAccessibilityEnabled?() == false)
    }

    /// The filename keeps up to 96 pt at narrow widths; otherwise the badge gets its full width.
    /// Measure the actual Pill's intrinsic size; hosted static Text is not exposed by AX.
    @Test func badgesPreserveName() {
        #expect(ComponentMaterialsNameLayout.nameWidth(available: 140, badge: 100, gap: 10) == 96)
        #expect(ComponentMaterialsNameLayout.nameWidth(available: 300, badge: 100, gap: 10) == 190)
        #expect(ComponentMaterialsNameLayout.nameWidth(available: 200, badge: 0, gap: 10) == 200)
        #expect(ComponentMaterialsNameLayout.nameWidth(available: 60, badge: 100, gap: 10) == 60)
        for label in [tr("Modificato da te", "Edited by you"), "Edited by you", tr("Nuovo", "New")] {
            let pill = Pill(text: label, compressible: true)
            let badge = NSHostingView(rootView: pill).fittingSize.width
            let available = 420 - ComponentMaterialsMetrics.fileIndent - ComponentMetrics.file.width
                - ComponentMetrics.row.horizontal - 3 * ComponentMetrics.row.gap
                - ComponentMaterialsMetrics.dateWidth - ComponentMaterialsMetrics.sizeWidth
            let name = ComponentMaterialsNameLayout.nameWidth(available: available, badge: badge, gap: ComponentMetrics.row.gap)
            #expect(name > 0)
            #expect(name >= min(96, available))
            if available - badge - ComponentMetrics.row.gap >= 96 {
                #expect(abs(name + ComponentMetrics.row.gap + badge - available) < 1)
            }
        }
    }

    /// Hover/selection actions replace both metadata cells and fit entirely within their
    /// reserved columns. Folders and non-previewable rows never hide their metadata.
    @Test func rowActionsReplaceMetadata() {
        let row = ComponentMaterialsRow(title: "Lecture 23.pdf", selected: true, preview: {}) { Text("Lecture 23.pdf") }
        #expect(row.showsActions)
        let folder = ComponentMaterialsRow(title: "Slide", folder: true, selected: true, preview: {}) { Text("Slide") }
        #expect(!folder.showsActions)
        let noPreview = ComponentMaterialsRow(title: "Lecture 23.pdf", selected: true) { Text("Lecture 23.pdf") }
        #expect(!noPreview.showsActions)
        let actionsWidth = 4 * ComponentMetrics.icon.width + 3 * ComponentMaterialsMetrics.actionGap
            + ComponentMaterialsMetrics.actionLeading + ComponentMaterialsMetrics.actionRight
        #expect(actionsWidth <= ComponentMaterialsMetrics.dateWidth + ComponentMetrics.row.gap
            + ComponentMaterialsMetrics.sizeWidth + ComponentMetrics.row.horizontal)
    }

    /// The field's painted/editable bounds, not only an outer wrapper, fill the name column.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func renameFillsNameColumn() async throws {
        let host = NSHostingView(rootView: ComponentMaterialsRow(title: "Lecture 23.pdf", modified: "29 ott", size: "3,1 MB") {
            ComponentField(label: tr("Nuovo nome", "New name"), text: .constant("Lecture 23.pdf"), renaming: true, fillsWidth: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(width: 640))
        let window = componentTestWindow(host: host, size: NSSize(width: 640, height: 40))
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        let expected = 640 - ComponentMaterialsMetrics.fileIndent - ComponentMetrics.file.width
            - ComponentMetrics.row.horizontal - 3 * ComponentMetrics.row.gap
            - ComponentMaterialsMetrics.dateWidth - ComponentMaterialsMetrics.sizeWidth
        // The row's materials-name identifier propagates to everything inside the name column,
        // so find the actual editable element by its role, before the field's horizontal padding.
        // The rename ring plays `ring-in` on appear (a 10 pt spread closing to 3 pt in 0.24 s) and the
        // element's frame includes it while it runs, so keep sampling until the ring has settled.
        var found: AnyObject?
        var settled = false
        for _ in 0..<750 where !settled {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            found = componentAccessibilityElements(window).first { $0.accessibilityRole?() == .textField }
            if let width = found?.accessibilityFrame?().width, width <= expected + 8 { settled = true }
        }
        let field = try #require(found)
        let frame = try #require(field.accessibilityFrame?())
        #expect(field.accessibilityRole?() == .textField)
        #expect((field as? NSObject)?.value(forKey: "accessibilityValue") as? String == "Lecture 23.pdf")
        // The editable bounds span the whole name column, within the field's 8 pt side
        // padding; a field sized to its text (about 100 pt here) fails this by far.
        #expect(frame.width <= expected + 8)
        #expect(frame.width >= expected - 2 * 8 - 1)
    }

    /// Choosing a menu item dismisses before dispatch; disabled mutations neither dispatch
    /// nor dismiss. This is the same ComponentMenu callback used by the row's popover.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func menuDismissesBeforeDispatch() async throws {
        var events: [String] = []
        let host = NSHostingView(rootView: ComponentMenu(items: [
            .init(id: "open", title: tr("Apri", "Open"), action: { events.append("open") }),
            .init(id: "rename", title: tr("Rinomina", "Rename"), disabled: true, action: { events.append("rename") })
        ], dismiss: { events.append("dismiss") }))
        let window = componentTestWindow(host: host, size: host.fittingSize)
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        let open = try await labelled(tr("Apri", "Open"), host: host, window: window)
        #expect(open.accessibilityPerformPress?() == true)
        #expect(events == ["dismiss", "open"])
        let disabled = try await labelled(tr("Rinomina", "Rename"), host: host, window: window)
        #expect(disabled.isAccessibilityEnabled?() == false)

        // Exercise the real row binding as well: omitting its dismiss closure must fail.
        var chosen = 0
        let rowHost = NSHostingView(rootView: ComponentMaterialsRow(title: "A.pdf", selected: true, preview: {},
            menuItems: [.init(id: "materials-row-open", title: tr("Apri", "Open"), action: { chosen += 1 })]) {
                Text("A.pdf")
            }.frame(width: 420).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .modifier(DropdownHost()))
        let rowWindow = componentTestWindow(host: rowHost, size: NSSize(width: 420, height: 240))
        defer { rowWindow.close() }
        let more = try await labelled(tr("Altre azioni", "More actions"), host: rowHost, window: rowWindow)
        #expect(more.accessibilityPerformPress?() == true)
        let item = try await element("component-menu-item-materials-row-open", host: rowHost, window: rowWindow)
        #expect(item.accessibilityPerformPress?() == true)
        for _ in 0..<750 {
            if !componentAccessibilityElements(rowWindow).contains(where: {
                $0.accessibilityIdentifier?() == "component-menu-item-materials-row-open"
            }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(chosen == 1)
        #expect(!componentAccessibilityElements(rowWindow).contains {
            $0.accessibilityIdentifier?() == "component-menu-item-materials-row-open"
        })
    }

    /// Previous/next, Finder and Open use their supplied callbacks; the two mutations remain
    /// disabled. Separate navigation-model tests cover missing targets and both ends.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func quickLookChromeActions() async throws {
        var events: [String] = []
        let host = NSHostingView(rootView: ComponentQuickLook(title: "A.pdf", subtitle: "1 / 1", pages: 3,
            selectedPage: .constant(0), close: { events.append("close") }, open: { events.append("open") },
            previous: { events.append("previous") }, next: { events.append("next") }, reveal: { events.append("finder") },
            mutationHelp: CourseMaterialsAction.wave5Help) { Color.clear })
        let window = componentTestWindow(host: host, size: NSSize(width: 780, height: 640))
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        for id in ["materials-previous", "materials-next", "materials-finder", "component-quicklook-open"] {
            let button = try await element(id, host: host, window: window)
            #expect(button.accessibilityPerformPress?() == true)
        }
        #expect(events == ["previous", "next", "finder", "open"])
        for label in [tr("Rinomina", "Rename"), tr("Sposta nel Cestino", "Move to Trash")] {
            let button = try await labelled(label, host: host, window: window)
            #expect(button.isAccessibilityEnabled?() == false)
        }
        let close = try await labelled(tr("Chiudi", "Close"), host: host, window: window)
        #expect(close.accessibilityPerformPress?() == true)
        #expect(events.last == "close")
    }

    /// Hosted windows do not deliver synthetic mouse events to SwiftUI gestures. Exercise
    /// their shared decision/dispatch path: selection must finish synchronously, with preview
    /// reserved for double taps. Gesture recognition itself needs the orchestrator's UI check.
    @Test func singleClickSelectsImmediately() {
        var selected = 0
        var previews = 0
        let row = ComponentMaterialsRow(title: "A.pdf", select: { selected += 1 }, preview: { previews += 1 }) {
            Text("A.pdf")
        }
        #expect(ComponentMaterialsTapPolicy.action(for: 1) == .select)
        #expect(ComponentMaterialsTapPolicy.action(for: 2) == .preview)
        row.handleTap(count: 1)
        // No suspension or run-loop pumping can conceal delayed selection.
        #expect(selected == 1)
        #expect(previews == 0)
        row.handleTap(count: 2)
        #expect(selected == 1)
        #expect(previews == 1)
        for count in [0, 3] {
            #expect(ComponentMaterialsTapPolicy.action(for: count) == nil)
            row.handleTap(count: count)
        }
        #expect(selected == 1)
        #expect(previews == 1)
        // A folder or otherwise non-previewable row can still be selected safely.
        let selectionOnly = ComponentMaterialsRow(title: "Folder", select: { selected += 1 }) { Text("Folder") }
        selectionOnly.handleTap(count: 1)
        selectionOnly.handleTap(count: 2)
        #expect(selected == 2)
        #expect(previews == 1)
    }

    private func element<Content: View>(_ id: String, host: NSHostingView<Content>, window: NSWindow) async throws -> AnyObject {
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            if let result = componentAccessibilityElements(window).first(where: { $0.accessibilityIdentifier?() == id }) { return result }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MissingElement()
    }

    private func labelled<Content: View>(_ label: String, host: NSHostingView<Content>, window: NSWindow) async throws -> AnyObject {
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            if let result = componentAccessibilityElements(window).first(where: { $0.accessibilityLabel?() == label && $0.accessibilityRole?() == .button }) { return result }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MissingElement()
    }

    private struct MissingElement: Error {}
}
}

private extension NSView {
    /// AX frames use screen coordinates, while the hosting view's bounds are local.
    @MainActor func convertToScreenBounds() -> NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(bounds, to: nil))
    }
}

// The menu bar panel's measures (wave 4, issue #347): every `PanelMetrics` value read back from
// app.css, so a change to either side fails. Mutation: change any `PanelMetrics` number.

extension ComponentCSSParityTests {
    @Test func panelDimensionsFollowCSS() throws {
        let checks: [(String, String, CGFloat, Int)] = [
            (".pnl", "width", PanelMetrics.panel.width, -1),
            (".pnl", "border-radius", PanelMetrics.panel.radius, -1),
            (".pnl", "padding", PanelMetrics.panel.padding, -1),
            (".pnl", "gap", PanelMetrics.panel.gap, -1),
            (".pnl .hd", "height", PanelMetrics.header.height, -1),
            (".pnl .hd", "gap", PanelMetrics.header.gap, -1),
            (".pnl .ht b", "font-size", PanelMetrics.headerTitle.font, -1),
            (".pnl .ht", "gap", PanelMetrics.headerSubtitle.gap, -1),
            (".pnl .ht small", "font-size", PanelMetrics.headerSubtitle.font, -1),
            (".lb", "height", PanelMetrics.label.height, -1),
            (".lb", "gap", PanelMetrics.label.gap, -1),
            (".lb", "font-size", PanelMetrics.label.font, -1),
            (".pcards", "gap", PanelMetrics.cards.gap, -1),
            (".pca", "height", PanelMetrics.cardHead.height, -1),
            (".pca", "gap", PanelMetrics.cardHead.gap, -1),
            (".pca .th", "width", PanelMetrics.cardTile.width, -1),
            (".pca .th", "height", PanelMetrics.cardTile.height, -1),
            (".pca .th", "border-radius", PanelMetrics.cardTile.radius, -1),
            (".pca .nm", "gap", PanelMetrics.cardName.gap, -1),
            (".pca .nm b", "font-size", PanelMetrics.cardName.font, -1),
            (".pca .nm small", "font-size", PanelMetrics.cardMeta.font, -1),
            (".rbw", "height", PanelMetrics.progressRow.height, -1),
            (".rbw", "gap", PanelMetrics.progressRow.gap, -1),
            (".rcw", "gap", PanelMetrics.actionRow.gap, -1),
            (".chev", "width", PanelMetrics.chevron.width, -1),
            (".chev", "height", PanelMetrics.chevron.height, -1),
            (".pft", "height", PanelMetrics.footer.height, -1),
            (".pft", "gap", PanelMetrics.footer.gap, -1),
            (".open", "height", PanelMetrics.open.height, -1),
            (".open", "border-radius", PanelMetrics.open.radius, -1),
            (".open", "gap", PanelMetrics.open.gap, -1),
            (".grid .mk", "width", PanelMetrics.compactMark.width, -1),
            // The card is `.pcard`, drawn with the shared card metrics.
            (".pcard", "padding", ComponentMetrics.card.padding, -1),
            (".pcard", "border-radius", ComponentMetrics.card.radius, -1),
            (".pcard", "gap", ComponentMetrics.card.gap, -1),
        ]
        for (selector, property, actual, index) in checks {
            let declaration = try #require(Self.css.value(selector, property), "Missing \(selector) { \(property) }")
            // `border-radius:50%` is half of the rule's own width.
            if declaration.hasSuffix("%"), property == "border-radius", let percent = Double(declaration.dropLast()),
               let width = Self.css.value(selector, "width") {
                #expect(CGFloat(percent) / 100 * (try Self.css.numbers(width))[0] == actual, "\(selector) { border-radius } CSS \(declaration), Swift \(actual)")
                continue
            }
            let values = try Self.css.numbers(declaration)
            let expected = try #require(values.indices.contains(max(0, index)) ? values[max(0, index)] : nil, "Unreadable \(selector) { \(property): \(declaration) }")
            #expect(actual == expected, "\(selector) { \(property) } CSS \(expected), Swift \(actual)")
        }
        // The asymmetric paddings, every edge (CSS shorthand: top right bottom left).
        let paddings: [(String, EdgeInsets)] = [
            (".pnl .hd", PanelMetrics.headerPadding), (".lb", PanelMetrics.labelPadding),
            (".pft", PanelMetrics.footerPadding), (".open", PanelMetrics.openPadding),
        ]
        for (selector, insets) in paddings {
            let declaration = try #require(Self.css.value(selector, "padding"), "Missing \(selector) { padding }")
            let v = try Self.css.numbers(declaration)
            let edges: [CGFloat] = switch v.count {
            case 1: [v[0], v[0], v[0], v[0]]
            case 2: [v[0], v[1], v[0], v[1]]
            case 3: [v[0], v[1], v[2], v[1]]
            default: [v[0], v[1], v[2], v[3]]
            }
            #expect([insets.top, insets.trailing, insets.bottom, insets.leading] == edges, "\(selector) { padding: \(declaration) }")
        }
    }
}
