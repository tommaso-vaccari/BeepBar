import Foundation

/// When "Audio migliorato" may take over a lecture, and with which filter. One rule for the Mac's switch and the
/// Engine's (#918): it was written twice. Each app still makes its own audio and saves its own choice.
public enum EnhancedAudioPolicy {
    /// How far past the lecture's place the filtered audio must reach before the switch, so the new item does not
    /// run out of prepared audio the moment it starts.
    public static let margin: TimeInterval = 3
    /// How many times the switch re-targets a place that moved on before it gives up.
    public static let maximumAttempts = 8

    /// The saved choice if this system offers it, otherwise the first one it offers: `available` is in the order
    /// of preference. Nil with none to offer.
    public static func kind(stored: String?, available: [AudioEnhancementKind]) -> AudioEnhancementKind? {
        stored.flatMap(AudioEnhancementKind.init(rawValue:)).flatMap { available.contains($0) ? $0 : nil } ?? available.first
    }

    /// Whether audio ready from `start` to `end` can take over at `place`. It went on, or elsewhere, while the
    /// pieces were made otherwise. The last piece has no end.
    public static func accepts(start: TimeInterval, end: TimeInterval, place: TimeInterval) -> Bool {
        start <= place && place + margin <= end
    }
}
