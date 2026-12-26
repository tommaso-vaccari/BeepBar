// Renders docs/new-ui/design/icons/app-icon-{default,dark,tinted}.svg into every PNG listed in
// App/Assets.xcassets/AppIcon.appiconset/Contents.json, choosing the variant from each entry's
// `appearances` (none = default, luminosity dark = dark, tinted = tinted).
// Uses AppKit's own SVG support, so the PNGs keep their transparent corners (Quick Look
// thumbnails paint a white backdrop, and a headless WKWebView never finished loading).
// Usage: swift scripts/release/render-app-icon.swift <repo root>
import AppKit

struct Catalog: Decodable {
    struct Entry: Decodable {
        struct Appearance: Decodable { let appearance: String; let value: String }
        let filename: String?
        let size: String
        let scale: String
        let appearances: [Appearance]?
    }
    let images: [Entry]
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let set = root.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset")
let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: set.appendingPathComponent("Contents.json")))

for entry in catalog.images {
    guard let filename = entry.filename else { continue }
    let variant = entry.appearances?.first { $0.value == "dark" || $0.value == "tinted" }?.value ?? "default"
    let svg = root.appendingPathComponent("docs/new-ui/design/icons/app-icon-\(variant).svg")
    guard let image = NSImage(contentsOf: svg) else { fatalError("cannot load \(svg.path)") }
    let points = Double(entry.size.split(separator: "x")[0])!
    let pixels = Int(points * Double(entry.scale.dropLast())!)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(filename), options: .atomic)
    print(filename, variant, pixels)
}
