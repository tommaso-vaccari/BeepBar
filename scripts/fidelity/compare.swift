// Fidelity compare: app captures vs the design reference, boards and motions. CoreGraphics/ImageIO/AppKit only.
//
//   compare --root <repo> --run <FidelityReports/run> [--boards A,B] [--motions M] [--threshold 0.10]
//
// Reads  <run>/app/<Board>.png and <run>/reference/<Board>.png (falls back to docs/new-ui/design/boards/<Board>.webp),
//        <run>/app-motion/<M>/<ms>.png and <run>/reference-motion/<M>/<ms>.png,
//        scripts/fidelity/boards-app.json (refCrop/appInset), docs/new-ui/design/canvas.json (titles, sizes).
// Writes <run>/compare/<Board>.{side,overlay,diff}.png, compare/motion-<M>.png, compare/results.json,
//        <run>/report.html and <run>/gaps.md.
import AppKit
import Foundation
import ImageIO

// MARK: - Arguments

var root = ".", run = ".", only: Set<String>?, onlyMotions: Set<String>?, threshold = 0.10
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--root": root = it.next() ?? root
        case "--run": run = it.next() ?? run
        case "--boards": only = Set((it.next() ?? "").split(separator: ",").map(String.init))
        case "--motions": onlyMotions = Set((it.next() ?? "").split(separator: ",").map(String.init))
        case "--threshold": threshold = Double(it.next() ?? "") ?? threshold
        default: fputs("unknown argument \(a)\n", stderr); exit(2)
        }
    }
}
let fm = FileManager.default
let runURL = URL(fileURLWithPath: run), rootURL = URL(fileURLWithPath: root)
let compareDir = runURL.appendingPathComponent("compare")
try? fm.createDirectory(at: compareDir, withIntermediateDirectories: true)

// MARK: - Images

struct Raster {
    var w: Int, h: Int
    var px: [UInt8]   // RGBA premultiplied, row 0 at top
}

func load(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

/// Draws `image`'s `crop` rect (pixels, top-left origin) scaled to w×h into an RGBA buffer.
func raster(_ image: CGImage, crop: CGRect? = nil, to size: (Int, Int)? = nil) -> Raster {
    let rect = crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let w = size?.0 ?? Int(rect.width), h = size?.1 ?? Int(rect.height)
    var px = [UInt8](repeating: 0, count: w * h * 4)
    px.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        // Draw so that `rect` (top-left origin) fills the context: translate/scale the full image.
        let sx = CGFloat(w) / rect.width, sy = CGFloat(h) / rect.height
        let drawRect = CGRect(x: -rect.minX * sx, y: -(CGFloat(image.height) - rect.maxY) * sy,
                              width: CGFloat(image.width) * sx, height: CGFloat(image.height) * sy)
        ctx.draw(image, in: drawRect)
    }
    return Raster(w: w, h: h, px: px)
}

func cgImage(_ r: Raster) -> CGImage {
    var px = r.px
    return px.withUnsafeMutableBytes { buf in
        CGContext(data: buf.baseAddress, width: r.w, height: r.h, bitsPerComponent: 8, bytesPerRow: r.w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
}

func writePNG(_ image: CGImage, _ url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

/// A canvas drawn with AppKit (top-left origin), saved as PNG.
func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return ctx.makeImage()!
}

func drawText(_ ctx: CGContext, _ text: String, at point: CGPoint, size: CGFloat = 22, color: NSColor = .white) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color])
    NSGraphicsContext.restoreGraphicsState()
}

func drawImage(_ ctx: CGContext, _ image: CGImage, in rect: CGRect) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY); ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}

// MARK: - Metadata

func json(_ url: URL) -> [String: Any]? {
    (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
}
let designDir = rootURL.appendingPathComponent("docs/new-ui/design")
let canvasJSON = json(designDir.appendingPathComponent("canvas.json"))
// "boards" (exports up to 15 Dec) or "artboards" (18 Dec export onwards).
let canvasBoards = (canvasJSON?["boards"] as? [String: [String: Any]])
    ?? Dictionary(((canvasJSON?["artboards"] as? [[String: Any]]) ?? []).compactMap { a in (a["file"] as? String).map { ($0, a) } }) { first, _ in first }
let appMap = (json(rootURL.appendingPathComponent("scripts/fidelity/boards-app.json"))?["boards"] as? [String: [String: Any]]) ?? [:]
func title(_ b: String) -> String { (canvasBoards[b + ".dc.html"]?["title"] as? String) ?? b }
func canvasSize(_ b: String) -> (Double, Double) {
    let c = canvasBoards[b + ".dc.html"]
    return ((c?["w"] as? Double) ?? 1440, (c?["h"] as? Double) ?? 900)
}
let manifest: [String: [String: Any]] = {
    guard let data = try? Data(contentsOf: runURL.appendingPathComponent("reference/manifest.json")),
          let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
    return Dictionary(list.compactMap { e in (e["board"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
}()

// MARK: - Board comparison

struct Region { var x: Int, y: Int, w: Int, h: Int, share: Double }
struct Result {
    var board: String, title: String, score: Double, meanDiff: Double, regions: [Region], source: String
    var note: String?
}

func compareBoard(_ board: String, spec: [String: Any]) -> Result? {
    let appURL = runURL.appendingPathComponent("app/\(board).png")
    guard let app = load(appURL) else { return nil }
    // `refBoard`: a board scored against another board's reference (the static Lessons board is dark).
    let refName = (spec["refBoard"] as? String) ?? board
    var refURL = runURL.appendingPathComponent("reference/\(refName).png"), source = "reference"
    if !fm.fileExists(atPath: refURL.path) { refURL = designDir.appendingPathComponent("boards/\(refName).webp"); source = "webp" }
    guard let ref = load(refURL) else { return nil }
    // Board size in points → pixel scale of the reference image.
    let (bw, bh) = manifest[refName].map { (($0["width"] as? Double) ?? 0, ($0["height"] as? Double) ?? 0) }.flatMap { $0.0 > 0 ? $0 : nil } ?? canvasSize(refName)
    var scale = Double(ref.width) / bw
    if source == "webp", abs(Double(ref.height) / scale - bh) > 40 { scale = Double(ref.width) / bw }  // webp panels include the menu bar
    var rect = CGRect(x: 0, y: 0, width: ref.width, height: ref.height)
    if let c = spec["refCrop"] as? [Double], c.count == 4 {
        let hPts = c[3] > 0 ? c[3] : Double(ref.height) / scale - c[1] - 16
        rect = CGRect(x: c[0] * scale, y: c[1] * scale, width: c[2] * scale, height: hPts * scale).intersection(rect)
    }
    var note: String? = spec["note"] as? String
    let w = Int(rect.width), h = Int(rect.height)
    let inset = (spec["appInset"] as? Double) ?? 0
    // The app capture's own pixel scale (points → pixels), to trim the harness padding in points.
    let appScale = Double(app.width) / (Double(w) / scale + 2 * inset)
    let appCrop = CGRect(x: inset * appScale, y: inset * appScale, width: Double(app.width) - 2 * inset * appScale, height: Double(app.height) - 2 * inset * appScale)
    let appAspect = Double(appCrop.width / appCrop.height), refAspect = Double(rect.width / rect.height)
    if abs(appAspect / refAspect - 1) > 0.03 { note = String(format: "aspect differs: app %dx%d (after inset) vs reference crop %dx%d, the app image is stretched to fit", Int(appCrop.width), Int(appCrop.height), Int(rect.width), Int(rect.height)) }
    let a = raster(app, crop: appCrop, to: (w, h)), r = raster(ref, crop: rect, to: (w, h))

    // Pixel diff on colour; pixels the window does not cover (transparent corners) are ignored.
    var mask = [Bool](repeating: false, count: w * h)
    var sum = 0.0, count = 0, differing = 0
    for i in 0..<(w * h) {
        let o = i * 4
        guard a.px[o + 3] > 200 else { continue }
        let d = max(abs(Int(a.px[o]) - Int(r.px[o])), abs(Int(a.px[o + 1]) - Int(r.px[o + 1])), abs(Int(a.px[o + 2]) - Int(r.px[o + 2])))
        sum += Double(d) / 255; count += 1
        if Double(d) / 255 > threshold { mask[i] = true; differing += 1 }
    }
    let score = count > 0 ? Double(differing) / Double(count) : 1
    // Mean luminance of both: a large gap means the wrong appearance (light vs dark) was captured.
    func luma(_ q: Raster) -> Double { var t = 0.0; var n = 0; for i in stride(from: 0, to: q.px.count, by: 16) { t += (0.3 * Double(q.px[i]) + 0.59 * Double(q.px[i + 1]) + 0.11 * Double(q.px[i + 2])) / 255; n += 1 }; return t / Double(max(1, n)) }
    if abs(luma(a) - luma(r)) > 0.2 { note = (note.map { $0 + "; " } ?? "") + String(format: "appearance mismatch? mean luminance app %.2f vs reference %.2f (check --appearance=dark)", luma(a), luma(r)) }
    // Regions: 16-pt cells that are > 12 % different, merged 4-connected into boxes.
    let cell = max(4, Int(16 * scale)), cols = (w + cell - 1) / cell, rows = (h + cell - 1) / cell
    var hot = [Bool](repeating: false, count: cols * rows), weight = [Double](repeating: 0, count: cols * rows)
    for cy in 0..<rows { for cx in 0..<cols {
        var n = 0, m = 0
        for y in (cy * cell)..<min(h, (cy + 1) * cell) { for x in (cx * cell)..<min(w, (cx + 1) * cell) { n += 1; if mask[y * w + x] { m += 1 } } }
        let share = Double(m) / Double(max(1, n)); weight[cy * cols + cx] = share; hot[cy * cols + cx] = share > 0.12
    } }
    var seen = [Bool](repeating: false, count: cols * rows), regions: [Region] = []
    for start in 0..<(cols * rows) where hot[start] && !seen[start] {
        var stack = [start], minX = cols, minY = rows, maxX = 0, maxY = 0, total = 0.0, cells = 0
        seen[start] = true
        while let c = stack.popLast() {
            let cx = c % cols, cy = c / cols
            minX = min(minX, cx); maxX = max(maxX, cx); minY = min(minY, cy); maxY = max(maxY, cy); total += weight[c]; cells += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = cx + dx, ny = cy + dy
                if nx >= 0, ny >= 0, nx < cols, ny < rows, hot[ny * cols + nx], !seen[ny * cols + nx] { seen[ny * cols + nx] = true; stack.append(ny * cols + nx) }
            }
        }
        // Boxes in board points relative to the compared crop's top-left.
        regions.append(Region(x: Int(Double(minX * cell) / scale), y: Int(Double(minY * cell) / scale),
                              w: Int(Double((maxX - minX + 1) * cell) / scale), h: Int(Double((maxY - minY + 1) * cell) / scale), share: total / Double(cells)))
    }
    regions.sort { $0.w * $0.h > $1.w * $1.h }

    // Images: side by side, 50 % overlay, highlighted diff.
    let side = canvas(w * 2 + 12, h + 44) { ctx in
        drawText(ctx, "reference (\(source))", at: CGPoint(x: 8, y: 8)); drawText(ctx, "app", at: CGPoint(x: CGFloat(w) + 20, y: 8))
        drawImage(ctx, cgImage(r), in: CGRect(x: 0, y: 40, width: w, height: h)); drawImage(ctx, cgImage(a), in: CGRect(x: w + 12, y: 40, width: w, height: h))
    }
    writePNG(side, compareDir.appendingPathComponent("\(board).side.png"))
    var mix = r
    for i in 0..<(w * h * 4) { mix.px[i] = UInt8((Int(r.px[i]) + Int(a.px[i])) / 2) }
    writePNG(cgImage(mix), compareDir.appendingPathComponent("\(board).overlay.png"))
    var hi = a
    for i in 0..<(w * h) where mask[i] {
        let o = i * 4
        hi.px[o] = 255; hi.px[o + 1] = UInt8(Int(a.px[o + 1]) / 3); hi.px[o + 2] = UInt8(Int(a.px[o + 2]) / 3); hi.px[o + 3] = 255
    }
    let diffImage = canvas(w, h) { ctx in
        drawImage(ctx, cgImage(hi), in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0, alpha: 1)); ctx.setLineWidth(3)
        for g in regions.prefix(12) { ctx.stroke(CGRect(x: Double(g.x) * scale, y: Double(g.y) * scale, width: Double(g.w) * scale, height: Double(g.h) * scale)) }
    }
    writePNG(diffImage, compareDir.appendingPathComponent("\(board).diff.png"))
    return Result(board: board, title: title(board), score: score, meanDiff: count > 0 ? sum / Double(count) : 1, regions: regions, source: source, note: note)
}

// MARK: - Motion filmstrips

struct MotionResult { var name: String, file: String, note: String }

func frames(_ dir: URL) -> [(ms: Int, url: URL)] {
    ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).compactMap { f in
        f.hasSuffix(".png") ? Int(f.dropLast(4)).map { ($0, dir.appendingPathComponent(f)) } : nil
    }.sorted { $0.0 < $1.0 }
}

let motionMap = json(rootURL.appendingPathComponent("scripts/fidelity/motions-app.json")) ?? [:]

func filmstrip(_ name: String) -> MotionResult? {
    let app = frames(runURL.appendingPathComponent("app-motion/\(name)"))
    let ref = frames(runURL.appendingPathComponent("reference-motion/\(name)"))
    guard !app.isEmpty || !ref.isEmpty else { return nil }
    let end = max(app.last?.ms ?? 0, ref.last?.ms ?? 0)
    let n = 10, thumbW = 360, thumbH = 225
    func nearest(_ list: [(ms: Int, url: URL)], _ t: Int) -> (ms: Int, url: URL)? { list.min { abs($0.ms - t) < abs($1.ms - t) } }
    let image = canvas(n * (thumbW + 6) + 6 + 80, 2 * (thumbH + 34) + 12) { ctx in
        for (row, list) in [("ref", ref), ("app", app)].enumerated().map({ ($0.offset, $0.element.1) }) {
            let y = 6 + row * (thumbH + 34)
            drawText(ctx, row == 0 ? "reference" : "app", at: CGPoint(x: 6, y: CGFloat(y + thumbH / 2)), size: 15)
            for i in 0..<n {
                let t = end * i / max(1, n - 1), x = 80 + i * (thumbW + 6)
                guard let f = nearest(list, t), var img = load(f.url) else { continue }
                // Reference frames are whole boards: cut out the window the app capture shows (board points → pixels).
                if row == 0, let c = (motionMap[name] as? [String: Any])?["crop"] as? [Double], c.count == 4 {
                    let k = Double(img.width) / 1440
                    img = img.cropping(to: CGRect(x: c[0] * k, y: c[1] * k, width: c[2] * k, height: c[3] * k)) ?? img
                }
                drawImage(ctx, img, in: CGRect(x: x, y: y, width: thumbW, height: thumbH))
                drawText(ctx, "\(f.ms) ms", at: CGPoint(x: CGFloat(x), y: CGFloat(y + thumbH + 4)), size: 14)
            }
        }
    }
    let file = "motion-\(name).png"
    writePNG(image, compareDir.appendingPathComponent(file))
    return MotionResult(name: name, file: file, note: "app \(app.count) frames, reference \(ref.count) frames, span \(end) ms")
}

// MARK: - Run

var results: [Result] = []
let boardNames = appMap.keys.sorted().filter { (only?.contains($0) ?? true) }
for b in boardNames { if let spec = appMap[b], spec["flags"] != nil, let r = compareBoard(b, spec: spec) { results.append(r); print(String(format: "%-26@ %6.2f%%  regions %d", b as NSString, r.score * 100, r.regions.count)) } }
results.sort { $0.score > $1.score }

var motions: [MotionResult] = []
let motionDirs = Set(((try? fm.contentsOfDirectory(atPath: runURL.appendingPathComponent("app-motion").path)) ?? [])
    + ((try? fm.contentsOfDirectory(atPath: runURL.appendingPathComponent("reference-motion").path)) ?? []))
for m in motionDirs.sorted() where onlyMotions?.contains(m) ?? true { if let r = filmstrip(m) { motions.append(r); print("motion \(m): \(r.note)") } }

let missing = appMap.filter { $0.value["missing"] != nil && (only?.contains($0.key) ?? true) }.sorted { $0.key < $1.key }

// results.json
let jsonOut: [String: Any] = [
    "threshold": threshold,
    "boards": results.map { ["board": $0.board, "title": $0.title, "score": $0.score, "meanDiff": $0.meanDiff, "source": $0.source, "note": $0.note ?? "",
                             "regions": $0.regions.map { ["x": $0.x, "y": $0.y, "w": $0.w, "h": $0.h, "share": $0.share] }] },
    "motions": motions.map { ["name": $0.name, "file": $0.file, "note": $0.note] },
    "missing": missing.map { ["board": $0.key, "needs": $0.value["missing"] as? String ?? ""] },
]
if let data = try? JSONSerialization.data(withJSONObject: jsonOut, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: compareDir.appendingPathComponent("results.json")) }

// report.html
func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
var html = "<!doctype html><meta charset=utf-8><title>Fidelity report</title><style>body{font:14px -apple-system;margin:24px;background:#1b1b1d;color:#eee}img{max-width:100%;border:1px solid #444}.b{margin:0 0 40px}h2{margin:0}.s{color:#ffb84d}table{border-collapse:collapse}td{padding:2px 10px;border-bottom:1px solid #333}.row{display:flex;gap:12px}.row div{flex:1}a{color:#7ab8ff}</style>"
html += "<h1>Fidelity report</h1><p>\(results.count) boards compared (diff threshold \(threshold)), worst first. Source <code>reference</code> = prototype render, <code>webp</code> = static board fallback.</p><ol>"
for r in results { html += "<li><a href=#\(r.board)>\(r.board)</a> \(String(format: "%.2f%%", r.score * 100)) · \(esc(r.title))</li>" }
html += "</ol>"
for r in results {
    html += "<div class=b id=\(r.board)><h2>\(r.board) <span class=s>\(String(format: "%.2f%% differing, mean %.3f", r.score * 100, r.meanDiff))</span></h2><p>\(esc(r.title)) · source \(r.source)\(r.note.map { " · <b>\(esc($0))</b>" } ?? "")</p>"
    html += "<div class=row><div><img src=\"\(r.board).side.png\"></div></div><div class=row><div><img src=\"\(r.board).overlay.png\"><br>50% overlay</div><div><img src=\"\(r.board).diff.png\"><br>diff (red) and regions</div></div>"
    html += "<table>" + r.regions.prefix(10).map { "<tr><td>x \($0.x) y \($0.y)</td><td>\($0.w)×\($0.h) pt</td><td>\(Int($0.share * 100))% differing</td></tr>" }.joined() + "</table></div>"
}
if !motions.isEmpty { html += "<h1>Motion</h1>" + motions.map { "<div class=b><h2>\(esc($0.name))</h2><p>\(esc($0.note))</p><img src=\"\($0.file)\"></div>" }.joined() }
if !missing.isEmpty { html += "<h1>Not reachable yet</h1><table>" + missing.map { "<tr><td>\($0.key)</td><td>\(esc($0.value["missing"] as? String ?? ""))</td></tr>" }.joined() + "</table>" }
// report.html lives in the run dir, so its images point into compare/.
html = html.replacingOccurrences(of: "src=\"", with: "src=\"compare/")
try? html.write(to: runURL.appendingPathComponent("report.html"), atomically: true, encoding: .utf8)

// gaps.md
var md = "# Fidelity gaps (mechanical backlog)\n\nGenerated by `scripts/fidelity/compare`. Score = share of pixels whose largest channel differs by more than \(threshold). Boxes are in board points, relative to the compared crop's top-left. A human or agent turns these into the semantic gap list.\n\n"
md += "| Board | Score | Source |\n|---|---|---|\n" + results.map { "| \($0.board) | \(String(format: "%.2f%%", $0.score * 100)) | \($0.source) |" }.joined(separator: "\n") + "\n"
for r in results {
    md += "\n## \(r.board) — \(String(format: "%.2f%%", r.score * 100))\n\(r.title)\n"
    if let n = r.note { md += "\n> \(n)\n" }
    md += r.regions.prefix(12).map { "- x \($0.x), y \($0.y), \($0.w)×\($0.h) pt (\(Int($0.share * 100))% differing)" }.joined(separator: "\n") + "\n"
}
if !missing.isEmpty { md += "\n## Not reachable in the app yet\n" + missing.map { "- \($0.key): \($0.value["missing"] as? String ?? "")" }.joined(separator: "\n") + "\n" }
try? md.write(to: runURL.appendingPathComponent("gaps.md"), atomically: true, encoding: .utf8)
print("report: \(runURL.appendingPathComponent("report.html").path)")
