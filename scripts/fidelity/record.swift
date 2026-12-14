// Records one window at up to 60 fps with ScreenCaptureKit into <outDir>/<ms>.png (ms since the first frame).
// Usage: record <windowID> <durationSeconds> <outDir> [fps]
import AppKit
import CoreImage
import ScreenCaptureKit

let a = CommandLine.arguments
guard a.count >= 4, let wid = UInt32(a[1]), let duration = Double(a[2]) else { fputs("usage: record <windowID> <seconds> <outDir> [fps]\n", stderr); exit(2) }
let outDir = URL(fileURLWithPath: a[3]); let fps = Int(a.count > 4 ? a[4] : "60") ?? 60
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

final class Sink: NSObject, SCStreamOutput {
    var start: CMTime?
    var frames: [(Int, CGImage)] = []
    let context = CIContext()
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(buffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(buffer)
        if start == nil { start = t }
        let ms = Int((t - start!).seconds * 1000)
        let image = CIImage(cvPixelBuffer: pixels)
        if let cg = context.createCGImage(image, from: image.extent) { frames.append((ms, cg)) }
    }
}

_ = NSApplication.shared  // initialises CoreGraphics services for a command-line tool
let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == wid }) else { fputs("window \(wid) not found (Screen Recording permission?)\n", stderr); exit(3) }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        config.width = Int(window.frame.width * scale); config.height = Int(window.frame.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.showsCursor = false; config.capturesAudio = false; config.queueDepth = 8
        config.shouldBeOpaque = false
        let sink = Sink()
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
        print("t0 \(Date().timeIntervalSince1970)"); fflush(stdout)
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(duration))
        try await stream.stopCapture()
        for (ms, image) in sink.frames {
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent("\(ms).png"))
        }
        print("frames \(sink.frames.count)")
    } catch { fputs("record failed: \(error)\n", stderr); exit(4) }
    sem.signal()
}
sem.wait()
