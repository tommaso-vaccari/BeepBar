// Cuts the menu-bar panel out of a harness capture: drops the harness's 24 pt inset (and the wallpaper
// strip around the panel), keeps the panel's glass as drawn over that wallpaper, rounds it to the panel's
// 26 pt radius and adds a soft popover shadow on a transparent background.
// Usage: panel-cutout <in.png> <out.png> [dark]
import AppKit

let a = CommandLine.arguments
guard a.count >= 3, let src = NSImage(contentsOfFile: a[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("usage: panel-cutout <in.png> <out.png> [dark]\n", stderr); exit(2)
}
let dark = a.count > 3 && a[3] == "dark"
let scale = 2.0, inset = 24 * scale, radius = 26 * scale, margin = 64 * scale
let panel = CGRect(x: inset, y: inset, width: Double(src.width) - 2 * inset, height: Double(src.height) - 2 * inset)
guard let cropped = src.cropping(to: panel) else { exit(1) }
let size = CGSize(width: panel.width + 2 * margin, height: panel.height + 2 * margin)
let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let rect = CGRect(x: margin, y: margin, width: panel.width, height: panel.height)
let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 44 * scale, color: NSColor(white: 0, alpha: dark ? 0.55 : 0.22).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor(white: dark ? 0.1 : 0.95, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(path); ctx.clip()
ctx.draw(cropped, in: rect)
// The panel's hairline edge, as the real popover draws it.
ctx.resetClip(); ctx.addPath(path); ctx.setLineWidth(1)
ctx.setStrokeColor(NSColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.10).cgColor); ctx.strokePath()
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
