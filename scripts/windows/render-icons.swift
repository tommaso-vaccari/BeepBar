// Rasterises the Windows icon masters (SVG) into ICO files and PNG tiles. macOS only: AppKit's own
// SVG renderer, like scripts/release/render-app-icon.swift. Outputs are committed, so Windows builds need no renderer.
//
// Usage: swift scripts/windows/render-icons.swift <repo root> [--check] [--contact-sheet]
//   (no flag)       writes every ICO/PNG next to the masters
//   --check         renders in memory and fails when a committed file differs by more than 2/255 per
//                   channel (pixel comparison, not bytes, so OS PNG encoder changes do not matter)
//   --contact-sheet writes Assets/contact-sheet.png as well: every icon on light and dark taskbars
//
// Pixel hinting. The masters are drawn on a 24-unit tray canvas / 1024-unit app canvas, full-bleed. Before
// rendering, the helper rewrites the SVG text for the target size:
//   * `data-at="N ..."` elements show only at those sizes: the tray cap and badge are drawn per size on
//     that size's pixel grid.
//   * `data-px-stroke="N"` elements (a border) get an N device-pixel stroke on pixel centres.
//   * `data-small-X="v"` sets attribute X to v up to `smallMax` px (app icon: bigger cap, simpler details).
//   * `data-fill="P"` (syncing fill level) moves the edge of the blue part of the cap to a whole pixel.
import AppKit
import Compression

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[1], isDirectory: true)
let checkMode = args.contains("--check")
let sheetMode = args.contains("--contact-sheet")
let assets = root.appendingPathComponent("windows/app/BeepBar.App/Assets", isDirectory: true)

let traySizes = [16, 20, 24, 32, 40, 48]
let appSizes = [16, 20, 24, 32, 40, 48, 64, 256]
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
    svg = mapTags(svg, containing: "data-at=") { tag in
        attr(tag, "data-at")!.split(separator: " ").contains("\(size)") ? tag : setAttr(tag, "opacity", "0")
    }
    svg = mapTags(svg, containing: "data-fill") { tag in
        let p = Double(attr(tag, "data-fill")!)!
        // The cap goes from 4 to 20.25 of the 24 units, whatever the size.
        let top = (min(20.25 - p / 100 * 16.25, 19) * s).rounded() / s
        return setAttr(setAttr(tag, "y", g(top)), "height", g(24 - top))
    }
    return svg
}

func trayMaster(_ name: String) -> String {
    try! String(contentsOf: assets.appendingPathComponent("Tray/\(name).svg"), encoding: .utf8)
}
func hintedTray(_ svg: String, size: Int) -> String {
    applyHints(svg, size: size, scale: Double(size) / 24, viewBox: (0, 0, 24))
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

// Actual pixels on the left, then 16 and 24 px at 4x nearest-neighbour; light taskbar above, dark below.
if sheetMode && !checkMode {
    let rowH = 112, bandH = rowH * (states.count + 1), W = 900, H = bandH * 2
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ctx.interpolationQuality = .none
    for (theme, back, ink, top) in [("light", 0xEE, NSColor.black, H), ("dark", 0x1C, NSColor.white, bandH)] {
        let v = CGFloat(back) / 255
        ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1))
        ctx.fill(CGRect(x: 0, y: top - bandH, width: W, height: bandH))
        for (row, st) in (states + ["app"]).enumerated() {
            let y = top - (row + 1) * rowH + 8
            NSAttributedString(string: st, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
                .draw(at: NSPoint(x: 16, y: y + 40))
            func icon(_ size: Int) -> Raster { st == "app" ? app(size) : cache["\(st).\(theme)@\(size)"]! }
            var x = 140
            func put(_ size: Int, zoom: Int) {
                ctx.draw(cgImage(icon(size)), in: CGRect(x: x, y: y, width: size * zoom, height: size * zoom))
                x += size * zoom + 16
            }
            for size in traySizes { put(size, zoom: 1) }
            put(16, zoom: 4); put(24, zoom: 4); put(32, zoom: 3)
            if st == "app" { put(64, zoom: 1) }
        }
    }
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: assets.appendingPathComponent("contact-sheet.png"), options: .atomic)
    print("wrote contact-sheet.png")
}
