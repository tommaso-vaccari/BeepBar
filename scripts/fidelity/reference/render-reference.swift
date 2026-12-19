import AppKit
import WebKit

struct HarnessError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
func json(_ value: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]), as: UTF8.self)
}
func boardDefaults(_ file: URL) throws -> [String: Any]? {
    let html = try String(contentsOf: file, encoding: .utf8)
    guard let start = html.range(of: "data-props='"), let end = html[start.upperBound...].range(of: "'") else { return nil }
    let raw = String(html[start.upperBound..<end.lowerBound]).replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    guard let spec = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: [String: Any]] else { return nil }
    return spec.compactMapValues { $0["default"] }
}

func readJSON(_ url: URL) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: url)) }
func writeJSON(_ value: Any, _ url: URL) throws {
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]).write(to: url, options: .atomic)
}

@MainActor final class Renderer: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let window: NSWindow
    var navigation: ((Result<Void, Error>) -> Void)?
    init(width: Int, height: Int, dark: Bool) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        web.navigationDelegate = self
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // WebKit needs a window for accelerated compositing, but no app state is used.
        window.setFrameOrigin(NSPoint(x: 0, y: 0))
        window.orderBack(nil)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { self.navigation?(.success(())); self.navigation = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(HarnessError("WebKit content process terminated")) }
    func fail(_ error: Error) { navigation?(.failure(error)); navigation = nil }
    // A hidden/occluded web view can stop delivering frames; fail the item and
    // keep the report useful rather than waiting indefinitely for WebKit.
    func bounded<T>(_ label: String, start: (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            var completed = false
            let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in
                guard !completed else { return }; completed = true
                continuation.resume(throwing: HarnessError("Timed out waiting for \(label) (30 seconds)"))
            }
            start { result in
                guard !completed else { return }; completed = true
                timer.invalidate(); continuation.resume(with: result)
            }
        }
    }
    func load(_ html: String, base: URL) async throws {
        try await bounded("navigation") { completion in
            navigation = completion
            web.loadHTMLString(html, baseURL: base)
        }
    }
    func js(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        do {
            return try await bounded("JavaScript/layout (\(body.prefix(40)))") { completion in
                web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in completion(result) } // callback runs on the main actor
            }
        } catch let error as HarnessError { throw error }
        catch { throw HarnessError("JavaScript `\(body.prefix(60))` failed: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)") }
    }
    func snapshot(to url: URL, scale: Int, rect: CGRect? = nil) async throws {
        let cfg = WKSnapshotConfiguration()
        let requested = rect ?? web.bounds
        // WKSnapshotConfiguration measures points; NSImage backs them with the
        // window's display scale. Normalize that factor instead of resampling.
        let factor = Double(scale)
        let x = floor(requested.minX * factor) / factor
        let y = floor(requested.minY * factor) / factor
        cfg.rect = CGRect(x: x, y: y, width: ceil(requested.maxX * factor) / factor - x,
                          height: ceil(requested.maxY * factor) / factor - y)
        cfg.snapshotWidth = NSNumber(value: cfg.rect.width * factor / window.backingScaleFactor)
        cfg.afterScreenUpdates = true
        let image: NSImage = try await bounded("snapshot") { completion in
            web.takeSnapshot(with: cfg) { image, error in
                if let error = error { completion(.failure(error)) }
                else if let image = image { completion(.success(image)) }
                else { completion(.failure(HarnessError("WebKit returned no snapshot"))) }
            }
        }
        let width = Int((cfg.rect.width * factor).rounded())
        let height = Int((cfg.rect.height * factor).rounded())
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw HarnessError("Snapshot has no pixel representation")
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard bitmap.pixelsWide == width, bitmap.pixelsHigh == height else {
            throw HarnessError("WebKit snapshot dimensions \(bitmap.pixelsWide)×\(bitmap.pixelsHigh), expected \(width)×\(height)")
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw HarnessError("PNG encoding failed") }
        try png.write(to: url, options: .atomic)
    }
    func close() { web.stopLoading(); web.navigationDelegate = nil; window.close() }
}

@MainActor func run() async throws -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    var root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var out: URL?, selection: Set<String>?, motionSelection: Set<String>?, scale = 2, motionMode = false
    var boxes = false, elementsFile: URL?
    while !args.isEmpty {
        let arg = args.removeFirst()
        if arg == "--motion" { motionMode = true; continue }
        if arg == "--boxes" { boxes = true; continue }
        if arg == "--help" {
            print("Usage: render-reference.sh [--boards A,B] [--out RUN_DIR] [--scale 1|2] [--boxes [--elements FILE]]\n       render-motion.sh [--motions A,B] [--out RUN_DIR] [--scale 1|2]")
            return 0
        }
        guard !args.isEmpty else { throw HarnessError("Missing value for \(arg)") }
        let value = args.removeFirst()
        switch arg {
        case "--root": root = URL(fileURLWithPath: value)
        case "--out": out = URL(fileURLWithPath: value)
        case "--elements": elementsFile = URL(fileURLWithPath: value)
        case "--boards": selection = Set(value.split(separator: ",").map { String($0).replacingOccurrences(of: ".dc.html", with: "") })
        case "--motions": motionSelection = Set(value.split(separator: ",").map(String.init))
        case "--scale": guard let n = Int(value), [1,2].contains(n) else { throw HarnessError("Scale must be 1 or 2") }; scale = n
        default: throw HarnessError("Unknown option \(arg)")
        }
    }
    let formatter = ISO8601DateFormatter()
    let output = out ?? root.appendingPathComponent("FidelityReports/" + formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-"))
    let fm = FileManager.default, design = root.appendingPathComponent("docs/new-ui/design")
    let designReferences = ProcessInfo.processInfo.environment["BEEPBAR_DESIGN_DIR"].map { URL(fileURLWithPath: $0) }
        ?? root.appendingPathComponent(".design/docs/new-ui/design")
    let harness = root.appendingPathComponent("scripts/fidelity")
    let canvas = try readJSON(design.appendingPathComponent("canvas.json")) as! [String: Any]
    // Exports up to 15 Dec keyed boards by file under "boards"; the 18 Dec export lists them under "artboards".
    let boards = canvas["boards"] as? [String: [String: Any]]
        ?? Dictionary((canvas["artboards"] as? [[String: Any]] ?? []).compactMap { a in (a["file"] as? String).map { ($0, a) } }) { first, _ in first }
    let catalog = try readJSON(design.appendingPathComponent("boards.json")) as! [String: Any]
    let defaults = catalog["prototypeDefaults"] as! [String: Any]
    let catalogBoards = catalog["boards"] as! [[String: Any]]
    var mappings = Dictionary(uniqueKeysWithValues: catalogBoards.map { ($0["board"] as! String, $0["props"] as? [String: Any] ?? [:]) })
    let additional = try readJSON(harness.appendingPathComponent("reference/states.json")) as! [String: [String: Any]]
    mappings.merge(additional) { _, new in new }
    let runtime = try String(contentsOf: harness.appendingPathComponent("reference/runtime.js"), encoding: .utf8)
    let css = try String(contentsOf: design.appendingPathComponent("app.css"), encoding: .utf8)
    // --boxes: also write <Board>.boxes.json (element geometry for the Windows parity check). Off by default, so the
    // normal output is unchanged. The measured elements come from scripts/windows/parity-elements.json.
    var elementSpecs = [[String: Any]]()
    if boxes {
        let file = elementsFile ?? root.appendingPathComponent("scripts/windows/parity-elements.json")
        elementSpecs = try readJSON(file) as? [[String: Any]] ?? { throw HarnessError("\(file.path) must be a JSON array") }()
    }
    var warnings = [String]()
    if css.contains("/_blob/") { warnings.append("app.css references /_blob/ course artwork absent from the export; artwork cannot be reconstructed offline.") }
    let destination = output.appendingPathComponent(motionMode ? "reference-motion" : "reference")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    var manifest = [[String: Any]](), failures = [[String: String]](), completed = [String](), motionSummary = [[String: Any]]()
    let motions = try readJSON(harness.appendingPathComponent("motions.json")) as! [String: [String: Any]]
    let names = motionMode ? motions.keys.sorted().filter { motionSelection == nil || motionSelection!.contains($0) } : boards.keys.sorted().map { $0.replacingOccurrences(of: ".dc.html", with: "") }.filter { selection == nil || selection!.contains($0) }
    let requested = motionMode ? motionSelection : selection
    for missing in (requested ?? []).subtracting(Set(names)).sorted() { failures.append(["name": missing, "error": "Unknown selection"] ) }
    var engineUnavailable = false
    for (index, name) in names.enumerated() {
        print("[\(index + 1)/\(names.count)] \(name)"); fflush(stdout)
        do {
            guard name.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
                throw HarnessError("Unsafe output name \(name)")
            }
            // A failed retry must never leave a previous successful image behind.
            let itemOutput = destination.appendingPathComponent(motionMode ? name : name + ".png")
            if fm.fileExists(atPath: itemOutput.path) { try fm.removeItem(at: itemOutput) }
            if !motionMode { try? fm.removeItem(at: destination.appendingPathComponent(name + ".boxes.json")) }
            let motion = motionMode ? motions[name]! : [:]
            let boardName = motionMode ? motion["board"] as! String : name
            guard let board = boards[boardName + ".dc.html"] else { throw HarnessError("Unknown board \(boardName)") }
            // Standalone boards live on the `design` branch (too large for the code history); check it out
            // at `.design` (or point BEEPBAR_DESIGN_DIR at its docs/new-ui/design). Files on dev win.
            let standalone = [design, designReferences].map { $0.appendingPathComponent(boardName + ".dc.html") }
                .first { fm.fileExists(atPath: $0.path) } ?? design.appendingPathComponent(boardName + ".dc.html")
            let isStandalone = boardName != "Prototipo" && fm.fileExists(atPath: standalone.path)
            guard isStandalone || mappings[boardName] != nil else { throw HarnessError("Source/state absent from export (no substitute rendered; is origin/design checked out at .design?)") }
            var props = defaults
            // A standalone board of a newer export carries its own state as the defaults of its data-props;
            // the Mac prototype's defaults from boards.json must not leak into it (Windows boards).
            if isStandalone, let own = try boardDefaults(standalone) { props = own }
            props.merge(mappings[boardName] ?? [:]) { _, new in new }
            if let overrides = motion["props"] as? [String: Any] { props.merge(overrides) { _, new in new } }
            let width = board["w"] as! Int, height = board["h"] as! Int
            let dark = props["dark"] as? Bool ?? false
            guard !engineUnavailable else { throw HarnessError("WebKit unavailable after an earlier content process termination") }
            let renderer = Renderer(width: width, height: height, dark: dark)
            defer { renderer.close() }
            var html = try String(contentsOf: isStandalone ? standalone : design.appendingPathComponent("Prototipo.dc.html"), encoding: .utf8)
            // Inline everything available. CSP guarantees that rendering never fetches a network resource.
            html = html.replacingOccurrences(of: "<script src=\"./support.js\"></script>", with: "")
            var captureCSS = css.replacingOccurrences(of: ":hover", with: ":is(:hover,.fid-hover)").replacingOccurrences(of: ":active", with: ":is(:active,.fid-active)")
            captureCSS = captureCSS.replacingOccurrences(of: #"@media\s*\(prefers-reduced-motion:\s*no-preference\)"#, with: "@media all", options: .regularExpression)
            captureCSS = captureCSS.replacingOccurrences(of: #"@media\s*\(prefers-reduced-motion:\s*reduce\)"#, with: "@media not all", options: .regularExpression)
            html = html.replacingOccurrences(of: "<link rel=\"stylesheet\" href=\"./app.css\">", with: "<style>\(captureCSS)</style>")
            // Newer exports: Windows boards link win.css and load the editor runtime from _runtime/; runtime.js replaces it.
            for script in ["react.js", "react-dom.js", "support.js"] { html = html.replacingOccurrences(of: "<script src=\"./_runtime/\(script)\"></script>", with: "") }
            if html.contains("href=\"./win.css\"") {
                var winCSS = try String(contentsOf: design.appendingPathComponent("win.css"), encoding: .utf8)
                winCSS = winCSS.replacingOccurrences(of: ":hover", with: ":is(:hover,.fid-hover)").replacingOccurrences(of: ":active", with: ":is(:active,.fid-active)")
                html = html.replacingOccurrences(of: "<link rel=\"stylesheet\" href=\"./win.css\">", with: "<style>\(winCSS)</style>")
            }
            html = html.replacingOccurrences(of: "<head>", with: "<head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src file: data:; font-src file: data:;\">")
            html = html.replacingOccurrences(of: "</body>", with: "<script>window.fidelitySize = {width:\(width),height:\(height)};\n\(runtime)\nfidelity.mount(\(try json(props)));</script></body>")
            try await renderer.load(html, base: design)
            _ = try await renderer.js("await fidelity.settle();")
            if !motionMode {
                _ = try await renderer.js("fidelity.freeze();")
                try await renderer.snapshot(to: destination.appendingPathComponent(name + ".png"), scale: scale)
                if boxes, let text = try await renderer.js("return fidelity.boxes(specs, board);", arguments: ["specs": elementSpecs, "board": name]) as? String {
                    try Data(text.utf8).write(to: destination.appendingPathComponent(name + ".boxes.json"), options: .atomic)
                }
                manifest.append(["board": name, "title": board["title"] ?? name, "width": width, "height": height, "scale": scale, "dark": dark])
            } else {
                let folder = destination.appendingPathComponent(name)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                _ = try await renderer.js("fidelity.begin(trigger);", arguments: ["trigger": motion["trigger"] as! String])
                var crop: CGRect?
                if let selector = motion["selector"] as? String,
                   let r = try await renderer.js("return fidelity.rect(selector);", arguments: ["selector": selector]) as? [String: Double] {
                    // Fixed crop throughout the motion, in CSS pixels. Include movement/shadows in the data file's padding.
                    let pad = motion["padding"] as? Double ?? 20
                    let proposed = CGRect(x: r["x"]! - pad, y: r["y"]! - pad, width: r["width"]! + 2 * pad, height: r["height"]! + 2 * pad).intersection(renderer.web.bounds)
                    guard !proposed.isNull, !proposed.isEmpty else { throw HarnessError("Crop does not intersect the board") }
                    // Whole CSS pixels: fractional crops make WebKit round the snapshot size differently from us.
                    let x = floor(proposed.minX), y = floor(proposed.minY)
                    crop = CGRect(x: x, y: y, width: ceil(proposed.maxX) - x, height: ceil(proposed.maxY) - y)
                }
                let duration = motion["duration"] as! Double
                guard duration > 0 && duration <= 30000 else { throw HarnessError("Motion duration must be in (0, 30000] ms") }
                let steps = Int(ceil(duration * 60 / 1000))
                for frame in 0...steps {
                    let ms = min(Double(frame) * 1000 / 60, duration)
                    _ = try await renderer.js("fidelity.seek(ms);", arguments: ["ms": ms])
                    let filename = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), ms) + ".png"
                    try await renderer.snapshot(to: folder.appendingPathComponent(filename), scale: scale, rect: crop)
                }
                let timing = try await renderer.js("return fidelity.timing();") as? [[String: Any]] ?? []
                guard !timing.isEmpty else { throw HarnessError("Trigger produced no Web Animations; inspect selector/state") }
                let timingFile: [String: Any] = ["motion": name, "board": boardName, "fps": 60, "duration": duration, "scale": scale,
                    "crop": crop.map { ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height] } as Any? ?? NSNull(),
                    "animations": timing, "frames": steps + 1]
                try writeJSON(timingFile, folder.appendingPathComponent("timing.json"))
                motionSummary.append(["motion": name, "frames": steps + 1, "animations": timing.count])
            }
            completed.append(name)
            print("OK \(name)")
        } catch {
            let message = String(describing: error)
            if message == "WebKit content process terminated" { engineUnavailable = true }
            // No exported source for this board: fall back to the static capture, converted to PNG so the
            // compare side has a single path. Flagged with "source": "static-webp" in the manifest.
            if !motionMode, message.hasPrefix("Source/state absent"),
               let image = NSImage(contentsOf: design.appendingPathComponent("boards/\(name).webp")),
               let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]),
               let b = boards[name + ".dc.html"] {
                try? png.write(to: destination.appendingPathComponent(name + ".png"), options: .atomic)
                manifest.append(["board": name, "title": b["title"] ?? name, "width": b["w"] as? Int ?? 0, "height": b["h"] as? Int ?? 0,
                                 "scale": cg.width / max(1, b["w"] as? Int ?? 1), "dark": name.hasSuffix("Dark"), "source": "static-webp"])
                completed.append(name); print("FALLBACK \(name): static webp converted to PNG"); continue
            }
            failures.append(["name": name, "error": message]); print("FAIL \(name): \(error)")
        }
    }
    if !motionMode { try writeJSON(manifest, destination.appendingPathComponent("manifest.json")) }
    let report: [String: Any] = ["completed": completed, "failures": failures, "warnings": warnings, "scale": scale, "motions": motionSummary,
        "engine": "WKWebView", "os": ProcessInfo.processInfo.operatingSystemVersionString]
    try writeJSON(report, output.appendingPathComponent(motionMode ? "reference-motion-report.json" : "reference-report.json"))
    print("\(completed.count) rendered; \(failures.count) failures. Output: \(output.path)")
    for warning in warnings { print("WARNING: \(warning)") }
    return failures.isEmpty ? 0 : 1
}

@main struct Main {
    @MainActor static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { let status = try await run(); fflush(stdout); exit(status) }
            catch { fputs("reference-renderer: \(error)\n", stderr); exit(1) }
        }
        app.run()
    }
}
