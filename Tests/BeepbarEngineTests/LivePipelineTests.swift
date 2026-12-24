import BeepbarCore
@testable import BeepbarEngine
import Testing

struct LivePipelineTests {
    private static let rate = AudioEnhancement.isolationSampleRate

    /// The segments a start position needs, and the span they cover: the last one is open-ended.
    @Test func aPositionIsCoveredByItsSegments() throws {
        let durations = [30.0, 30, 30, 12.5]
        let middle = try #require(LivePipeline.cover(position: 45, margin: 20, durations: durations))
        #expect(middle.segments == 1...2)
        #expect(middle.span == 30.0...90.0)
        let boundary = try #require(LivePipeline.cover(position: 30, margin: 0, durations: durations))
        #expect(boundary.segments == 1...1)
        let before = try #require(LivePipeline.cover(position: -5, margin: 1, durations: durations))
        #expect(before.segments == 0...0)
        let end = try #require(LivePipeline.cover(position: 500, margin: 10, durations: durations))
        #expect(end.segments == 3...3)
        #expect(end.span == 90.0...Double.infinity)
        #expect(LivePipeline.cover(position: 0, margin: 1, durations: []) == nil)
    }

    /// A lead-in only from a fragment already fetched, a tail only when a next fragment exists.
    @Test func anIsolationTakesOnlyTheNeighboursItCan() {
        func context(_ k: Int, fetched: Bool, tail: Bool) -> [Bool] {
            let context = LivePipeline.pieceContext(k, count: 3, previousFetched: fetched, tailWanted: tail)
            return [context.lead, context.tail]
        }
        #expect(context(0, fetched: true, tail: true) == [false, true])
        #expect(context(1, fetched: false, tail: false) == [false, false])
        #expect(context(2, fetched: true, tail: true) == [true, false])
        #expect(LivePipeline.pieceFragments(4, lead: true, tail: true) == 3...5)
        #expect(LivePipeline.pieceFragments(4, lead: false, tail: false) == 4...4)
    }

    /// The decoded range: 4 s of lead-in, 0.5 s past the next start, the piece exactly between
    /// its own start and the next one's.
    @Test func aPieceIsPlacedOnTheLecturesClock() throws {
        let full = try #require(LivePipeline.pieceSamples(firstStart: 0, start: 30, nextStart: 60, end: 60))
        #expect(full == .init(first: 0, start: 30 * Self.rate, from: 26 * Self.rate, next: 60 * Self.rate))
        #expect(full.to == 60 * Self.rate + Self.rate / 2)
        #expect(full.offset == 4 * Self.rate)
        #expect(full.count == 30 * Self.rate)
        let short = try #require(LivePipeline.pieceSamples(firstStart: 28, start: 30, nextStart: nil, end: 60))
        #expect(short.from == 28 * Self.rate, "never before the decoded audio")
        #expect(short.to == nil && short.count == nil)
        let alone = try #require(LivePipeline.pieceSamples(firstStart: nil, start: 30, nextStart: nil, end: 60))
        #expect(alone.from == alone.start && alone.first == alone.start && alone.offset == 0)
    }

    /// Timestamps out of order or implausibly long give nothing rather than a wrong trim.
    @Test func badTimestampsGiveNoPiece() {
        #expect(LivePipeline.pieceSamples(firstStart: 40, start: 30, nextStart: nil, end: 60) == nil)
        #expect(LivePipeline.pieceSamples(firstStart: nil, start: 60, nextStart: nil, end: 60) == nil)
        #expect(LivePipeline.pieceSamples(firstStart: nil, start: 0, nextStart: nil, end: 400) == nil)
        #expect(LivePipeline.pieceSamples(firstStart: nil, start: 30, nextStart: 30, end: 60) == nil)
    }

    @Test func theLevellingClipTakesBoundedContext() {
        let long = 30 * Self.rate
        let both = LivePipeline.levellingContext(previous: long, following: long)
        #expect(both.before == AudioEnhancement.levelLead && both.after == AudioEnhancement.levelTail)
        #expect(both.previousSkip == long - AudioEnhancement.levelLead)
        let short = LivePipeline.levellingContext(previous: 100, following: 200)
        #expect([short.previousSkip, short.before, short.after] == [0, 100, 200])
        let none = LivePipeline.levellingContext(previous: nil, following: nil)
        #expect([none.previousSkip, none.before, none.after] == [0, 0, 0])
    }

    /// A seek keeps what the surviving work still reads, and nothing else.
    @Test func aSeekKeepsWhatSurvivingWorkReads() {
        #expect(LivePipeline.keptWork(around: 10).outputs == 8...12)
        #expect(LivePipeline.keptWork(around: 10).isolations == 8...13)
        let kept = LivePipeline.keptFragments(around: 10, outputs: [8], isolations: [(k: 13, hasLead: false, hasTail: true)])
        #expect(kept == Set(7...14))
        let nothing: [(k: Int, hasLead: Bool, hasTail: Bool)] = []
        #expect(LivePipeline.keptFragments(around: 10, outputs: [Int](), isolations: nothing) == Set(8...13))
    }
}
