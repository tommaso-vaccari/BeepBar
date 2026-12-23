import AppKit
import QuickLookThumbnailing
import SwiftUI
import BeepbarCore

// Finder-style view modes of the course Materials page: Icons, List, Columns and Gallery.
// The list itself stays in `CourseMaterialsContent` (it is the page's original table); the other three
// modes live here. They read the same `CourseMaterialsModel` and call back into the page for every action
// (select, preview, rename, menu), so each mode behaves exactly like a list row.

/// The four views. The raw value is persisted (`@AppStorage`), so keep the strings stable.
enum MaterialsViewMode: String, CaseIterable {
    case icons, list, columns, gallery

    var title: String {
        switch self {
        case .icons: tr("Icone", "Icons")
        case .list: tr("Elenco", "List")
        case .columns: tr("Colonne", "Columns")
        case .gallery: tr("Galleria", "Gallery")
        }
    }

    @MainActor var glyph: PanelSVGGlyph {
        let size: CGFloat = 16
        switch self {
        case .icons: return PanelSVGGlyph.grid(size: size)
        case .list: return PanelSVGGlyph.list(size: size)
        case .columns: return PanelSVGGlyph(["M5 4.5h14a1 1 0 0 1 1 1v13a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1v-13a1 1 0 0 1 1-1z", "M9.3 4.5v15M14.7 4.5v15"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
        case .gallery: return PanelSVGGlyph(["M5 4h14a1 1 0 0 1 1 1v8.5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1z", "M5 17.5h3V20H5zM10.5 17.5h3V20h-3zM16 17.5h3V20h-3z"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
        }
    }
}

/// Same collapsing switch as Home's layout picker.
struct MaterialsViewPicker: View {
    @Binding var mode: MaterialsViewMode
    var body: some View {
        ComponentViewToggle(items: MaterialsViewMode.allCases.map { .init(id: $0, title: $0.title, glyph: $0.glyph) },
                            selection: $mode, dimensions: ComponentMetrics.homeLayoutToggle, showsHelp: true,
                            collapsesUntilHover: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(tr("Vista dei materiali", "Materials view"))
    }
}

/// A keyboard move the active mode should scroll to. The nonce lets the same id be requested twice.
struct MaterialsScrollRequest: Equatable {
    let id: String
    let nonce: Int
}

/// Everything a view mode needs from the page. Selection ids are a file's id, or `folder:<path>` for a folder.
struct MaterialsBrowseContext {
    let model: CourseMaterialsModel
    /// Account/root/listing identity of the source: thumbnails are cached per identity.
    let identity: UUID
    let hueIndex: Int
    let selection: String?
    let scrollTarget: MaterialsScrollRequest?
    let texts: (CourseMaterialsFile) -> (date: String, size: String)
    let resolve: (CourseMaterialsFile) async -> ActivityFileAction
    let selectFile: (CourseMaterialsFile) -> Void
    let selectFolder: (String) -> Void
    let openFolder: (String) -> Void
    let preview: (CourseMaterialsFile) -> Void
    let deselect: () -> Void
    let menu: (CourseMaterialsFile) -> [ComponentMenu.Item]
    /// The file's name, or its inline rename field.
    let name: (CourseMaterialsFile) -> AnyView
}

// MARK: - Thumbnails

/// Sendable carrier for the generator's result (QuickLook hands the image back on its own queue).
private struct MaterialsThumbnailBox: @unchecked Sendable { let image: NSImage }

/// Runs off the main actor: `QLThumbnailGenerator` renders on its own queues. Cancelling the task cancels the
/// request, so a tile that scrolls away stops costing anything.
private nonisolated func generateMaterialsThumbnail(url: URL, side: CGFloat, scale: CGFloat) async -> MaterialsThumbnailBox? {
    let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                               representationTypes: .thumbnail)
    nonisolated(unsafe) let handle = request
    return await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<MaterialsThumbnailBox?, Never>) in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: handle) { representation, _ in
                continuation.resume(returning: representation.map { MaterialsThumbnailBox(image: $0.nsImage) })
            }
        }
    } onCancel: {
        QLThumbnailGenerator.shared.cancel(handle)
    }
}

/// In-memory thumbnails keyed by account/listing identity, file, modification date, size, requested side and
/// scale: an edited or replaced file never shows its old picture. Evicts under memory pressure (NSCache).
@MainActor final class MaterialsThumbnails {
    static let shared = MaterialsThumbnails()
    private let cache = NSCache<NSString, NSImage>()
    private init() {
        cache.countLimit = 600
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    nonisolated static func key(identity: UUID, file: CourseMaterialsFile, side: CGFloat, scale: CGFloat) -> String {
        "\(identity.uuidString)|\(file.id)|\(file.path)|\(file.modified.timeIntervalSinceReferenceDate)|\(file.bytes)|\(Int(side))@\(Int(scale))"
    }

    func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    func store(_ image: NSImage, key: String, scale: CGFloat) {
        let cost = Int(image.size.width * image.size.height * scale * scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func generate(url: URL, side: CGFloat, scale: CGFloat) async -> NSImage? {
        await generateMaterialsThumbnail(url: url, side: side, scale: scale)?.image
    }
}

/// A file's picture: its QuickLook thumbnail when the file is on this Mac and has one, the file glyph meanwhile
/// and for ever otherwise. The request starts only after `settle` (so a fast scroll requests nothing for rows it
/// passes), runs off the main thread, and is cancelled when the tile leaves the screen (`.task(id:)`).
struct MaterialsThumbnail: View {
    let file: CourseMaterialsFile
    let ctx: MaterialsBrowseContext
    let side: CGFloat
    /// The preview area: take all the room the parent offers instead of a fixed square.
    var fills = false
    var settle: Duration = .milliseconds(120)
    @Environment(\.displayScale) private var displayScale
    /// Bumped when a thumbnail lands in the cache so this tile redraws; the cache is the single source.
    @State private var arrivals = 0

    var body: some View {
        let key = MaterialsThumbnails.key(identity: ctx.identity, file: file, side: side, scale: displayScale)
        let image = MaterialsThumbnails.shared.cached(key)
        let _ = arrivals
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .hairlineRing(cornerRadius: 6)
            } else {
                MaterialsDocumentGlyph(fileExtension: file.fileExtension, hueIndex: ctx.hueIndex, side: min(side, 170))
            }
        }
        .frame(width: fills ? nil : side, height: fills ? nil : side)
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills ? .infinity : nil)
        .task(id: key) { await load(key: key) }
    }

    private func load(key: String) async {
        let thumbnails = MaterialsThumbnails.shared
        guard thumbnails.cached(key) == nil else { return }
        guard (try? await Task.sleep(for: settle)) != nil else { return }
        // The source's own resolver validates the file under the current account and root. A file that is not
        // downloaded (or is not openable) resolves to something else and keeps its glyph.
        guard case .open(let url) = await ctx.resolve(file), !Task.isCancelled else { return }
        guard let image = await thumbnails.generate(url: url, side: side, scale: displayScale), !Task.isCancelled else { return }
        thumbnails.store(image, key: key, scale: displayScale)
        arrivals += 1
    }
}

// MARK: - Shared row/tile behaviour

private extension View {
    /// Selection and double-click are delivered independently, as in the list row (#340).
    func materialsTaps(select: @escaping () -> Void, open: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 1).onEnded { select() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
    }

    func materialsHighlight(selected: Bool, soft: Bool = false, radius: CGFloat = BeepbarStyle.Radius.row) -> some View {
        modifier(MaterialsHighlight(selected: selected, soft: soft, radius: radius))
    }
}

/// Selected / hovered background shared by every tile and column row. Hover-in is ignored while the pane scrolls
/// (see `MaterialsScrollMonitor`): a still pointer would otherwise flip the highlight of every tile that passes.
private struct MaterialsHighlight: ViewModifier {
    let selected: Bool
    let soft: Bool
    let radius: CGFloat
    @State private var hovering = false

    private struct Visual: Equatable { let selected: Bool, soft: Bool, hovering: Bool }

    func body(content: Content) -> some View {
        let fill = selected ? BeepbarStyle.Tokens.rowSelected.color
            : (soft || hovering) ? BeepbarStyle.Tokens.rowHover.color : Color.clear
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .motionAnimation(BeepbarStyle.Motion.rowHover, value: Visual(selected: selected, soft: soft, hovering: hovering))
            .onHover { inside in
                if MaterialsScrollMonitor.shared.isScrolling {
                    guard !inside, hovering else { return }
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { hovering = false }
                } else { hovering = inside }
            }
    }
}

private struct MaterialsScrollOnRequest: ViewModifier {
    let request: MaterialsScrollRequest?
    let proxy: ScrollViewProxy
    var anchor: UnitPoint? = nil
    func body(content: Content) -> some View {
        content.onChange(of: request) { _, new in
            if let new { proxy.scrollTo(new.id, anchor: anchor) }
        }
    }
}

// MARK: - Tiles (Icons, Gallery strip)

/// A file as a tile: picture over name. `compact` (the Gallery's strip) drops the name.
struct MaterialsFileTile: View {
    let file: CourseMaterialsFile
    let ctx: MaterialsBrowseContext
    var compact = false
    var tourMark = false

    var body: some View {
        let selected = ctx.selection == file.id
        VStack(spacing: 6) {
            MaterialsThumbnail(file: file, ctx: ctx, side: compact ? 52 : 72)
            if !compact {
                ctx.name(file)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, file.state == .new ? .bold : .medium))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, compact ? 4 : 6).padding(.vertical, compact ? 4 : 8)
        .frame(width: compact ? 62 : nil, height: compact ? 62 : nil)
        .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? nil : 118, alignment: .top)
        .overlay(alignment: .topTrailing) {
            if file.state == .new {
                Circle().fill(BeepbarStyle.Tokens.accent.color).frame(width: 8, height: 8).padding(compact ? 6 : 10)
            }
        }
        .materialsHighlight(selected: selected, radius: BeepbarStyle.Radius.tile)
        .tourTarget(tourMark ? .materialFile : nil)
        .materialsTaps(select: { ctx.selectFile(file) }, open: { ctx.preview(file) })
        .dropdownContextMenu { ctx.menu(file) }
        .help(compact ? file.name : "")
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("materials-file-\(file.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: CourseMaterialsAction.preview.title) { ctx.preview(file) }
    }
}

/// A folder as a tile; double-click opens it.
struct MaterialsFolderTile: View {
    let folder: CourseMaterialsModel.FolderEntry
    let ctx: MaterialsBrowseContext
    var compact = false
    var tourMark = false

    var body: some View {
        let selected = ctx.selection == folder.id
        VStack(spacing: 6) {
            MaterialsFolderGlyph(hueIndex: ctx.hueIndex, side: compact ? 52 : 72)
            if !compact {
                VStack(spacing: 1) {
                    Text(folder.name)
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, .medium))
                        .foregroundStyle(BeepbarStyle.Tokens.label.color)
                        .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    Text(tr("\(folder.count) file", englishCount(folder.count, "file", "files")))
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }.frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, compact ? 4 : 6).padding(.vertical, compact ? 4 : 8)
        .frame(width: compact ? 62 : nil, height: compact ? 62 : nil)
        .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? nil : 118, alignment: .top)
        .materialsHighlight(selected: selected, radius: BeepbarStyle.Radius.tile)
        .tourTarget(tourMark ? .materialFolder : nil)
        .materialsTaps(select: { ctx.selectFolder(folder.path) }, open: { ctx.openFolder(folder.path) })
        .help(compact ? folder.name : "")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folder.name)
        .accessibilityIdentifier("materials-folder-\(folder.path)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: tr("Apri", "Open")) { ctx.openFolder(folder.path) }
    }
}

// MARK: - Icons

struct MaterialsIconsView: View {
    let ctx: MaterialsBrowseContext
    /// The folder shown ("" is the course).
    let path: String
    /// Written back so Up/Down can move by a row of tiles.
    @Binding var columns: Int
    private nonisolated static let tileWidth: CGFloat = 108
    private nonisolated static let gap: CGFloat = 4

    var body: some View {
        let children = ctx.model.children(of: path)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth, maximum: Self.tileWidth + 14), spacing: Self.gap, alignment: .top)],
                              alignment: .leading, spacing: Self.gap) {
                        ForEach(children.folders) { MaterialsFolderTile(folder: $0, ctx: ctx, tourMark: $0.id == children.folders.first?.id) }
                        ForEach(children.files) { MaterialsFileTile(file: $0, ctx: ctx, tourMark: $0.id == children.files.first?.id) }
                    }
                    .padding(.horizontal, ComponentMetrics.row.horizontal).padding(.vertical, 10)
                    .onGeometryChange(for: Int.self) { proxy in
                        max(1, Int((proxy.size.width - 2 * ComponentMetrics.row.horizontal + Self.gap) / (Self.tileWidth + Self.gap)))
                    } action: { columns = $0 }
                    if children.isEmpty { ComponentTableFooter(text: ctx.model.emptyText) }
                }
                // Empty space deselects; tiles own their taps.
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { ctx.deselect() } }
            }
            .modifier(MaterialsScrollOnRequest(request: ctx.scrollTarget, proxy: proxy))
        }
    }
}

// MARK: - Columns

/// Miller columns: the course, then each opened folder; the last column shows the selected file's details.
struct MaterialsColumnsView: View {
    let ctx: MaterialsBrowseContext
    /// The deepest opened folder ("" is the course).
    let path: String
    private static let columnWidth: CGFloat = 232

    static func prefixes(of path: String) -> [String] {
        var result = [""]
        var current = ""
        for part in path.split(separator: "/") {
            current = current.isEmpty ? String(part) : current + "/" + part
            result.append(current)
        }
        return result
    }

    var body: some View {
        let file = ctx.model.matchingFile(id: ctx.selection)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(Self.prefixes(of: path), id: \.self) { prefix in
                            MaterialsColumn(ctx: ctx, prefix: prefix, openPath: path).frame(width: Self.columnWidth)
                        }
                        if let file {
                            MaterialsInfoPane(file: file, ctx: ctx).id("columns-info")
                        }
                        Color.clear.frame(width: 1).id("columns-end")
                    }.frame(height: geometry.size.height)
                }
                .onChange(of: path) { _, _ in proxy.scrollTo("columns-end", anchor: .trailing) }
                .onChange(of: ctx.selection) { _, _ in proxy.scrollTo("columns-end", anchor: .trailing) }
            }
        }
    }
}

private struct MaterialsColumn: View {
    let ctx: MaterialsBrowseContext
    let prefix: String
    let openPath: String

    var body: some View {
        let children = ctx.model.children(of: prefix)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(children.folders) { folder in
                        let selected = ctx.selection == folder.id
                        // The folders on the way to the opened column stay marked, as in Finder.
                        let onPath = openPath == folder.path || openPath.hasPrefix(folder.path + "/")
                        MaterialsColumnRow(title: folder.name, folder: true, hueIndex: ctx.hueIndex, fresh: false,
                                           selected: selected, onPath: onPath && !selected)
                            .tourTarget(folder.id == children.folders.first?.id ? .materialFolder : nil)
                            .materialsTaps(select: { ctx.selectFolder(folder.path) }, open: { ctx.openFolder(folder.path) })
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(folder.name)
                            .accessibilityIdentifier("materials-folder-\(folder.path)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    ForEach(children.files) { file in
                        let selected = ctx.selection == file.id
                        MaterialsColumnRow(title: file.name, fileExtension: file.fileExtension, hueIndex: ctx.hueIndex,
                                           fresh: file.state == .new, selected: selected, onPath: false,
                                           name: ctx.name(file))
                            .tourTarget(file.id == children.files.first?.id ? .materialFile : nil)
                            .materialsTaps(select: { ctx.selectFile(file) }, open: { ctx.preview(file) })
                            .dropdownContextMenu { ctx.menu(file) }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("materials-file-\(file.id)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityAction(named: CourseMaterialsAction.preview.title) { ctx.preview(file) }
                    }
                    if children.isEmpty { ComponentTableFooter(text: ctx.model.emptyText) }
                }
                .padding(6)
            }
            .modifier(MaterialsScrollOnRequest(request: ctx.scrollTarget, proxy: proxy))
        }
        .overlay(alignment: .trailing) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(width: 0.5) }
    }
}

private struct MaterialsColumnRow: View {
    let title: String
    var fileExtension = ""
    var folder = false
    let hueIndex: Int
    let fresh: Bool
    let selected: Bool
    let onPath: Bool
    var name: AnyView? = nil

    var body: some View {
        HStack(spacing: 8) {
            ComponentFileIcon(fileExtension: fileExtension, folder: folder, hueIndex: hueIndex)
            Group {
                if let name { name } else { Text(title) }
            }
            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, fresh ? .bold : .medium))
            .foregroundStyle(BeepbarStyle.Tokens.label.color)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            if folder {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
            }
        }
        .padding(.horizontal, 8).frame(height: 34)
        .materialsHighlight(selected: selected, soft: onPath)
    }
}

/// The last column: a picture, the name and the facts the list shows in its columns.
private struct MaterialsInfoPane: View {
    let file: CourseMaterialsFile
    let ctx: MaterialsBrowseContext

    var body: some View {
        let texts = ctx.texts(file)
        VStack(spacing: 14) {
            MaterialsThumbnail(file: file, ctx: ctx, side: 200)
            ctx.name(file)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .lineLimit(3).truncationMode(.middle).multilineTextAlignment(.center)
            VStack(spacing: 6) {
                fact(tr("Tipo", "Kind"), file.fileExtension.isEmpty ? "—" : file.fileExtension.uppercased())
                fact(tr("Modificato", "Modified"), texts.date)
                fact(tr("Dimensione", "Size"), texts.size)
                if let badge = file.badge { fact(tr("Stato", "Status"), badge) }
            }
            ComponentButton(title: CourseMaterialsAction.preview.title) { ctx.preview(file) }
            Spacer(minLength: 0)
        }
        .padding(16).frame(width: 288)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1)
        }.font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
    }
}

// MARK: - Gallery

/// The selected file large, with a strip of the folder's files under it.
struct MaterialsGalleryView: View {
    let ctx: MaterialsBrowseContext
    let path: String

    var body: some View {
        let children = ctx.model.children(of: path)
        // Nothing selected yet: preview the first file without changing the selection.
        let current = children.files.first { $0.id == ctx.selection } ?? (ctx.selection == nil ? children.files.first : nil)
        let folder = children.folders.first { $0.id == ctx.selection }
        VStack(spacing: 0) {
            Group {
                if let current {
                    VStack(spacing: 10) {
                        MaterialsThumbnail(file: current, ctx: ctx, side: 560, fills: true)
                            .tourTarget(.materialFile)
                            .onTapGesture(count: 2) { ctx.preview(current) }
                        VStack(spacing: 3) {
                            ctx.name(current)
                                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .semibold))
                                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                                .lineLimit(1).truncationMode(.middle)
                            let texts = ctx.texts(current)
                            Text("\(current.fileExtension.isEmpty ? "—" : current.fileExtension.uppercased()) · \(texts.date) · \(texts.size)")
                                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        }
                    }
                } else if let folder {
                    VStack(spacing: 10) {
                        MaterialsFolderGlyph(hueIndex: ctx.hueIndex, side: 170).frame(maxHeight: .infinity)
                        Text(folder.name).font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .semibold))
                            .foregroundStyle(BeepbarStyle.Tokens.label.color)
                        Text(tr("\(folder.count) file", englishCount(folder.count, "file", "files")))
                            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    }
                } else {
                    ComponentTableFooter(text: ctx.model.emptyText).frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { ctx.deselect() }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(children.folders) { MaterialsFolderTile(folder: $0, ctx: ctx, compact: true, tourMark: $0.id == children.folders.first?.id) }
                        ForEach(children.files) { MaterialsFileTile(file: $0, ctx: ctx, compact: true, tourMark: current == nil && $0.id == children.files.first?.id) }
                    }.padding(.horizontal, ComponentMetrics.row.horizontal).padding(.vertical, 8)
                }
                .modifier(MaterialsScrollOnRequest(request: ctx.scrollTarget, proxy: proxy, anchor: .center))
            }
            .frame(height: 80)
            .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
        }
    }
}

// MARK: - Bar under the header (Icons, Columns, Gallery)

/// Where you are (Icons and Gallery browse one folder at a time) and how the files are ordered. The list has its
/// own sortable column header instead.
struct MaterialsModeBar: View {
    let showsPath: Bool
    @Binding var path: String
    @Binding var sort: String

    var body: some View {
        HStack(spacing: 8) {
            if showsPath {
                IconButton(systemImage: "chevron.left", label: tr("Cartella superiore", "Enclosing folder"), glyphSize: 13) {
                    path = (path as NSString).deletingLastPathComponent
                }.disabled(path.isEmpty)
                breadcrumbs
            }
            Spacer(minLength: 0)
            ComponentSegment(items: CourseMaterialsModel.Sort.allCases.map { .init(id: $0.rawValue, title: $0.title) }, selection: $sort)
        }
        .padding(.horizontal, ComponentMetrics.header.horizontal).frame(height: 36)
        .overlay(alignment: .bottom) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }

    private var breadcrumbs: some View {
        let parts = MaterialsColumnsView.prefixes(of: path)
        return HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, prefix in
                if index > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.tertiary.color) }
                Button { path = prefix } label: {
                    Text(index == 0 ? tr("Corso", "Course") : (prefix as NSString).lastPathComponent).lineLimit(1)
                }.buttonStyle(.plain)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, index == parts.count - 1 ? .semibold : .medium))
                    .foregroundStyle((index == parts.count - 1 ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                    .disabled(index == parts.count - 1)
            }
        }
    }
}

// MARK: - Large glyphs (Icons, Columns preview, Gallery)

/// The course hue for a tile, in the current appearance. Out-of-range indexes wrap instead of trapping.
private func materialsHue(_ index: Int, _ scheme: ColorScheme) -> RGBA {
    let hues = CoursePalette.hues
    return hues[((index % hues.count) + hues.count) % hues.count].solid(for: scheme)
}

/// A folder drawn at its own size in the course's colour (the list's 16 pt glyph scaled up looked flat and
/// blurry): a deeper back panel with its tab, a softly lit front panel and a hairline, like the course covers.
struct MaterialsFolderGlyph: View {
    let hueIndex: Int
    let side: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = materialsHue(hueIndex, scheme)
        let dark = scheme == .dark
        let back = dark ? base.mixed(0.62, with: .black(1)) : base.shaded(0.08)
        let frontTop = dark ? base.mixed(0.82, with: .white(1)) : base.mixed(0.58, with: .white(1))
        let frontBottom = dark ? base.mixed(0.7, with: .black(1)) : base.mixed(0.82, with: .white(1))
        let width = side * 0.9, height = side * 0.7
        let radius = side * 0.09
        ZStack(alignment: .bottom) {
            // Back panel with the tab on its top-left edge.
            ZStack(alignment: .topLeading) {
                UnevenRoundedRectangle(topLeadingRadius: radius * 0.7, bottomLeadingRadius: 0, bottomTrailingRadius: 0,
                                       topTrailingRadius: radius * 0.7, style: .continuous)
                    .fill(back.color).frame(width: width * 0.42, height: height * 0.2)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(back.color).frame(width: width, height: height * 0.86).offset(y: height * 0.12)
            }
            .frame(width: width, height: height, alignment: .topLeading)
            // Front panel, lit from the top.
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [frontTop.color, frontBottom.color], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(RGBA.white(dark ? 0.18 : 0.55).color, lineWidth: max(0.5, side / 96))
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                }
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(base.shaded(0.35).with(alpha: dark ? 0.35 : 0.18).color, lineWidth: 0.5))
                .frame(width: width, height: height * 0.74)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// A document drawn at its own size: a light page with a folded corner in the course's colour, a few faint
/// lines and the file kind's label, so files sit with their course like the covers and folders do.
struct MaterialsDocumentGlyph: View {
    let fileExtension: String
    let hueIndex: Int
    let side: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = materialsHue(hueIndex, scheme)
        let dark = scheme == .dark
        let width = side * 0.7, height = side * 0.88
        let fold = side * 0.2
        let radius = side * 0.06
        let page = MaterialsPageShape(fold: fold, radius: radius)
        ZStack(alignment: .topLeading) {
            page.fill(BeepbarStyle.Tokens.surface2.color)
            page.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5)
            // The folded corner, in the course tint.
            MaterialsFoldShape(radius: radius * 0.6)
                .fill(LinearGradient(colors: [base.mixed(dark ? 0.85 : 0.55, with: .white(1)).color, base.color],
                                     startPoint: .bottomLeading, endPoint: .topTrailing))
                .frame(width: fold, height: fold)
                .offset(x: width - fold)
            // Faint text lines in the course tint.
            VStack(alignment: .leading, spacing: side * 0.05) {
                ForEach(0..<4, id: \.self) { line in
                    Capsule().fill(base.with(alpha: dark ? 0.32 : 0.22).color)
                        .frame(width: width * (line == 3 ? 0.36 : 0.58), height: max(1.5, side * 0.03))
                }
            }
            .padding(.leading, width * 0.15).padding(.top, height * 0.3)
        }
        .frame(width: width, height: height)
        .overlay(alignment: .bottomLeading) {
            Text(FileKindColor.label(for: fileExtension))
                .font(.system(size: max(7, side * 0.13), weight: .heavy)).lineLimit(1).fixedSize()
                .foregroundStyle(.white)
                .padding(.horizontal, side * 0.05).padding(.vertical, side * 0.012)
                .background(FileKindColor.color(for: fileExtension),
                            in: RoundedRectangle(cornerRadius: side * 0.035, style: .continuous))
                .padding(.leading, width * 0.13).padding(.bottom, height * 0.12)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// A page whose top-right corner is cut for the fold.
private struct MaterialsPageShape: InsettableShape {
    let fold: CGFloat
    let radius: CGFloat
    var inset: CGFloat = 0
    func inset(by amount: CGFloat) -> MaterialsPageShape { var copy = self; copy.inset += amount; return copy }
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.maxX - radius, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - radius), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The fold: a triangle from the cut edge to the page's inner corner, its inner corner rounded.
private struct MaterialsFoldShape: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
