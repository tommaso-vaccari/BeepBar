import SwiftUI
import AppKit
import BeepbarCore
import BeepbarEngine

// Settings › Aspetto (15 Dec design revision): theme thumbnails, the seven palette cards, the
// per-course colour list and the custom palette editor. Colour decisions (contrast, distance from
// «Nuovo», «Correggi») live in `PaletteMath`; this file only draws them and writes through
// `PaletteController` / `SettingsAppearance` / the course colour store.

// MARK: Previews

/// The mini scene of a palette card (`.pvbox`): the wall, a window with its sidebar, a title, the
/// primary button, the «Nuovo» pill and four course dots. Drawn from a `PaletteMode` rather than
/// from `BeepbarStyle.Tokens`, so a card shows ITS palette while the app wears another.
struct PalettePreviewScene: View {
    let mode: PaletteMode
    let dots: [RGBA]

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [mode.wallTop.color, mode.wallBottom.color], startPoint: .top, endPoint: .bottom)
                ForEach(Array(zip(ShellWall.geometryForPreview, mode.wall).enumerated()), id: \.offset) { _, pair in
                    RadialGradient(colors: [pair.1.color, pair.1.with(alpha: 0).color], center: UnitPoint(x: pair.0.centre.x, y: pair.0.centre.y),
                                   startRadius: 0, endRadius: max(w, h) * pair.0.fade)
                }
                window(width: w, height: h)
            }
            .frame(width: w, height: h)
        }
    }

    private func window(width w: CGFloat, height h: CGFloat) -> some View {
        let winW = w * 0.78, winH = h * 0.94
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(mode.window.over(mode.wallBottom).color)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(mode.rim.color, lineWidth: 0.5))
            // Sidebar
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(mode.glassStart.over(mode.window.over(mode.wallBottom)).color)
                .frame(width: winW * 0.3, height: winH - 6).offset(x: 3, y: 3)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 2) { ForEach(["ff5f57", "febc2e", "28c840"], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 3, height: 3) } }
                        RoundedRectangle(cornerRadius: 2).fill(mode.fill2.color).frame(height: 4)
                        RoundedRectangle(cornerRadius: 2).fill(mode.selectionStrong.color).frame(height: 6)
                        RoundedRectangle(cornerRadius: 2).fill(mode.fill2.color).frame(height: 4)
                    }.padding(.horizontal, 3).padding(.top, 4).frame(width: winW * 0.3).offset(x: 3, y: 3)
                }
            // Main column
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(mode.label.with(alpha: 0.78).color).frame(width: winW * 0.36, height: 5)
                RoundedRectangle(cornerRadius: 2).fill(mode.secondary.with(alpha: 0.55).color).frame(width: winW * 0.56, height: 3)
                HStack(spacing: 4) {
                    Capsule().fill(mode.accent.color).frame(width: 24, height: 9)
                    Text("Nuovo").font(.system(size: 6, weight: .bold)).foregroundStyle(mode.newInk.color).padding(.horizontal, 4).frame(height: 9)
                        .background(mode.newBackground.color, in: Capsule())
                }.padding(.top, 1)
                HStack(spacing: 3) { ForEach(Array(dots.prefix(4).enumerated()), id: \.offset) { Circle().fill($1.color).frame(width: 7, height: 7) } }.padding(.top, 1)
            }.offset(x: winW * 0.37, y: 6)
        }
        .frame(width: winW, height: winH, alignment: .topLeading)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7))
        .shadow(color: mode.drop.color.opacity(0.5), radius: 5, y: 3)
        .offset(x: w * 0.15, y: h * 0.2)
    }
}

extension Color {
    /// `rrggbb` without the hash; only for the traffic-light dots of the previews.
    fileprivate init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// A `.pvbox`: the scene for a palette in the chosen theme (light, dark, or both split on the
/// diagonal for «Automatico»), 10 pt corners and the hairline + soft drop of the card.
struct PalettePreviewBox: View {
    enum Theme { case light, dark, split }
    let palette: AppPalette
    var theme: Theme
    var height: CGFloat = 84
    var radius: CGFloat = 10

    var body: some View {
        ZStack {
            if theme != .dark { PalettePreviewScene(mode: palette.light, dots: palette.courseHues.map(\.light)) }
            if theme != .light {
                PalettePreviewScene(mode: palette.dark, dots: palette.courseHues.map(\.dark))
                    .mask { if theme == .split { DiagonalHalf() } else { Rectangle() } }
            }
        }
        .frame(height: height).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    /// `clip-path: polygon(100% 0, 100% 100%, 0 100%)`: the lower right triangle.
    private struct DiagonalHalf: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY)); path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)); path.closeSubpath()
            return path
        }
    }
}

// MARK: The tab

/// The body of the «Aspetto» tab. Everything reads and writes the existing stores; it holds no
/// preference of its own beyond which course's colour popover is open.
struct SettingsLookView: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var palettes: PaletteController
    /// Opens the editor (the sheet is drawn by `SettingsScreen`, over the whole window).
    var edit: () -> Void
    @AppStorage(SettingsAppearance.key) private var appearance = "auto"
    @State private var swatchOpen: Int64?

    var body: some View {
        ComponentSettingsGroup(title: tr("Tema", "Theme")) {
            HStack(alignment: .top, spacing: 20) {
                HStack(spacing: 16) {
                    ForEach([("auto", tr("Automatico", "Automatic")), ("light", tr("Chiaro", "Light")), ("dark", tr("Scuro", "Dark"))], id: \.0) { id, title in
                        Button { SettingsAppearance.select(id) } label: {
                            VStack(spacing: 7) {
                                PalettePreviewBox(palette: palettes.palette, theme: id == "auto" ? .split : id == "light" ? .light : .dark, height: 82, radius: 9)
                                    .overlay { if appearance == id { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(BeepbarStyle.Tokens.accent.color, lineWidth: 2.5) } }
                                Text(title).font(.system(size: 12, weight: appearance == id ? .semibold : .regular)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                            }.frame(width: 132)
                        }.buttonStyle(PressScaleStyle())
                            .accessibilityLabel(title).accessibilityAddTraits(appearance == id ? [.isSelected] : [])
                    }
                }
                Text(SettingsLookModel.themeNote(appearance))
                    .font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6).frame(minHeight: 100)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
            .accessibilityIdentifier(SettingsFeature.theme.rawValue)
        }
        .tourTarget(.settingsTheme)
        ComponentSettingsGroup(title: tr("Palette", "Palette")) {
            paletteGrid.padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
                .accessibilityIdentifier(SettingsFeature.palette.rawValue)
        }
        .tourTarget(.settingsPalettes)
        courseColors.tourTarget(.settingsCourseColours)
    }

    // MARK: Palette cards

    private var paletteGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(AppPaletteID.builtIn) { id in card(id) }
            customCard
        }
    }

    private var theme: PalettePreviewBox.Theme { appearance == "light" ? .light : appearance == "dark" ? .dark : .split }

    private func card(_ id: AppPaletteID) -> some View {
        let selected = palettes.selection == id
        return Button { palettes.select(id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                PalettePreviewBox(palette: AppPalette.builtIn(id), theme: theme)
                    .overlay(alignment: .topTrailing) { if selected { SelectedCheck().padding(6) } }
                    .overlay { if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BeepbarStyle.Tokens.accent.color, lineWidth: 2.5) } }
                HStack(spacing: 6) {
                    Text(id.name).font(.system(size: 13, weight: .semibold))
                    if id == AppPalette.defaultID {
                        Text(tr("Predefinita", "Default")).font(.system(size: 10, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            .lineLimit(1).fixedSize().padding(.horizontal, 6).padding(.vertical, 3).background(BeepbarStyle.Tokens.fill2.color, in: Capsule())
                    }
                }.padding(.top, 7)
                Text(id.caption).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("\(id.name): \(id.caption)").accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("palette-\(id.rawValue)")
        .tourTarget(id == AppPaletteID.builtIn[0] ? .paletteFirst : id == AppPaletteID.builtIn[2] ? .paletteThird : nil)
    }

    /// The seventh card takes two grid cells, as in the mockup: the preview (the saved custom palette,
    /// or the dashed «Crea la tua») and, beside it, its name, caption and button. (`gridCellColumns`
    /// does nothing in a `LazyVGrid`, so the two halves are separate cells.)
    @ViewBuilder private var customCard: some View {
        let selected = palettes.selection == .custom
        if let custom = palettes.custom {
            Button { palettes.select(.custom) } label: {
                PalettePreviewBox(palette: PaletteMath.customPalette(custom), theme: theme)
                    .overlay(alignment: .topTrailing) { if selected { SelectedCheck().padding(6) } }
                    .overlay { if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BeepbarStyle.Tokens.accent.color, lineWidth: 2.5) } }
            }.buttonStyle(PressScaleStyle())
                .accessibilityLabel(tr("\(custom.name): palette personalizzata", "\(custom.name): custom palette"))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("palette-custom")
            customText(name: custom.name, button: ComponentButton(title: tr("Modifica…", "Edit…"), action: edit))
        } else {
            Button(action: edit) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(BeepbarStyle.Tokens.tertiary.color, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay { Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                    .frame(height: 84).frame(maxWidth: .infinity)
            }.buttonStyle(PressScaleStyle()).accessibilityLabel(tr("Crea la tua palette", "Create your palette"))
                .accessibilityIdentifier("palette-custom-new")
            customText(name: AppPaletteID.custom.name, button: ComponentButton(title: tr("Crea la tua", "Create yours"), systemImage: "plus", action: edit))
        }
    }

    private func customText(name: String, button: ComponentButton) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 13, weight: .semibold)).padding(.top, 4).lineLimit(1)
            Text(AppPaletteID.custom.caption).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            button.padding(.top, 8)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Course colours

    private var courses: [(id: Int64, abbreviation: String, name: String)] {
        authentication.courses.filter { authentication.enabledCourseIDs.contains($0.id) }
            .map { ($0.id, CourseAbbreviation.make($0.displayName), $0.displayName) }
    }

    @ViewBuilder private var courseColors: some View {
        let rows = courses
        let ids = rows.map(\.id)
        let chosen = authentication.chosenCourseHues(for: ids)
        let resolved = authentication.resolvedCourseHues(for: ids)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("Colori dei corsi", "Course colours")).font(.system(size: ComponentMetrics.settingsGroupTitle.font, weight: .semibold))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color).accessibilityAddTraits(.isHeader)
                Spacer()
                ComponentButton(title: tr("Ripristina i colori della palette", "Reset to the palette's colours"), kind: .ghost) { authentication.resetCourseColors(for: ids) }
                    .disabled(chosen.isEmpty).accessibilityIdentifier("course-colors-reset")
            }.padding(.horizontal, ComponentMetrics.settingsGroupTitle.horizontal).padding(.bottom, 4)
            ComponentSurface(grouped: true) {
                let columns = [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)]
                if rows.isEmpty {
                    Text(tr("I corsi sincronizzati compaiono qui.", "Synced courses appear here."))
                        .font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVGrid(columns: columns, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            courseRow(row, hueIndex: resolved[row.id] ?? 0, index: index)
                        }
                    }
                }
            }
            .accessibilityIdentifier(SettingsFeature.courseColors.rawValue)
            Text(tr("Il blu è riservato a «Nuovo»; i colori di stato hanno sempre pallino e parola.",
                    "Blue is reserved for “New”; status colours always come with a dot and a word."))
                .font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineSpacing(2)
                .padding(.horizontal, 4).padding(.top, 12)
        }
    }

    private func courseRow(_ row: (id: Int64, abbreviation: String, name: String), hueIndex: Int, index: Int) -> some View {
        let hues = CoursePalette.hues
        let hue = hues[min(max(hueIndex, 0), hues.count - 1)]
        return HStack(spacing: 12) {
            Button { swatchOpen = row.id } label: {
                Circle().fill(hue.light.color).frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                    .padding(2).background(BeepbarStyle.Tokens.surface2.color, in: Circle())
            }.buttonStyle(PressScaleStyle(amount: 0.88))
                .accessibilityLabel(tr("Colore di \(row.abbreviation): \(hue.name)", "Colour of \(row.abbreviation): \(hue.name)"))
                .popover(isPresented: Binding(get: { swatchOpen == row.id }, set: { if !$0, swatchOpen == row.id { swatchOpen = nil } }), arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("Colore", "Colour")).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        HStack(spacing: 6) {
                            ForEach(Array(hues.enumerated()), id: \.offset) { i, option in
                                Button { authentication.chooseCourseColor(i, for: row.id); swatchOpen = nil } label: {
                                    Circle().fill(option.light.color).frame(width: 16, height: 16)
                                        .overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
                                        .overlay { if i == hueIndex { Circle().stroke(BeepbarStyle.Tokens.label.color, lineWidth: 1.5).padding(-2.75) } }
                                }.buttonStyle(.plain).accessibilityLabel(option.name)
                            }
                        }
                    }.padding(12)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.abbreviation).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(row.name).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 44)
        .overlay(alignment: .top) { if index >= 2 { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) } }
        .overlay(alignment: .trailing) { if index % 2 == 0 { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(width: 0.5) } }
    }
}

/// What the theme note says for each choice (`themeNote` in the prototype).
nonisolated enum SettingsLookModel {
    static func themeNote(_ appearance: String) -> String {
        switch appearance {
        case "light": tr("Sempre chiaro, anche quando il Mac è in scuro.", "Always light, even when the Mac is in dark mode.")
        case "dark": tr("Sempre scuro, anche quando il Mac è in chiaro.", "Always dark, even when the Mac is in light mode.")
        default: tr("Segue l’aspetto del Mac: chiaro di giorno, scuro di sera.", "Follows the Mac's appearance: light by day, dark by night.")
        }
    }

    /// A contrast ratio as the editor prints it («4,5» in Italian, «4.5» in English).
    static func ratio(_ value: Double) -> String {
        let text = String(format: "%.1f", (value * 10).rounded(.down) / 10)
        return tr(text.replacingOccurrences(of: ".", with: ","), text)
    }

    /// The warning's sentence, from which of the two checks fail (`warnTxt`).
    static func warning(_ check: PaletteMath.AccentCheck) -> String {
        let near = tr("è troppo vicino al blu di «Nuovo»", "is too close to the blue of “New”")
        let contrast = tr("il testo bianco sul pulsante ha contrasto \(ratio(check.whiteContrast)):1 (ne servono 4,5:1)",
                          "white text on the button has a contrast of \(ratio(check.whiteContrast)):1 (4.5:1 is needed)")
        switch (check.distinctFromNew, check.contrastOK) {
        case (false, false): return tr("Questo colore \(near) e \(contrast).", "This colour \(near) and \(contrast).")
        case (false, true): return tr("Questo colore \(near): i due si confonderebbero.", "This colour \(near): the two would be confused.")
        default: return tr("Qui \(contrast).", "Here \(contrast).")
        }
    }

    static func legibility(_ level: PaletteMath.Legibility) -> String {
        switch level {
        case .best: tr("Ottima", "Excellent")
        case .good: tr("Buona", "Good")
        case .warn: tr("Attenzione", "Careful")
        }
    }
}

private struct SelectedCheck: View {
    var body: some View {
        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(BeepbarStyle.Tokens.onAccent.color)
            .frame(width: 18, height: 18).background(BeepbarStyle.Tokens.accent.color, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5))
    }
}

/// `:active { scale: .97 }` for the cards and swatches; none under Reduce Motion.
private struct PressScaleStyle: ButtonStyle {
    var amount: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? amount : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: Editor

/// The custom palette editor sheet (`.sheet.pes`): controls on the left, a live preview of the
/// window and the menu panel in light and dark on the right. It edits a copy: nothing reaches the
/// app until «Salva e usa» / «Salva», and «Annulla» leaves the saved palette untouched.
struct PaletteEditorSheet: View {
    @ObservedObject var palettes: PaletteController
    @State private var config: CustomPaletteConfig
    private let isNew: Bool
    private let dismiss = SheetDismiss()

    init(palettes: PaletteController, initial: CustomPaletteConfig? = nil) {
        self.palettes = palettes
        _config = State(initialValue: initial ?? palettes.custom ?? CustomPaletteConfig.seeded(from: .polimi))
        isNew = palettes.custom == nil
    }

    private var reading: PaletteMath.Reading { PaletteMath.read(config) }
    private var preview: AppPalette { PaletteMath.customPalette(config) }

    var body: some View {
        let reading = reading
        let check = reading.accent
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isNew ? tr("Crea la tua palette", "Create your palette") : tr("Modifica la palette", "Edit the palette"))
                    .font(.system(size: 15, weight: .bold))
                Text(tr("Parti da una palette e cambia solo ciò che vuoi: la prova a destra è in tempo reale, chiaro e scuro.",
                        "Start from a palette and change only what you want: the preview on the right is live, light and dark."))
                    .font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }.padding(EdgeInsets(top: 18, leading: 20, bottom: 8, trailing: 20))
            HStack(alignment: .top, spacing: 16) {
                controls(reading: reading, check: check).frame(maxWidth: .infinity, alignment: .topLeading)
                previews(reading: reading).frame(width: 250)
            }.padding(EdgeInsets(top: 8, leading: 22, bottom: 14, trailing: 20))
            footer
        }
        // Narrower than the 680 pt Settings window (the sheet is centred in it): a wider sheet is clipped on both sides.
        .frame(width: 656)
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .componentGlass(ComponentMetrics.sheet.radius, menu: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette-editor")
    }

    // MARK: Controls

    private func controls(reading: PaletteMath.Reading, check: PaletteMath.AccentCheck) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                caption(tr("Parti da", "Start from"))
                Spacer()
                ComponentPopupMenu(label: tr("Parti da", "Start from"),
                                   options: AppPaletteID.builtIn.map { .init(value: $0, title: $0.name) },
                                   selection: Binding(get: { AppPaletteID(rawValue: config.seed) ?? .polimi },
                                                      set: { config = CustomPaletteConfig.seeded(from: $0, name: config.name) }))
            }
            VStack(alignment: .leading, spacing: 6) {
                caption(tr("Colore delle azioni", "Action colour"))
                HStack(spacing: 6) {
                    ForEach(PaletteMath.accents, id: \.hex) { accent in
                        Button { config.accent = accent.hex } label: {
                            Circle().fill(Color(nsColor: PaletteEditorColour.ns(accent.hex))).frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                                .overlay { if config.accent.uppercased() == accent.hex { Circle().stroke(BeepbarStyle.Tokens.label.color, lineWidth: 1.5).padding(-3.5) } }
                        }.buttonStyle(.plain).accessibilityLabel(tr(accent.italianName, accent.englishName))
                    }
                    ColorPicker("", selection: Binding(get: { Color(nsColor: PaletteEditorColour.ns(config.accent)) },
                                                       set: { if let hex = PaletteEditorColour.hex($0) { config.accent = hex } }), supportsOpacity: false)
                        .labelsHidden().accessibilityLabel(tr("Scegli un altro colore", "Choose another colour"))
                }
                // The hex field sits under the swatches: with it inline the row is wider than the column
                // that fits the 680 pt Settings window (the sheet was clipped on both sides).
                ComponentField(label: "#RRGGBB", text: Binding(get: { config.accent.uppercased() },
                                                              set: { if PaletteMath.parseHex($0) != nil { config.accent = $0.uppercased() } }))
                    .frame(width: 96).accessibilityIdentifier("palette-editor-hex")
                if check.ok {
                    HStack(spacing: 6) {
                        Circle().fill(BeepbarStyle.Tokens.ok.color).frame(width: 6, height: 6)
                        Text(tr("Testo sul pulsante \(SettingsLookModel.ratio(check.whiteContrast)):1 · distinto da «Nuovo»",
                                "Text on the button \(SettingsLookModel.ratio(check.whiteContrast)):1 · distinct from “New”"))
                    }.font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                } else {
                    warningChip(check)
                }
            }
            sliderBlock(title: tr("Tono dei neutri", "Neutral tone"), value: Binding(get: { (config.tone + 1) / 2 }, set: { config.tone = ($0 * 2 - 1).rounded(toPlaces: 2) }),
                        ends: (tr("Freddo", "Cool"), tr("Neutro", "Neutral"), tr("Caldo", "Warm")), filled: false, id: "tone")
            VStack(alignment: .leading, spacing: 6) {
                caption(tr("Sfondo", "Wallpaper") + " · " + PaletteMath.wallpaper(config.wp).name)
                HStack(spacing: 7) {
                    ForEach(PaletteMath.wallpapers, id: \.id) { wp in
                        Button { config.wp = wp.id } label: {
                            let render = PaletteMath.wallpaperRender(wp.id, intensity: max(0.55, config.inten), dark: false)
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(LinearGradient(colors: render.stops.prefix(3).map { Color(red: $0.x / 255, green: $0.y / 255, blue: $0.z / 255) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: 30).frame(maxWidth: .infinity)
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
                                .overlay { if config.wp == wp.id { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(BeepbarStyle.Tokens.label.color, lineWidth: 1.5).padding(-3.5) } }
                        }.buttonStyle(.plain).accessibilityLabel(wp.name)
                    }
                }
                sliderRow(title: tr("Intensità", "Intensity"), value: $config.inten, ends: (tr("Tenue", "Subtle"), tr("Vivo", "Vivid")), id: "inten")
            }
            VStack(alignment: .leading, spacing: 6) {
                sliderBlock(title: tr("Trasparenza", "Transparency"), value: $config.trans,
                            ends: (tr("Più solida", "More solid"), "", tr("Più vetro", "More glass")), filled: true, id: "trans")
                if reading.clamped {
                    Text(tr("Limitata al \(Int((reading.tau * 100).rounded()))% per tenere il testo leggibile.",
                            "Limited to \(Int((reading.tau * 100).rounded()))% to keep the text readable."))
                        .font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                caption(tr("Colori dei corsi", "Course colours"))
                sliderRow(title: tr("Saturazione", "Saturation"), value: $config.sat, ends: (tr("Pastello", "Pastel"), tr("Intensi", "Vivid")), id: "sat")
                HStack(spacing: 4) { ForEach(Array(preview.courseHues.enumerated()), id: \.offset) { RoundedRectangle(cornerRadius: 4).fill($1.light.color).frame(height: 8) } }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
    }

    private func warningChip(_ check: PaletteMath.AccentCheck) -> some View {
        let fix = PaletteMath.fixAccent(config.accent)
        let fixCheck = PaletteMath.checkAccent(fix)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color).padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("Colore da correggere", "Colour to fix")).font(.system(size: 12, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
                    Text(SettingsLookModel.warning(check)).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                ComponentButton(title: tr("Correggi", "Fix")) { config.accent = fix }.accessibilityIdentifier("palette-editor-fix")
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: PaletteEditorColour.ns(fix))).frame(width: 12, height: 12).overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 0.5))
                    Text("\(fix) · \(tr("contrasto", "contrast")) \(SettingsLookModel.ratio(fixCheck.whiteContrast)):1")
                }.font(.system(size: 11).monospacedDigit())
            }.padding(.leading, 24)
        }
        .padding(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
        .background(BeepbarStyle.Tokens.warnBackground.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BeepbarStyle.Tokens.warn.color.opacity(0.5), lineWidth: 0.5))
        .accessibilityElement(children: .contain).accessibilityIdentifier("palette-editor-warning")
    }

    private func sliderBlock(title: String, value: Binding<Double>, ends: (String, String, String), filled: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(title)
            PaletteSlider(value: value, filled: filled, label: title).accessibilityIdentifier("palette-editor-\(id)")
            HStack {
                Text(ends.0); Spacer(); if !ends.1.isEmpty { Text(ends.1); Spacer() }; Text(ends.2)
            }.font(.system(size: 10.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, ends: (String, String), id: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).frame(width: 68, alignment: .leading)
            VStack(spacing: 2) {
                PaletteSlider(value: value, filled: true, label: title).accessibilityIdentifier("palette-editor-\(id)")
                HStack { Text(ends.0); Spacer(); Text(ends.1) }.font(.system(size: 10.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
        }
    }

    // MARK: Previews

    /// `EditorPreview` is drawn at 300 x 176 pt; the column is narrower so the sheet fits the 680 pt Settings window.
    private static let previewWidth: CGFloat = 250
    private static let previewScale: CGFloat = previewWidth / 300

    private func previews(reading: PaletteMath.Reading) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            caption(tr("Chiaro", "Light"))
            EditorPreview(mode: preview.light, hues: preview.courseHues.map(\.light), dark: false)
                .scaleEffect(Self.previewScale, anchor: .topLeading).frame(width: Self.previewWidth, height: 176 * Self.previewScale, alignment: .topLeading)
            caption(tr("Scuro", "Dark"))
            EditorPreview(mode: preview.dark, hues: preview.courseHues.map(\.dark), dark: true)
                .scaleEffect(Self.previewScale, anchor: .topLeading).frame(width: Self.previewWidth, height: 176 * Self.previewScale, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    caption(tr("Leggibilità", "Legibility"))
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(reading.level == .warn ? BeepbarStyle.Tokens.warn.color : BeepbarStyle.Tokens.ok.color).frame(width: 8, height: 8)
                        Text(SettingsLookModel.legibility(reading.level)).font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle((reading.level == .warn ? BeepbarStyle.Tokens.warnInk : BeepbarStyle.Tokens.okInk).color)
                    }
                }
                Text(tr("Testo \(SettingsLookModel.ratio(reading.text)):1 · secondario \(SettingsLookModel.ratio(reading.secondary)):1 · terziario \(SettingsLookModel.ratio(reading.tertiary)):1",
                        "Text \(SettingsLookModel.ratio(reading.text)):1 · secondary \(SettingsLookModel.ratio(reading.secondary)):1 · tertiary \(SettingsLookModel.ratio(reading.tertiary)):1"))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.top, 3)
            .accessibilityElement(children: .combine).accessibilityIdentifier("palette-editor-legibility")
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(tr("Nome", "Name")).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            ComponentField(label: tr("Nome della palette", "Palette name"), text: $config.name).frame(width: 200)
            Spacer()
            ComponentButton(title: tr("Ripristina", "Reset"), kind: .ghost) {
                config = CustomPaletteConfig.seeded(from: AppPaletteID(rawValue: config.seed) ?? .polimi, name: config.name)
            }.accessibilityIdentifier("palette-editor-reset")
            ComponentButton(title: tr("Annulla", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("palette-editor-cancel")
            ComponentButton(title: isNew ? tr("Salva e usa", "Save and use") : tr("Salva", "Save"), kind: .primary) {
                var saved = config
                if saved.name.trimmingCharacters(in: .whitespaces).isEmpty { saved.name = CustomPaletteConfig.defaultName }
                palettes.saveCustom(saved)
                dismiss()
            }.keyboardShortcut(.defaultAction).accessibilityIdentifier("palette-editor-save")
        }
        .padding(EdgeInsets(top: 12, leading: 22, bottom: 14, trailing: 22))
        .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }
}

/// The editor's live preview (`.pvx`): a window with a sidebar, three course rows, the primary
/// button and «Nuovo», and the menu panel at the right, drawn from the palette being edited.
private struct EditorPreview: View {
    let mode: PaletteMode
    let hues: [RGBA]
    let dark: Bool

    var body: some View {
        let base = mode.window.over(mode.wallBottom)
        ZStack(alignment: .topLeading) {
            PalettePreviewScene(mode: mode, dots: []).opacity(1)
            // Window
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(base.color)
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(mode.glassStart.over(base).color).frame(width: 50).padding(3)
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(mode.label.with(alpha: 0.78).color).frame(width: 60, height: 6)
                    ForEach([0, 1, 4], id: \.self) { i in
                        HStack(spacing: 6) {
                            Circle().fill(hues[min(i, hues.count - 1)].color).frame(width: 8, height: 8)
                            RoundedRectangle(cornerRadius: 2).fill(mode.label.with(alpha: 0.55).color).frame(width: 34, height: 4)
                            Capsule().fill(mode.fill2.color).frame(height: 4).overlay(alignment: .leading) {
                                Capsule().fill(hues[min(i, hues.count - 1)].color).frame(width: [60, 44, 30][[0, 1, 4].firstIndex(of: i) ?? 0])
                            }
                        }
                    }
                    HStack(spacing: 4) {
                        Capsule().fill(mode.accent.color).frame(width: 24, height: 9)
                        Text("Nuovo").font(.system(size: 6, weight: .bold)).foregroundStyle(mode.newInk.color).padding(.horizontal, 4).frame(height: 9)
                            .background(mode.newBackground.color, in: Capsule())
                    }
                }.padding(.leading, 60).padding(.top, 11)
            }
            .frame(width: 184, height: 170)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10).strokeBorder(mode.rim.color, lineWidth: 0.5))
            .offset(x: 12, y: 20)
            // Menu panel
            VStack(alignment: .leading, spacing: 9) {
                RoundedRectangle(cornerRadius: 2).fill(mode.label.with(alpha: 0.75).color).frame(width: 54, height: 5)
                ForEach([0, 1, 4], id: \.self) { i in
                    HStack(spacing: 6) {
                        Circle().fill(hues[min(i, hues.count - 1)].color).frame(width: 8, height: 8)
                        RoundedRectangle(cornerRadius: 2).fill(mode.label.with(alpha: 0.55).color).frame(height: 4)
                    }
                }
                Spacer(minLength: 0)
                Capsule().fill(mode.accent.color).frame(height: 12)
            }
            .padding(EdgeInsets(top: 10, leading: 9, bottom: 9, trailing: 9))
            .frame(width: 100, height: 130)
            .background(mode.glassMenu.over(base).color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(mode.rim.color, lineWidth: 0.5))
            .shadow(color: mode.drop.color.opacity(0.5), radius: 8, y: 6)
            .offset(x: 190, y: 36)
        }
        .frame(width: 300, height: 176, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// `.rng`: a 4 pt track, a white 16 pt thumb, filled with the accent up to the thumb (or bare for
/// the two-way tone slider). Keyboard: arrows move it in 5% steps (VoiceOver «adjustable»).
private struct PaletteSlider: View {
    @Binding var value: Double
    var filled: Bool
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - 16
            ZStack(alignment: .leading) {
                Capsule().fill(BeepbarStyle.Tokens.fill2.color).frame(height: 4).padding(.horizontal, 8)
                if filled { Capsule().fill(BeepbarStyle.Tokens.accent.color).frame(width: max(0, width * value) + 8, height: 4).padding(.leading, 8).offset(x: -8 + 8) }
                Circle().fill(.white).frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                    .offset(x: width * value)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = min(1, max(0, ((drag.location.x - 8) / max(1, width)))).rounded(toPlaces: 2)
            })
        }
        .frame(height: 18)
        .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(1, value + 0.05)
            case .decrement: value = max(0, value - 0.05)
            @unknown default: break
            }
        }
    }
}

/// Hex ⇄ colour for the colour well, through `PaletteMath` so the editor never keeps two parsers.
enum PaletteEditorColour {
    static func ns(_ hex: String) -> NSColor {
        let c = PaletteMath.parseHex(hex) ?? SIMD3<Double>(0, 0, 0)
        return NSColor(srgbRed: c.x / 255, green: c.y / 255, blue: c.z / 255, alpha: 1)
    }
    static func hex(_ color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return PaletteMath.hex(SIMD3<Double>(rgb.redComponent * 255, rgb.greenComponent * 255, rgb.blueComponent * 255))
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double { let m = pow(10, Double(places)); return (self * m).rounded() / m }
}
