import BeepbarCore

/// The platform-independent decisions of the enhanced-audio pipeline (`AudioEnhancement`): which
/// segments and fragments a request needs, where their samples lie on the lecture's clock, and
/// what stays on disk. Pure, so each front end runs the same arithmetic around its own I/O,
/// ffmpeg and voice isolation. ffmpeg's argument lists are `AudioEnhancement`'s.
public enum LivePipeline {
    // MARK: Segments

    /// The segments that cover `position` and `position + margin`, in the order to make them, and
    /// the media time they cover. The last segment's span reaches `.infinity`: nothing follows
    /// it, so a position near the end of the lecture is covered by it. Nil with no segments.
    public static func cover(position: Double, margin: Double, durations: [Double]) -> (segments: ClosedRange<Int>, span: ClosedRange<Double>)? {
        guard !durations.isEmpty else { return nil }
        var starts: [Double] = []
        var total = 0.0
        for duration in durations { starts.append(total); total += duration }
        func index(at time: Double) -> Int {
            let clamped = max(0, time)
            return starts.lastIndex { $0 <= clamped } ?? 0
        }
        let first = index(at: position)
        let last = max(first, index(at: position + margin))
        let end = last == durations.count - 1 ? Double.infinity : starts[last] + durations[last]
        return (first...last, starts[first]...end)
    }

    // MARK: Isolated pieces

    /// The neighbours fragment `k`'s isolation is given. A lead-in only when the previous
    /// fragment is here or on its way (a seek doesn't fetch it just for this); a tail when asked
    /// for and a next fragment exists.
    public static func pieceContext(_ k: Int, count: Int, previousFetched: Bool, tailWanted: Bool) -> (lead: Bool, tail: Bool) {
        (k > 0 && previousFetched, tailWanted && k + 1 < count)
    }

    /// The fragments decoded to isolate fragment `k`.
    public static func pieceFragments(_ k: Int, lead: Bool, tail: Bool) -> ClosedRange<Int> {
        (lead ? k - 1 : k)...(tail ? k + 1 : k)
    }

    /// Where one isolation's samples lie on the lecture's clock, at `isolationSampleRate`.
    public struct PieceSamples: Equatable, Sendable {
        /// The first sample of the decoded audio's first fragment.
        public let first: Int
        /// The piece's first sample: where its fragment's audio starts.
        public let start: Int
        /// Where decoding starts: up to `isolationLead` before `start`, never before `first`.
        public let from: Int
        /// The next fragment's first sample; nil without a tail.
        public let next: Int?

        /// Where decoding stops: `isolationTail` past `next`, or the end of the input.
        public var to: Int? { next.map { $0 + AudioEnhancement.isolationTail } }
        /// The piece within the decoded audio: its first sample, and its length (nil: to the end).
        public var offset: Int { start - from }
        public var count: Int? { next.map { $0 - start } }
    }

    /// The samples of one isolation from the fragments' audio starts in seconds. `firstStart` is
    /// the previous fragment's (nil without a lead-in), `nextStart` the next one's (nil without a
    /// tail), `end` where this fragment's audio ends (`AudioEnhancement.audioEnd`). Nil when the
    /// timestamps can't be rendered: out of order or implausibly long.
    public static func pieceSamples(firstStart: Double?, start: Double, nextStart: Double?, end: Double) -> PieceSamples? {
        if let firstStart, !AudioEnhancement.canRenderAudio(from: firstStart, to: start) { return nil }
        guard AudioEnhancement.canRenderAudio(from: start, to: end) else { return nil }
        let first = AudioEnhancement.samplePosition(firstStart ?? start)
        let sample = AudioEnhancement.samplePosition(start)
        let from = max(first, sample - (firstStart != nil ? AudioEnhancement.isolationLead : 0))
        let next = nextStart.map(AudioEnhancement.samplePosition)
        guard next.map({ $0 > sample }) ?? true else { return nil }
        return PieceSamples(first: first, start: sample, from: from, next: next)
    }

    // MARK: Levelling

    /// The samples of the previous and following pieces that join the current one in the clip
    /// the leveler reads: the last `levelLead` of the previous, the first `levelTail` of the
    /// following. Lengths are in samples, nil for a piece that isn't there.
    public static func levellingContext(previous: Int?, following: Int?) -> (previousSkip: Int, before: Int, after: Int) {
        let before = previous.map { min(AudioEnhancement.levelLead, $0) } ?? 0
        let after = following.map { min(AudioEnhancement.levelTail, $0) } ?? 0
        return ((previous ?? 0) - before, before, after)
    }

    // MARK: Retention

    /// What a request for segment `index` keeps: its outputs, and the fragments their
    /// isolations may still be working on (one more ahead, since the last output reads the one
    /// after it). Everything else belongs to a position the student left.
    public static func keptWork(around index: Int) -> (outputs: ClosedRange<Int>, isolations: ClosedRange<Int>) {
        let outputs = AudioEnhancement.keptSegments(around: index)
        return (outputs, outputs.lowerBound...(outputs.upperBound + 1))
    }

    /// The fragments that must not be cancelled or deleted: those `keptWork` covers, the
    /// neighbours each surviving output reads, and each surviving isolation's lead and tail.
    /// Deleting one under a run fails its ffmpeg, which reads as the filter failing.
    public static func keptFragments(around index: Int, outputs: some Sequence<Int>,
                                     isolations: some Sequence<(k: Int, hasLead: Bool, hasTail: Bool)>) -> Set<Int> {
        var kept = Set(keptWork(around: index).isolations)
        for k in outputs { kept.formUnion([k - 1, k + 1]) }
        for isolation in isolations {
            if isolation.hasLead { kept.insert(isolation.k - 1) }
            if isolation.hasTail { kept.insert(isolation.k + 1) }
        }
        return kept
    }
}
