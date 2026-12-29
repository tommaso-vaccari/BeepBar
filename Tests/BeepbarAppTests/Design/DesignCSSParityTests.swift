import SwiftUI
import Foundation
import Testing
@testable import BeepbarApp

/// Proves that the app's design values are the Claude Design source's, not retyped copies
/// (owner request, #337). It parses `docs/new-ui/design/app.css` (the `.mac` / `.mac.dark`
/// custom properties and the shell's rules) and the palette in `Prototipo.dc.html`, and compares
/// them with `BeepbarStyle.Tokens`, `CoursePalette` and `ShellMetrics`. Any drift on either side
/// fails here: change the CSS first, then the Swift value.
@Suite struct DesignCSSParityTests {
    private static let design = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/new-ui/design")
    private static let css = DesignCSS(try! String(contentsOf: design.appendingPathComponent("app.css"), encoding: .utf8))

    /// Every semantic colour in `.mac` and `.mac.dark`, light and dark. Guards against a token
    /// edited in Swift (or in the design) without the other.
    @Test func colourTokensEqualTheMacCustomProperties() throws {
        let tokens: [(String, ColorToken)] = [
            ("label", BeepbarStyle.Tokens.label), ("sec", BeepbarStyle.Tokens.secondary), ("ter", BeepbarStyle.Tokens.tertiary),
            ("hair", BeepbarStyle.Tokens.hair), ("fill", BeepbarStyle.Tokens.fill), ("fill-2", BeepbarStyle.Tokens.fill2),
            ("sel", BeepbarStyle.Tokens.selection), ("sel-strong", BeepbarStyle.Tokens.selectionStrong),
            ("accent", BeepbarStyle.Tokens.accent), ("on-accent", BeepbarStyle.Tokens.onAccent), ("focus", BeepbarStyle.Tokens.focus),
            ("new", BeepbarStyle.Tokens.new), ("new-ink", BeepbarStyle.Tokens.newInk), ("new-bg", BeepbarStyle.Tokens.newBackground),
            ("ok", BeepbarStyle.Tokens.ok), ("ok-ink", BeepbarStyle.Tokens.okInk), ("ok-bg", BeepbarStyle.Tokens.okBackground),
            ("warn", BeepbarStyle.Tokens.warn), ("warn-ink", BeepbarStyle.Tokens.warnInk), ("warn-bg", BeepbarStyle.Tokens.warnBackground),
            ("bad", BeepbarStyle.Tokens.bad), ("bad-ink", BeepbarStyle.Tokens.badInk), ("bad-bg", BeepbarStyle.Tokens.badBackground),
            ("win", BeepbarStyle.Tokens.window), ("surface", BeepbarStyle.Tokens.surface), ("surface-2", BeepbarStyle.Tokens.surface2),
            ("field", BeepbarStyle.Tokens.field), ("rim", BeepbarStyle.Tokens.rim), ("scrim", BeepbarStyle.Tokens.scrim),
            ("row-h", BeepbarStyle.Tokens.rowHover), ("row-s", BeepbarStyle.Tokens.rowSelected),
        ]
        for (name, token) in tokens {
            let light = try #require(Self.css.colour(Self.css.property(name, dark: false)), "--\(name) light")
            let dark = try #require(Self.css.colour(Self.css.property(name, dark: true)), "--\(name) dark")
            #expect(Self.same(token.light, light), "--\(name) light: \(token.light) vs \(light)")
            #expect(Self.same(token.dark, dark), "--\(name) dark: \(token.dark) vs \(dark)")
        }
    }

    /// `--glass` is a two-stop gradient; the panel tint is its midpoint. `--drop`'s colour is
    /// the shadow colour token.
    @Test func panelTintAndDropComeFromGlassAndDrop() throws {
        for dark in [false, true] {
            let stops = Self.css.colours(in: Self.css.property("glass", dark: dark))
            try #require(stops.count == 2)
            let mid = stops[0].mixed(0.5, with: stops[1])
            #expect(Self.same(BeepbarStyle.Tokens.panel.value(for: dark ? .dark : .light), mid), "--glass midpoint, dark \(dark)")
            let drop = try #require(Self.css.colours(in: Self.css.property("drop", dark: dark)).first)
            #expect(Self.same(BeepbarStyle.Tokens.drop.value(for: dark ? .dark : .light), drop), "--drop, dark \(dark)")
        }
    }

    /// The ten course hues of each of the six palettes, A (light) and B (dark), in order, from the
    /// prototype's `PALS` (15 Dec revision: every palette has its own ten).
    @Test func coursePaletteEqualsThePrototype() throws {
        let html = try String(contentsOf: Self.design.appendingPathComponent("Prototipo.dc.html"), encoding: .utf8)
        let entry = #"\['([^']+)', '(#[0-9A-Fa-f]{6})', '(#[0-9A-Fa-f]{6})'\]"#
        let block = try NSRegularExpression(pattern: #"(polimi|classica|carta|nebbia|nitido|aurora): \[((?:"# + entry + #",? ?)+)\]"#)
        let entries = try NSRegularExpression(pattern: entry)
        var seen: Set<String> = []
        for match in block.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let name = String(html[Range(match.range(at: 1), in: html)!])
            let body = String(html[Range(match.range(at: 2), in: html)!])
            let pal = entries.matches(in: body, range: NSRange(body.startIndex..., in: body)).map { m in (1...3).map { String(body[Range(m.range(at: $0), in: body)!]) } }
            let id = try #require(AppPaletteID(rawValue: name))
            let hues = AppPalette.builtIn(id).courseHues
            #expect(pal.count == 10 && hues.count == 10, "\(name)")
            for (hue, entry) in zip(hues, pal) {
                #expect(hue.italianName == entry[0], "\(name)")
                #expect(Self.same(hue.light, try #require(Self.css.colour(entry[1]))), "\(name) \(entry[0]) A")
                #expect(Self.same(hue.dark, try #require(Self.css.colour(entry[2]))), "\(name) \(entry[0]) B")
            }
            seen.insert(name)
        }
        #expect(seen == Set(AppPaletteID.builtIn.map(\.rawValue)), "every built-in palette has its course colours in the prototype")
    }

    /// The window, the sidebar panel and its rows, badges, tiles, footer, toolbar buttons and the
    /// course badge. Each line names the rule and property the Swift value must equal.
    @Test func shellMetricsEqualTheShellRules() throws {
        let checks: [(String, String, CGFloat)] = [
            (".win", "width", ShellMetrics.windowWidth), (".win", "height", ShellMetrics.windowHeight),
            (".side", "left", ShellMetrics.panelInset), (".side", "top", ShellMetrics.panelInset), (".side", "bottom", ShellMetrics.panelInset),
            (".side", "width", ShellMetrics.panelWidth), (".side", "border-radius", ShellMetrics.panelRadius),
            (".main", "left", ShellMetrics.columnWidth),
            (".it", "gap", ShellMetrics.rowGap), (".it .n", "font-size", ShellMetrics.rowCountSize),
            (".sh", "font-size", ShellMetrics.sectionHeaderSize),
            (".bdg", "height", ShellMetrics.badgeSize), (".bdg", "min-width", ShellMetrics.badgeSize),
            (".bdg", "font-size", ShellMetrics.badgeTextSize),
            (".th", "width", ShellMetrics.tileSize), (".th", "border-radius", ShellMetrics.tileRadius),
            (".acct", "gap", ShellMetrics.footerGap),
            (".av", "width", ShellMetrics.avatarSize), (".av", "font-size", ShellMetrics.avatarTextSize),
            (".who b", "font-size", ShellMetrics.accountNameSize), (".who small", "font-size", ShellMetrics.accountLineSize),
            (".dot", "width", ShellMetrics.dotSize),
            (".it", "height", ShellMetrics.rowHeight), (".it", "border-radius", ShellMetrics.rowRadius),
            (".ic", "width", ShellMetrics.iconSize), (".tl", "width", 12),
            (".sh", "height", ShellMetrics.sectionHeaderHeight), (".th.off .ic", "width", ShellMetrics.offIconSize),
            (".srch", "width", ShellMetrics.searchWidth),
            (".tbb", "height", ShellMetrics.toolbarButtonSize), (".stt", "font-size", ShellMetrics.syncLineSize),
            (".cab", "height", ShellMetrics.courseBadgeHeight), (".cab", "min-width", ShellMetrics.courseBadgeMinWidth),
            (".cab", "border-radius", ShellMetrics.courseBadgeRadius), (".cab", "font-size", ShellMetrics.courseBadgeTextSize),
        ]
        for (rule, property, value) in checks {
            let css = try #require(Self.css.length(Self.css.declaration(rule, property)), "\(rule) { \(property) }")
            #expect(css == value, "\(rule) { \(property) }: CSS \(css), Swift \(value)")
        }
        // Sidebar placement (Codex round 3 P2): `.side { padding: 10px 8px 8px }`, `.lights { padding: 4px 6px 10px }`
        // around 12 pt lights, `.it { padding: 0 8px }`, `.sh { padding: 8px 8px 0 }`.
        #expect(Self.css.lengths(Self.css.declaration(".side", "padding")) == [ShellMetrics.panelPaddingTop, ShellMetrics.panelPadding, ShellMetrics.panelPadding])
        let lights = Self.css.lengths(Self.css.declaration(".lights", "padding"))
        #expect(lights.count == 3 && ShellMetrics.lightsStrip == lights[0] + 12 + lights[2])
        #expect(ShellMetrics.sidebarContentTop == ShellMetrics.panelInset + ShellMetrics.panelPaddingTop + ShellMetrics.lightsStrip)
        #expect(Self.css.lengths(Self.css.declaration(".it", "padding")) == [0, ShellMetrics.rowPadding])
        #expect(Self.css.lengths(Self.css.declaration(".sh", "padding")) == [ShellMetrics.sectionHeaderPadding, ShellMetrics.sectionHeaderPadding, 0])
        // Shorthands: `.bdg { padding: 0 5px }`, `.acct { padding: 8px 4px 0 }`.
        #expect(Self.css.lengths(Self.css.declaration(".bdg", "padding")) == [0, ShellMetrics.badgePadding])
        #expect(Self.css.lengths(Self.css.declaration(".acct", "padding")) == [ShellMetrics.footerTopPadding, ShellMetrics.footerSidePadding, 0])
        // The window size the controller opens with is the same `.win` size.
        #expect(ConfigurationWindowController.defaultContentSize == NSSize(width: ShellMetrics.windowWidth, height: ShellMetrics.windowHeight))
        #expect(ShellSidebar.columnWidth == ShellMetrics.columnWidth)
    }

    /// The fixed colours of the shell: badge inks and the avatar gradient.
    @Test func shellColoursEqualTheShellRules() throws {
        #expect(Self.same(ShellMetrics.badgeWarningInk, try #require(Self.css.colour(Self.css.declaration(".bdg.w", "color")))))
        #expect(Self.same(ShellMetrics.badgeNewInkDark, try #require(Self.css.colour(Self.css.declaration(".mac.dark .bdg.n", "color")))))
        let avatar = Self.css.colours(in: Self.css.declaration(".av", "background"))
        #expect(avatar.count == 2)
        #expect(Self.same(ShellMetrics.avatarTop, avatar.first ?? RGBA(0, 0, 0, 0)))
        #expect(Self.same(ShellMetrics.avatarBottom, avatar.last ?? RGBA(0, 0, 0, 0)))
    }

    /// The window's aura (`.aura`, `.aura i`, `.b1`…`.b4`, `@keyframes drift`, `--a1`…`--a4`):
    /// sizes, edges, blur, opacity (app.css overrides .6 with .78; dark keeps .55), durations,
    /// delays, keyframes and colours. Fails when `ShellAura` drifts from the design.
    @Test func auraMatchesTheDesign() throws {
        let blob = Self.css.declaration(".aura i", "filter")
        #expect(blob == "blur(\(Int(ShellAura.blurRadius))px)")
        #expect(Double(try #require(Self.css.declaration(".aura i", "opacity"))) == ShellAura.opacity.light)
        #expect(Double(try #require(Self.css.declaration(".mac.dark .aura i", "opacity"))) == ShellAura.opacity.dark)
        #expect(Self.css.declaration(".aura i", "animation") == "drift \(Int(ShellAura.blobs[0].duration))s ease-in-out infinite alternate")
        #expect(Self.css.declaration(".aura", "transition") == "--a1 .6s,--a2 .6s" && ShellAura.colourTransition == 0.6)
        func seconds(_ value: String?) -> Double? { value.flatMap { $0.hasSuffix("s") ? Double($0.dropLast()) : nil } }
        for (index, blob) in ShellAura.blobs.enumerated() {
            let rule = ".aura .b\(index + 1)"
            #expect(Self.css.length(Self.css.declaration(rule, "width")) == blob.size.width, "\(rule) width")
            #expect(Self.css.length(Self.css.declaration(rule, "height")) == blob.size.height, "\(rule) height")
            func edge(_ name: String) -> (px: CGFloat?, fraction: CGFloat?) {
                let value = Self.css.declaration(rule, name)
                return (Self.css.length(value), value.flatMap { $0.hasSuffix("%") ? Double($0.dropLast()).map { CGFloat($0 / 100) } : nil })
            }
            switch blob.horizontal {
            case .left(let v): #expect(edge("left").px == v, "\(rule) left")
            case .leftFraction(let f): #expect(edge("left").fraction == f, "\(rule) left %")
            case .right(let v): #expect(edge("right").px == v, "\(rule) right")
            case .rightFraction(let f): #expect(edge("right").fraction == f, "\(rule) right %")
            }
            switch blob.vertical {
            case .top(let v): #expect(edge("top").px == v, "\(rule) top")
            case .bottom(let v): #expect(edge("bottom").px == v, "\(rule) bottom")
            }
            #expect(seconds(Self.css.declaration(rule, "animation-duration")) ?? ShellAura.blobs[0].duration == blob.duration, "\(rule) duration")
            #expect(seconds(Self.css.declaration(rule, "animation-delay")) ?? 0 == blob.delay, "\(rule) delay")
            let colour = ShellAura.defaultColours[index]
            #expect(Self.css.colour(Self.css.property("a\(index + 1)", dark: false)) == colour.light, "--a\(index + 1)")
            #expect(Self.css.colour(Self.css.property("a\(index + 1)", dark: true)) == colour.dark, "--a\(index + 1) dark")
            #expect(Self.css.declaration(rule, "background") == "var(--a\(index + 1))")
        }
        // `@keyframes` nests braces, which the rule reader skips: read the one line as written.
        let source = try String(contentsOf: Self.design.appendingPathComponent("app.css"), encoding: .utf8)
        let line = try #require(source.split(separator: "\n").first { $0.hasPrefix("@keyframes drift") })
        #expect(line == "@keyframes drift{0%{translate:0 0;scale:1}50%{translate:48px 34px;scale:1.08}100%{translate:-36px 22px;scale:.95}}")
        let blob0 = ShellAura.blobs[0]
        let middle = ShellAura.drift(blob0, at: blob0.duration / 2), end = ShellAura.drift(blob0, at: blob0.duration)
        #expect(abs(middle.offset.width - 48) < 0.01 && abs(middle.offset.height - 34) < 0.01 && abs(middle.scale - 1.08) < 0.0001)
        #expect(abs(end.offset.width + 36) < 0.01 && abs(end.offset.height - 22) < 0.01 && abs(end.scale - 0.95) < 0.0001)
    }

    /// The sidebar's selection and hover are the mockup's (`.it.on`, `.it:hover`, `.it .ic`,
    /// `.it.on .ic`), not the system accent (owner, #337): each rule names the custom property
    /// whose token the shell uses.
    @Test func sidebarSelectionUsesTheMockupColours() {
        func variable(_ rule: String, _ property: String) -> String? {
            Self.css.declaration(rule, property).flatMap { $0.hasPrefix("var(--") ? String($0.dropFirst(6).dropLast()) : nil }
        }
        // 7 Dec: one cursor (`.sbpill`) slides between the rows and carries the selection fill; the
        // row itself paints nothing when selected (`motionSelection(in:)` draws the shared pill).
        #expect(variable(".sbpill", "background") == "sel-strong" && ShellMetrics.rowSelectedFill == BeepbarStyle.Tokens.selectionStrong)
        #expect(Self.css.declaration(".it.on", "background") == "none")
        #expect(variable(".it:hover", "background") == "fill" && ShellMetrics.rowHoverFill == BeepbarStyle.Tokens.fill)
        #expect(variable(".it .ic", "color") == "sec")
        #expect(variable(".it.on .ic", "color") == "label")
        #expect(Self.css.declaration(".it.on", "font-weight") == "600")
    }

    /// The sidebar panel's glass (`.lg`, `--glass`, `--spec`, `--spec-2`, `--rim`): the two gradient
    /// stops and the edge colours the panel draws. Guards against the panel going back to system
    /// glass, an opaque grey that hid the window's aura (owner, #337).
    @Test func sidebarPanelGlassIsTheLgRecipe() throws {
        #expect(Self.css.declaration(".lg", "background") == "var(--glass)")
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let stops = Self.css.colours(in: Self.css.property("glass", dark: dark))
            try #require(stops.count == 2)
            #expect(Self.same(BeepbarStyle.Tokens.glassStart.value(for: scheme), stops[0]), "--glass top, dark \(dark)")
            #expect(Self.same(BeepbarStyle.Tokens.glassEnd.value(for: scheme), stops[1]), "--glass bottom, dark \(dark)")
            for (name, token) in [("spec", BeepbarStyle.Tokens.spec), ("spec-2", BeepbarStyle.Tokens.spec2), ("rim", BeepbarStyle.Tokens.rim)] {
                let expected = try #require(Self.css.colour(Self.css.property(name, dark: dark)))
                #expect(Self.same(token.value(for: scheme), expected), "--\(name), dark \(dark)")
            }
        }
        let filter = try #require(Self.css.declaration(".lg", "backdrop-filter"))
        #expect(filter == "blur(\(Int(ShellMetrics.backdropBlur))px) saturate(\(ShellMetrics.backdropSaturation))", "the blur and saturation the panel's backdrop copy applies")
        let shadow = try #require(Self.css.declaration(".lg", "box-shadow"))
        #expect(shadow.hasPrefix("inset 0 1px 0 var(--spec),inset 0 -.5px 0 var(--spec-2),inset 0 0 0 .5px var(--spec-2),0 0 0 .5px var(--rim)"))
        #expect(shadow.hasSuffix(",var(--drop)"), "the drop shadow is --drop")
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let drop = try #require(Self.css.property("drop", dark: dark))
            let lengths = Self.css.lengths(drop)
            let metrics = dark ? ShellMetrics.drop.dark : ShellMetrics.drop.light
            #expect(lengths == [0, metrics.y, metrics.blur, metrics.spread], "--drop lengths, dark \(dark): \(lengths)")
            #expect(Self.same(BeepbarStyle.Tokens.drop.value(for: scheme), try #require(Self.css.colours(in: drop).first)), "--drop colour, dark \(dark)")
        }
    }

    /// `--wall`, the picture behind the window: four elliptical radial gradients (radii, centre,
    /// fade stop) over a two-stop vertical base, light and dark. The sidebar panel and the toolbar
    /// band take their colour from it.
    @Test func windowWallIsTheMacWall() throws {
        let pattern = try NSRegularExpression(pattern: #"radial-gradient\((\d+)% (\d+)% at (\d+)% (\d+)%,(#[0-9a-fA-F]{6}) 0%,rgba\([^)]*\) (\d+)%\)"#)
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let wall = try #require(Self.css.property("wall", dark: dark))
            let range = NSRange(wall.startIndex..., in: wall)
            let matches = pattern.matches(in: wall, range: range)
            try #require(matches.count == ShellWall.layers.count)
            for (match, layer) in zip(matches, ShellWall.layers) {
                let n = (1...6).map { String(wall[Range(match.range(at: $0), in: wall)!]) }
                #expect(CGFloat(Double(n[0])! / 100) == layer.radius.width && CGFloat(Double(n[1])! / 100) == layer.radius.height, "radii \(n)")
                #expect(CGFloat(Double(n[2])! / 100) == layer.centre.x && CGFloat(Double(n[3])! / 100) == layer.centre.y, "centre \(n)")
                #expect(CGFloat(Double(n[5])! / 100) == layer.fade, "fade \(n)")
                #expect(Self.same(layer.colour.value(for: scheme), try #require(Self.css.colour(n[4]))), "colour \(n)")
            }
            let base = Self.css.colours(in: String(wall[wall.range(of: "linear-gradient")!.lowerBound...]))
            try #require(base.count == 2)
            #expect(Self.same(ShellWall.base.top.value(for: scheme), base[0]) && Self.same(ShellWall.base.bottom.value(for: scheme), base[1]))
        }
    }

    /// The sidebar's text, fills and marks, one rule at a time, so no colour is a guess: section
    /// headers, counts, the unsynced rows, the badges, the unsynced tile, the account card and
    /// its separator. Each rule names the custom property the shell must use.
    @Test func sidebarColoursAreTheSidebarRules() throws {
        func variable(_ rule: String, _ property: String) -> String? {
            Self.css.declaration(rule, property).flatMap { $0.hasPrefix("var(--") ? String($0.dropFirst(6).dropLast()) : nil }
        }
        #expect(variable(".sh", "color") == "sec")        // «Corsi», «Non sincronizzati»: Tokens.secondary
        #expect(variable(".it .n", "color") == "sec")     // the count beside Watchlist and Novità
        #expect(variable(".cnt", "color") == "sec")
        #expect(variable(".it.off", "color") == "sec")    // an unsynced course's name
        #expect(variable(".it.on .ic", "color") == "label" && variable(".it .ic", "color") == "sec")
        #expect(variable(".bdg.n", "background") == "new" && Self.css.declaration(".bdg.n", "color") == "#fff")
        #expect(variable(".bdg.w", "background") == "warn")
        #expect(variable(".th.off", "background") == "fill-2")       // the unsynced course's tile
        #expect(variable(".th.off", "color") == "sec")               // its crossed cloud
        #expect(variable(".who small", "color") == "sec")            // the account card's sync line

        #expect(Self.css.declaration(".acct", "border-top") == ".5px solid var(--hair)")
        #expect(Self.css.colours(in: Self.css.declaration(".th", "box-shadow")) == [ShellMetrics.tileRing])
        #expect(variable(".dot", "background") == "ok")
    }

    /// The parser itself: a value it cannot read must fail, not pass as "equal to nothing".
    @Test func theParserReadsWhatItClaims() {
        let css = DesignCSS(".a{width:12px;background:linear-gradient(1deg,#fff,rgba(1,2,3,.5))}\n.mac{--x:#0a7aff}\n.mac.dark{--x:rgba(59,155,255,.2)}")
        #expect(css.length(css.declaration(".a", "width")) == 12)
        #expect(css.colours(in: css.declaration(".a", "background")) == [RGBA(255, 255, 255), RGBA(1, 2, 3, 0.5)])
        #expect(css.colour(css.property("x", dark: false)) == RGBA(hex: 0x0a7aff))
        #expect(css.colour(css.property("x", dark: true)) == RGBA(59, 155, 255, 0.2))
        #expect(css.declaration(".missing", "width") == nil)
        #expect(css.colour("nonsense") == nil)
    }

    private static func same(_ a: RGBA, _ b: RGBA) -> Bool {
        abs(a.red - b.red) < 0.002 && abs(a.green - b.green) < 0.002 && abs(a.blue - b.blue) < 0.002 && abs(a.alpha - b.alpha) < 0.002
    }
}

/// A minimal reader for the design's flat CSS: rules are `selector{decl;decl}` at the start of a
/// line, values are `px` lengths, `#rrggbb` or `rgba(...)`. Enough for app.css; not a general parser.
private struct DesignCSS {
    /// Selector to declarations; repeated rules (`.mac` appears twice) are merged in order.
    private var rules: [String: [String: String]] = [:]

    init(_ source: String) {
        var text = source
        while let open = text.range(of: "/*"), let close = text.range(of: "*/", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        var rest = Substring(text)
        while let brace = rest.firstIndex(of: "{"), let end = rest[brace...].firstIndex(of: "}") {
            let selectors = rest[..<brace].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["}"]))
            let body = rest[rest.index(after: brace)..<end]
            var declarations: [String: String] = [:]
            for part in Self.split(String(body)) {
                guard let colon = part.firstIndex(of: ":") else { continue }
                declarations[part[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)] =
                    part[part.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // `@keyframes` and `@media` nest braces: their first inner rule is misread and their closing
            // brace is trimmed off the next selector. The shell rules read here are all top level.
            for selector in selectors.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !selector.hasPrefix("@") {
                rules[selector, default: [:]].merge(declarations) { _, new in new }
            }
            rest = rest[rest.index(after: end)...]
        }
    }

    /// Splits on `;` outside parentheses (gradients contain commas and parentheses).
    private static func split(_ body: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0
        for character in body {
            if character == "(" { depth += 1 } else if character == ")" { depth -= 1 }
            if character == ";" && depth == 0 { parts.append(current); current = "" } else { current.append(character) }
        }
        parts.append(current)
        return parts
    }

    func declaration(_ selector: String, _ property: String) -> String? { rules[selector]?[property] }
    func property(_ name: String, dark: Bool) -> String? { declaration(dark ? ".mac.dark" : ".mac", "--\(name)") }

    func length(_ value: String?) -> CGFloat? {
        guard let value, value.hasSuffix("px"), let number = Double(value.dropLast(2)) else { return nil }
        return CGFloat(number)
    }

    func lengths(_ value: String?) -> [CGFloat] {
        (value ?? "").split(separator: " ").compactMap { $0 == "0" ? 0 : length(String($0)) }
    }

    func colour(_ value: String?) -> RGBA? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#"), trimmed.count == 4 { return colour("#" + trimmed.dropFirst().map { "\($0)\($0)" }.joined()) }
        if trimmed.hasPrefix("#"), trimmed.count == 7, let hex = UInt32(trimmed.dropFirst(), radix: 16) { return RGBA(hex: hex) }
        if trimmed.hasPrefix("rgba("), trimmed.hasSuffix(")") {
            let numbers = trimmed.dropFirst(5).dropLast().split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return numbers.count == 4 ? RGBA(numbers[0], numbers[1], numbers[2], numbers[3]) : nil
        }
        return nil
    }

    /// Every `#rrggbb` and `rgba(...)` in a value, in order (gradient stops, shadow colours).
    func colours(in value: String?) -> [RGBA] {
        guard let value else { return [] }
        let regex = try! NSRegularExpression(pattern: #"#(?:[0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})\b|rgba\([^)]*\)"#)
        return regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { match in
            colour(String(value[Range(match.range, in: value)!]))
        }
    }
}
