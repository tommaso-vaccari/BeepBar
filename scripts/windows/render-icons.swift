// Rasterises the Windows icon masters (SVG) into ICO files and PNG tiles. macOS only: AppKit's own
// SVG renderer, like scripts/release/render-app-icon.swift. Outputs are committed, so Windows builds need no renderer.
//
// Usage: swift scripts/windows/render-icons.swift <repo root> [--check] [--contact-sheet <reference dir>]
//   (no flag)       writes every ICO/PNG next to the masters
//   --check         renders in memory and fails when a committed file differs by more than 2/255 per
//                   channel (pixel comparison, not bytes, so OS PNG encoder changes do not matter)
//   --contact-sheet writes Assets/contact-sheet.png; the directory holds WinTrayIcons.png and WinAppIcon.png
//
// Pixel hinting. The masters are drawn on a 24-unit tray canvas / 1024-unit app canvas. Before
// rendering, the helper rewrites the SVG text for the target size so that edges land on whole pixels:
//   * tray: the tile is snapped to an even whole-pixel size (`trayTile`) and centred, by adjusting the
//     viewBox; badges scale with the tile.
//   * `data-px-stroke="N"` elements (the 1 px tile border) get an N device-pixel stroke on pixel centres.
//   * `data-glyph` strokes never get thinner than `glyphMinPx` device pixels at small sizes.
//   * `data-small-X="v"` sets attribute X to v up to `smallMax` px (app icon: bigger cap, simpler details).
//   * `data-fill="P"` (syncing fill level) moves the fill edge to a whole pixel, at least 1 px for P > 0.
import AppKit
import Compression

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[1], isDirectory: true)
let checkMode = args.contains("--check")
let sheetRef: URL? = args.firstIndex(of: "--contact-sheet").map { URL(fileURLWithPath: args[$0 + 1], isDirectory: true) }
let assets = root.appendingPathComponent("windows/app/BeepBar.App/Assets", isDirectory: true)

let traySizes = [16, 20, 24, 32, 40, 48]
let appSizes = [16, 20, 24, 32, 40, 48, 64, 256]
let trayTile: [Int: Int] = [16: 14, 20: 18, 24: 20, 32: 28, 40: 34, 48: 42]
let glyphMinPx: [Int: Double] = [16: 1.0, 20: 1.0, 24: 1.0]
let smallMax = 24

// MARK: - SVG text hinting

func setAttr(_ tag: String, _ name: String, _ value: String) -> String {
    let re = try! NSRegularExpression(pattern: "(?<![\\w-])\(name)=\"[^\"]*\"")
    let range = NSRange(tag.startIndex..., in: tag)
    return re.stringByReplacingMatches(in: tag, range: range, withTemplate: "\(name)=\"\(value)\"")
}
func attr(_ tag: String, _ name: String) -> String? {
    let re = try! NSRegularExpression(pattern: "(?<![\\w-])\(name)=\"([^\"]*)\"")
    guard let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
    return String(tag[Range(m.range(at: 1), in: tag)!])
}
func mapTags(_ svg: String, containing marker: String, _ f: (String) -> String) -> String {
    let re = try! NSRegularExpression(pattern: "<[a-z]+ [^>]*\(marker)[^>]*>")
    var out = svg
    for m in re.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).reversed() {
        let r = Range(m.range, in: out)!
        out.replaceSubrange(r, with: f(String(out[r])))
    }
    return out
}
func g(_ v: Double) -> String { String(format: "%.5g", v) }

/// `scale` is device pixels per master unit; `size` the output edge in pixels.
func applyHints(_ svg0: String, size: Int, scale s: Double, viewBox: (Double, Double, Double)) -> String {
    var svg = svg0
    svg = mapTags(svg, containing: "<svg") { tag in
        var t = setAttr(tag, "width", "\(size)")
        t = setAttr(t, "height", "\(size)")
        return setAttr(t, "viewBox", "\(g(viewBox.0)) \(g(viewBox.1)) \(g(viewBox.2)) \(g(viewBox.2))")
    }
    if size <= smallMax {
        let small = try! NSRegularExpression(pattern: "data-small-([a-z-]+)=\"([^\"]*)\"")
        svg = mapTags(svg, containing: "data-small-") { tag in
            small.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)).reduce(tag) { t, m in
                setAttr(t, String(tag[Range(m.range(at: 1), in: tag)!]), String(tag[Range(m.range(at: 2), in: tag)!]))
            }
        }
    }
    svg = mapTags(svg, containing: "data-px-stroke") { tag in
        let k = Double(attr(tag, "data-px-stroke")!)! / s
        let edge = Double(attr(tag, "data-edge")!)!, side = Double(attr(tag, "data-size")!)!
        let rx = Double(attr(tag, "data-rx")!)!
        var t = setAttr(tag, "x", g(edge + k / 2)); t = setAttr(t, "y", g(edge + k / 2))
        t = setAttr(t, "width", g(side - k)); t = setAttr(t, "height", g(side - k))
        t = setAttr(t, "rx", g(max(rx - k / 2, 0)))
        return setAttr(t, "stroke-width", g(k))
    }
    svg = mapTags(svg, containing: "data-glyph") { tag in
        guard let minPx = glyphMinPx[size], let tr = attr(tag, "transform") else { return tag }
        let gs = Double(tr.components(separatedBy: "scale(")[1].dropLast())!
        let natural = 1.6 * gs * s
        return natural >= minPx ? tag : setAttr(tag, "stroke-width", g(minPx / (gs * s)))
    }
    svg = mapTags(svg, containing: "data-fill") { tag in
        let p = Double(attr(tag, "data-fill")!)!
        let tilePx = 20 * s
        let px = max((p / 100 * tilePx).rounded(), 1), h = px / s
        return setAttr(setAttr(tag, "y", g(22 - h)), "height", g(h))
    }
    return svg
}

func trayMaster(_ name: String) -> String {
    try! String(contentsOf: assets.appendingPathComponent("Tray/\(name).svg"), encoding: .utf8)
}
func hintedTray(_ svg: String, size: Int) -> String {
    let tile = Double(trayTile[size]!), s = tile / 20, m = Double(size - Int(tile)) / 2
    return applyHints(svg, size: size, scale: s, viewBox: (2 - m / s, 2 - m / s, Double(size) / s))
}
func hintedApp(_ svg: String, size: Int) -> String {
    applyHints(svg, size: size, scale: Double(size) / 1024, viewBox: (0, 0, 1024))
}

// MARK: - Raster

struct Raster { let size: Int; var px: [UInt8] }  // premultiplied RGBA, top row first

func render(_ svg: String, size: Int) -> Raster {
    guard let image = NSImage(data: Data(svg.utf8)) else { fatalError("cannot parse SVG") }
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
    gc.imageInterpolation = .high
    NSGraphicsContext.current = gc
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    let buf = UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: size * size * 4)
    return Raster(size: size, px: Array(buf))
}
func cgImage(_ r: Raster) -> CGImage {
    let provider = CGDataProvider(data: Data(r.px) as CFData)!
    return CGImage(width: r.size, height: r.size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: r.size * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
func pngData(_ r: Raster) -> Data {
    NSBitmapImageRep(cgImage: cgImage(r)).representation(using: .png, properties: [:])!
}
/// Centres `inner` on a transparent square canvas.
func padded(_ inner: Raster, canvas: Int) -> Raster {
    var out = Raster(size: canvas, px: [UInt8](repeating: 0, count: canvas * canvas * 4))
    let o = (canvas - inner.size) / 2
    for y in 0..<inner.size {
        let src = y * inner.size * 4, dst = ((y + o) * canvas + o) * 4
        out.px.replaceSubrange(dst..<dst + inner.size * 4, with: inner.px[src..<src + inner.size * 4])
    }
    return out
}

// MARK: - ICO

func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255)] }
func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16((v >> 16) & 0xffff) }

/// Entries below 64 px are 32-bit BMP (BITMAPINFOHEADER + BGRA bottom-up + AND mask), which every Win32
/// icon loader accepts. 64 px and up are PNG, which keeps the 256 px entry small.
func icoEntry(_ r: Raster) -> Data {
    if r.size >= 64 { return pngData(r) }
    let n = r.size
    var d = [UInt8]()
    d += le32(40) + le32(n) + le32(n * 2) + le16(1) + le16(32) + le32(0)
    let maskRow = ((n + 31) / 32) * 4
    d += le32(n * n * 4 + maskRow * n) + le32(0) + le32(0) + le32(0) + le32(0)
    for y in stride(from: n - 1, through: 0, by: -1) {
        for x in 0..<n {
            let i = (y * n + x) * 4
            let a = Int(r.px[i + 3])
            func un(_ c: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, (Int(c) * 255 + a / 2) / a)) }
            d += [un(r.px[i + 2]), un(r.px[i + 1]), un(r.px[i]), UInt8(a)]
        }
    }
    d += [UInt8](repeating: 0, count: maskRow * n)
    return Data(d)
}
func makeICO(_ rasters: [Raster]) -> Data {
    let entries = rasters.map(icoEntry)
    var out = le16(0) + le16(1) + le16(rasters.count)
    var offset = 6 + 16 * rasters.count
    for (r, e) in zip(rasters, entries) {
        out += [UInt8(r.size == 256 ? 0 : r.size), UInt8(r.size == 256 ? 0 : r.size), 0, 0]
        out += le16(1) + le16(32) + le32(e.count) + le32(offset)
        offset += e.count
    }
    var data = Data(out)
    entries.forEach { data.append($0) }
    return data
}
/// Parses an ICO back into premultiplied rasters (used by --check).
func readICO(_ data: Data) -> [Raster] {
    let b = [UInt8](data)
    func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    var out = [Raster]()
    for i in 0..<u16(4) {
        let e = 6 + 16 * i
        let size = b[e] == 0 ? 256 : Int(b[e]), len = u32(e + 8), off = u32(e + 12)
        if b[off] == 0x89 {
            let rep = NSBitmapImageRep(data: Data(b[off..<off + len]))!
            let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: size, height: size))
            out.append(Raster(size: size, px: Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: size * size * 4))))
        } else {
            var r = Raster(size: size, px: [UInt8](repeating: 0, count: size * size * 4))
            let base = off + 40
            for y in 0..<size { for x in 0..<size {
                let s = base + ((size - 1 - y) * size + x) * 4, d = (y * size + x) * 4, a = Int(b[s + 3])
                func pm(_ c: UInt8) -> UInt8 { UInt8((Int(c) * a + 127) / 255) }
                r.px[d] = pm(b[s + 2]); r.px[d + 1] = pm(b[s + 1]); r.px[d + 2] = pm(b[s]); r.px[d + 3] = UInt8(a)
            } }
            out.append(r)
        }
    }
    return out
}
func readPNG(_ data: Data) -> Raster {
    let rep = NSBitmapImageRep(data: data)!, n = rep.pixelsWide
    let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: n, height: n))
    return Raster(size: n, px: Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: n * n * 4)))
}

// MARK: - Output set

enum Payload { case ico([Raster]), png(Raster) }
var outputs = [(path: String, payload: Payload)]()
var cache = [String: Raster]()   // for the contact sheet: "<id>@<size>"

let states = ["idle", "syncing-000", "syncing-004", "syncing-025", "syncing-050", "syncing-075", "syncing-100",
              "needs-choice", "retrying", "offline"]
let themes = ["light", "dark"]
for st in states { for th in themes {
    let master = trayMaster("\(st).\(th)")
    let rs = traySizes.map { sz -> Raster in
        let r = render(hintedTray(master, size: sz), size: sz); cache["\(st).\(th)@\(sz)"] = r; return r
    }
    outputs.append(("Tray/Icons/\(st).\(th).ico", .ico(rs)))
} }

let appMaster = try! String(contentsOf: assets.appendingPathComponent("AppIcon/BeepBar.svg"), encoding: .utf8)
func app(_ size: Int) -> Raster {
    if let c = cache["app@\(size)"] { return c }
    let r = render(hintedApp(appMaster, size: size), size: size); cache["app@\(size)"] = r; return r
}
outputs.append(("AppIcon/BeepBar.ico", .ico(appSizes.map(app))))

// Packaged-app tiles. Square44x44Logo is the taskbar/list icon (full-bleed tile). Square150x150Logo is the
// Start tile: the icon at 88/150 of the tile on a transparent plate, as in the WinAppIcon board.
for (scale, name) in [(100, "100"), (125, "125"), (150, "150"), (200, "200"), (400, "400")] {
    let px44 = 44 * scale / 100, px150 = 150 * scale / 100
    outputs.append(("AppIcon/Tiles/Square44x44Logo.scale-\(name).png", .png(app(px44))))
    let inner = Int((Double(px150) * 88 / 150 / 2).rounded()) * 2
    outputs.append(("AppIcon/Tiles/Square150x150Logo.scale-\(name).png", .png(padded(app(inner), canvas: px150))))
}
for sz in [16, 24, 32, 48, 256] {
    outputs.append(("AppIcon/Tiles/Square44x44Logo.targetsize-\(sz).png", .png(app(sz))))
}
outputs.append(("AppIcon/Tiles/StoreLogo.scale-100.png", .png(app(50))))
outputs.append(("AppIcon/Tiles/StoreLogo.scale-200.png", .png(app(100))))

// MARK: - Write or check

func maxDiff(_ a: Raster, _ b: Raster) -> Int {
    a.size != b.size ? 255 : zip(a.px, b.px).map { abs(Int($0) - Int($1)) }.max() ?? 0
}
var stale = [String]()
for (path, payload) in outputs {
    let url = assets.appendingPathComponent(path)
    if checkMode {
        guard let data = try? Data(contentsOf: url) else { stale.append(path + " (missing)"); continue }
        var ok = true
        switch payload {
        case .ico(let rs):
            let have = readICO(data)
            ok = have.count == rs.count && zip(have, rs).allSatisfy { maxDiff($0, $1) <= 2 }
        case .png(let r): ok = maxDiff(readPNG(data), r) <= 2
        }
        if !ok { stale.append(path) }
    } else {
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch payload {
        case .ico(let rs): try! makeICO(rs).write(to: url, options: .atomic)
        case .png(let r): try! pngData(r).write(to: url, options: .atomic)
        }
        print("wrote", path)
    }
}
if checkMode {
    if stale.isEmpty { print("icons up to date (\(outputs.count) files)") }
    else { print("stale icons, run bash scripts/windows/render-icons.sh:"); stale.forEach { print("  " + $0) }; exit(1) }
}

// MARK: - Contact sheet

if let ref = sheetRef, !checkMode {
    let W = 2540, H = 2780
    let bmp = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: bmp)!
    NSGraphicsContext.current = gc
    gc.cgContext.translateBy(x: 0, y: CGFloat(H))
    gc.cgContext.scaleBy(x: 1, y: -1)
    let flipped = NSGraphicsContext(cgContext: gc.cgContext, flipped: true)
    NSGraphicsContext.current = flipped
    func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }
    func fill(_ r: NSRect, _ c: NSColor) { c.setFill(); r.fill() }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 14, color: NSColor, bold: Bool = false) {
        let f = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color]).draw(at: NSPoint(x: x, y: y))
    }
    func blit(_ r: Raster, x: CGFloat, y: CGFloat, zoom: CGFloat) {
        flipped.imageInterpolation = .none
        NSImage(cgImage: cgImage(r), size: NSSize(width: r.size, height: r.size))
            .draw(in: NSRect(x: x, y: y, width: CGFloat(r.size) * zoom, height: CGFloat(r.size) * zoom),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    func crop(_ img: NSImage, _ src: NSRect, to dst: NSRect) {
        flipped.imageInterpolation = .high
        img.draw(in: dst, from: src, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    let trayRef = NSImage(contentsOf: ref.appendingPathComponent("WinTrayIcons.png"))!
    let appRef = NSImage(contentsOf: ref.appendingPathComponent("WinAppIcon.png"))!
    // NSImage reports points; the PNGs are 2x, so source rects below are in the image's own point units.
    let ptScale = CGFloat(trayRef.representations[0].pixelsWide) / trayRef.size.width
    func src(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, of img: NSImage? = nil) -> NSRect {
        // NSImage source rects have a bottom-left origin; the arguments here are top-left pixel coordinates.
        NSRect(x: x / ptScale, y: (img ?? trayRef).size.height - (y + h) / ptScale, width: w / ptScale, height: h / ptScale)
    }
    fill(NSRect(x: 0, y: 0, width: W, height: H), rgb(0xf4f6fa))
    text("BeepBar Windows icons: generated (bottom of each cell, actual pixels and 4x nearest-neighbour) vs design board (top of each cell, WinTrayIcons.png / WinAppIcon.png at 2x)",
         40, 20, size: 20, color: rgb(0x1a2236), bold: true)
    var y: CGFloat = 70
    let cols: [(String, CGFloat)] = [("idle", 65), ("syncing-050", 559), ("needs-choice", 1053), ("retrying", 1548), ("offline", 2042)]
    let titles = ["Tutto aggiornato / idle", "Sincronizzazione / syncing 50", "Serve una tua scelta / needs-choice", "Nuovo tentativo / retrying", "Senza connessione / offline"]
    for (theme, band, tbk, refY) in [("light", 0xe6edf9, 0xeff4fc, CGFloat(152)), ("dark", 0x16181d, 0x141c30, CGFloat(885))] {
        let bandH: CGFloat = 960
        fill(NSRect(x: 0, y: y, width: CGFloat(W), height: bandH), rgb(band))
        let ink = theme == "light" ? rgb(0x1a2236) : rgb(0xe8ecf4)
        text("Tray icons, \(theme) taskbar", 40, y + 16, size: 22, color: ink, bold: true)
        for (i, (st, rx)) in cols.enumerated() {
            let cx = 40 + CGFloat(i) * 500
            crop(trayRef, src(rx, refY, 452, 408), to: NSRect(x: cx, y: y + 56, width: 452, height: 408))
            text(titles[i], cx, y + 470, size: 13, color: ink)
            let py = y + 496
            fill(NSRect(x: cx, y: py, width: 452, height: 296), rgb(tbk))
            var x = cx + 12
            for sz in traySizes { blit(cache["\(st).\(theme)@\(sz)"]!, x: x, y: py + 12, zoom: 1); x += CGFloat(sz) + 12 }
            var zx = cx + 12
            for sz in [16, 20, 24, 32] {
                blit(cache["\(st).\(theme)@\(sz)"]!, x: zx, y: py + 80, zoom: 4)
                text("\(sz)", zx, py + 80 + CGFloat(sz) * 4 + 4, size: 11, color: ink)
                zx += CGFloat(sz) * 4 + 12
            }
            // 48 px at 2x next to the 4x row would overflow; show it on its own line.
            blit(cache["\(st).\(theme)@40"]!, x: cx + 12, y: py + 80 + 150, zoom: 1)
            blit(cache["\(st).\(theme)@48"]!, x: cx + 60, y: py + 80 + 150, zoom: 1)
            text("\(st).\(theme).ico", cx, y + 796 + 4, size: 12, color: ink)
        }
        // Syncing frames strip.
        text("Syncing frames 0 / 4 / 25 / 50 / 75 / 100 (16 and 24 px actual, 32 px at 3x)", 40, y + 826, size: 13, color: ink)
        fill(NSRect(x: 40, y: y + 846, width: 1300, height: 104), rgb(tbk))
        var fx: CGFloat = 52
        for p in ["000", "004", "025", "050", "075", "100"] {
            blit(cache["syncing-\(p).\(theme)@16"]!, x: fx, y: y + 858, zoom: 1)
            blit(cache["syncing-\(p).\(theme)@24"]!, x: fx, y: y + 882, zoom: 1)
            blit(cache["syncing-\(p).\(theme)@32"]!, x: fx + 36, y: y + 852, zoom: 3)
            text(p, fx, y + 930, size: 11, color: ink)
            fx += 36 + 96 + 24
        }
        y += bandH + 10
    }
    // App icon band.
    fill(NSRect(x: 0, y: y, width: CGFloat(W), height: 700), rgb(0xe6edf9))
    let appInk = rgb(0x1a2236)
    text("App icon (BeepBar.ico: 16, 20, 24, 32, 40, 48, 64, 256) and Start / taskbar tiles", 40, y + 16, size: 22, color: appInk, bold: true)
    crop(appRef, src(60, 170, 1180, 430, of: appRef), to: NSRect(x: 40, y: y + 56, width: 1180, height: 430))
    text("design board (WinAppIcon.png, 2x): 192 / 96 / 48 / 32 / 24 / 16 CSS px", 40, y + 492, size: 13, color: appInk)
    for (k, (bg, label)) in [(0xeff4fc, "light taskbar"), (0x141c30, "dark taskbar")].enumerated() {
        let px = 1260 + CGFloat(k) * 640
        fill(NSRect(x: px, y: y + 56, width: 620, height: 640), rgb(bg))
        let c = k == 0 ? rgb(0x1a2236) : rgb(0xe8ecf4)
        text(label, px + 12, y + 62, size: 13, color: c)
        var x = px + 12
        for sz in [16, 20, 24, 32, 40, 48, 64] { blit(app(sz), x: x, y: y + 90, zoom: 1); x += CGFloat(sz) + 12 }
        blit(app(256), x: px + 12, y: y + 170, zoom: 1)
        let zx = px + 290
        var zy = y + 170
        for sz in [16, 20, 24, 32] {
            blit(app(sz), x: zx, y: zy, zoom: 4)
            text("\(sz)", zx + CGFloat(sz) * 4 + 6, zy, size: 11, color: c)
            zy += CGFloat(sz) * 4 + 16
        }
        blit(app(44), x: px + 12, y: y + 450, zoom: 1)
        blit(padded(app(88), canvas: 150), x: px + 70, y: y + 450 - 53 + 22, zoom: 1)
        text("44 + 150 tile", px + 12, y + 610, size: 11, color: c)
    }
    NSGraphicsContext.restoreGraphicsState()
    try! bmp.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("contact-sheet.png"), options: .atomic)
    print("wrote contact-sheet.png")
}
