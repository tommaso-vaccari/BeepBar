import Testing
@testable import BeepbarCore

struct EnhancedAudioPolicyTests {
    // The order each app passes (#918): the Mac isolates the voice, Windows only levels it (#491).
    @Test(arguments: [
        (nil, AudioEnhancementKind.isolated, AudioEnhancementKind.levelled),
        ("", .isolated, .levelled),
        ("garbage", .isolated, .levelled),
        ("isolated", .isolated, .levelled),
        ("levelled", .levelled, .levelled),
    ])
    func theSavedChoiceWinsOnlyWhereItIsOffered(stored: String?, mac: AudioEnhancementKind, windows: AudioEnhancementKind) {
        #expect(EnhancedAudioPolicy.kind(stored: stored, available: [.isolated, .levelled]) == mac)
        #expect(EnhancedAudioPolicy.kind(stored: stored, available: [.levelled]) == windows)
        #expect(EnhancedAudioPolicy.kind(stored: stored, available: []) == nil)
    }

    @Test(arguments: [
        (10.0, 20.0, 10.0, true),
        (10.0, 20.0, 17.0, true),
        (10.0, 20.0, 17.5, false),
        (10.0, 20.0, 9.5, false),
        (10.0, 20.0, 25.0, false),
        (10.0, Double.infinity, 9_999.0, true),
    ])
    func theSwitchWaitsForAudioThatReachesPastThePlace(start: Double, end: Double, place: Double, accepted: Bool) {
        #expect(EnhancedAudioPolicy.accepts(start: start, end: end, place: place) == accepted)
    }
}
