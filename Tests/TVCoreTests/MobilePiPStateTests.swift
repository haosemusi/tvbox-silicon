import Foundation
import Testing
import TVCore

@Suite("Mobile Picture in Picture state")
struct MobilePiPStateTests {
    @Test func automaticBackgroundPiPKeepsPlayerOpenAndReturnsOnAppActive() {
        var state = MobilePiPState()
        state.willStart()
        state.didStart()
        #expect(state.active)
        #expect(!state.startedManually)
        #expect(!state.floating)

        // Switching back to Yingxia via the home bar stops automatic PiP once.
        let first = state.shouldStopOnAppActive()
        #expect(first)
        let second = state.shouldStopOnAppActive()
        #expect(!second)

        state.didStop()
        #expect(!state.active)
        #expect(!state.stopping)
    }

    @Test func automaticPiPReturnButtonAlreadyStoppingDoesNotStopTwice() {
        var state = MobilePiPState()
        state.willStart()
        state.didStart()
        state.willStop()
        let shouldStop = state.shouldStopOnAppActive()
        #expect(!shouldStop)
        state.didStop()
        #expect(!state.active)
    }

    @Test func manualPiPFloatsOverAppAndStaysFloatingOnAppActive() {
        var state = MobilePiPState()
        state.beginManualStart()
        state.willStart()
        state.didStart()
        #expect(state.active)
        #expect(state.startedManually)
        #expect(state.floating)

        // Returning to Yingxia while browsing under manual PiP leaves it floating.
        let shouldStop = state.shouldStopOnAppActive()
        #expect(!shouldStop)

        state.didStop()
        #expect(!state.active)
        #expect(!state.floating)
        #expect(!state.startedManually)
    }

    @Test func failedManualStartClearsManualFlagForLaterAutomaticPiP() {
        var state = MobilePiPState()
        state.beginManualStart()
        state.didFailToStart()
        #expect(!state.startedManually)
        #expect(!state.active)

        state.willStart()
        state.didStart()
        #expect(!state.floating)
        let shouldStop = state.shouldStopOnAppActive()
        #expect(shouldStop)
    }
}

@Suite("Automatic live Picture in Picture")
struct LivePiPStandbyTests {
    @Test func replacingTheItemFallsBackUntilTheNewQualityHasAFrame() {
        let low = NSObject(), high = NSObject()
        let first = ObjectIdentifier(low), second = ObjectIdentifier(high)
        var state = LivePiPStandby.ready(first)
        #expect(!state.usesPlayerLayer)
        state = state.updated(enabled: true, item: second, playing: false)
        #expect(state == .waiting)
        #expect(state.usesPlayerLayer)
        state = state.updated(enabled: true, item: second, playing: true)
        #expect(state == .capturing(second))
        #expect(state.usesPlayerLayer)
        // Another switch before the first grab finishes must supersede it, even without a pause.
        #expect(state.updated(enabled: true, item: first, playing: true) == .capturing(first))
        #expect(state.updated(enabled: true, item: nil, playing: false) == .waiting)
    }

    @Test func oneFramePerItemAndRearmAfterTheWindowCloses() {
        let item = NSObject()
        let id = ObjectIdentifier(item)
        let ready = LivePiPStandby.ready(id)
        #expect(ready.updated(enabled: true, item: id, playing: false) == ready)
        #expect(ready.updated(enabled: true, item: id, playing: true) == ready)
        let idle = ready.updated(enabled: false, item: id, playing: true)
        #expect(idle == .off)
        #expect(!idle.usesPlayerLayer)
        #expect(idle.updated(enabled: true, item: id, playing: true) == .capturing(id))
        #expect(LivePiPStandby.capturing(id).updated(enabled: false, item: id, playing: true) == .off)
    }
}

@Suite("Live Picture in Picture recovery")
struct LivePiPRecoveryTests {
    @Test func aStashedWindowRedrawsOnReturnWithoutReconnectingHealthyVideo() {
        var recovery = LivePiPRecovery()
        #expect(recovery.sample(suspended: false, playing: true, newFrame: true, now: 0) == nil)
        #expect(recovery.sample(suspended: true, playing: true, newFrame: false, now: 1) == nil)
        #expect(recovery.sample(suspended: true, playing: true, newFrame: false, now: 120) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 121) == .redraw)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: true, now: 122) == nil)
    }

    @Test func staleVideoReattachesOnceUntilNewFramesArrive() {
        var recovery = LivePiPRecovery()
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 0) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 2) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 3) == .reattach)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 60) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: true, now: 61) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 62) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 65) == .reattach)
    }

    @Test func pausesDoNotCountAsLostFrames() {
        var recovery = LivePiPRecovery()
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 0) == nil)
        #expect(recovery.sample(suspended: false, playing: false, newFrame: false, now: 20) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: false, now: 60) == nil)
        #expect(recovery.sample(suspended: false, playing: true, newFrame: true, now: 61) == nil)
    }
}

@Suite("Floating window return")
struct FloatingReturnTests {
    private func episode(_ number: Int) -> Channel {
        Channel(name: "Show · Episode \(number)", group: "Line", url: URL(string: "https://example.com/\(number).mp4")!)
    }

    /// Back on the episode it floated with: the player links it to the episode list again (#4519). Before, a watch page
    /// kept the window's links, so the queue moved on without the page.
    @Test func sameEpisodeIsLinkedAgain() {
        #expect(FloatingReturn.decide(reached: episode(97), shown: episode(97), playing: episode(97)) == .relink)
    }

    /// The queue moved the window on to episode 98 while the page still shows 97: the page moves on to 98. Linked to 97,
    /// the queue asked for the episode after 97 and queued 98 again behind itself (AVFoundation -11828, #4519).
    @Test func laterEpisodeIsFollowed() {
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: episode(97)) == .follow)
    }

    /// The window's return button already made 98 the episode playing: the player's own change to it links it.
    @Test func laterEpisodeAlreadyPlayingWaitsForThePlayer() {
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: episode(98)) == .wait)
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: nil) == .wait)
    }
}
