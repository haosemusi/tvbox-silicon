import Foundation

/// Tracks whether iOS Picture in Picture was started by the viewer inside the app or automatically by iOS on leaving
/// the app.
///
/// Manual PiP dismisses the player screen so the viewer can browse Yingxia under the floating window, remembering
/// whether the player was in landscape so returning restores it (#2483). Automatic PiP keeps the player screen open in
/// its orientation and returns straight into it when the viewer switches back to Yingxia via the home bar (#2441) or
/// taps the PiP window's return button (#2483).
public struct MobilePiPState: Sendable, Equatable {
    public private(set) var active = false
    /// True once manual in-app PiP is up and the player screen should dismiss so the video floats over the app.
    public private(set) var floating = false
    public private(set) var startedManually = false
    public private(set) var stopping = false

    public init() {}

    /// Viewer tapped the player's Picture in Picture button to enter PiP.
    public mutating func beginManualStart() {
        startedManually = true
    }

    public mutating func willStart() {
        active = true
        stopping = false
    }

    /// Picture in Picture is now floating. Sets `floating` only for manual in-app PiP so automatic background PiP
    /// leaves the player screen (and its landscape orientation) intact.
    public mutating func didStart() {
        active = true
        if startedManually { floating = true }
    }

    public mutating func willStop() {
        stopping = true
    }

    public mutating func didStop() {
        active = false
        floating = false
        startedManually = false
        stopping = false
    }

    public mutating func didFailToStart() {
        active = false
        floating = false
        startedManually = false
        stopping = false
    }

    /// True when returning the app to the foreground should stop automatic PiP so playback lands straight back in
    /// the open player screen (#2441).
    public mutating func shouldStopOnAppActive() -> Bool {
        guard active, !startedManually, !stopping else { return false }
        stopping = true
        return true
    }
}

/// Automatic PiP needs a frame before the app leaves. A live quality switch replaces the item
/// within the same session, so only a frame taken from that item can replace the player's layer.
public enum LivePiPStandby: Equatable, Sendable {
    case off, waiting, capturing(ObjectIdentifier), ready(ObjectIdentifier)

    public var usesPlayerLayer: Bool {
        switch self {
        case .waiting, .capturing: true
        case .off, .ready: false
        }
    }

    public func updated(enabled: Bool, item: ObjectIdentifier?, playing: Bool) -> Self {
        guard enabled else { return .off }
        guard let item else { return .waiting }
        if self == .ready(item) { return self }
        return playing ? .capturing(item) : .waiting
    }
}

/// A live overlay can redraw the same video frame for each incoming comment. Only new frames
/// from the player count as progress. Allow a short gap before reconnecting the video output once.
public struct LivePiPRecovery: Sendable {
    public enum Action: Sendable { case redraw, reattach }
    private var suspended = false
    private var missingSince: Double?
    private var reattached = false

    public init() {}

    public mutating func sample(suspended: Bool, playing: Bool, newFrame: Bool, now: Double) -> Action? {
        let resumed = self.suspended && !suspended
        self.suspended = suspended
        if suspended || !playing || newFrame || resumed {
            missingSince = nil
            reattached = false
            return resumed ? .redraw : nil
        }
        guard !reattached else { return nil }
        guard let since = missingSince else { missingSince = now; return nil }
        guard now - since >= 3 else { return nil }
        reattached = true
        return .reattach
    }
}

/// What a player does with its session coming back from the floating window. The queue can move the window on to the
/// next episode by itself, and only the window follows it then: the player still shows the episode it had (#4519).
public enum FloatingReturn: Equatable, Sendable {
    /// The episode the player shows: its links to the episode list are made again.
    case relink
    /// A later episode, while the player's episode is still the one playing: the player moves on to the episode the
    /// window reached, which links it. Linked to the episode shown, the queue queued again the one already playing.
    case follow
    /// A later episode the app already plays (the window's return button chose it): that change links the player.
    case wait

    public static func decide<Episode: Equatable>(reached: Episode, shown: Episode, playing: Episode?) -> FloatingReturn {
        if reached == shown { return .relink }
        return playing == shown ? .follow : .wait
    }
}
