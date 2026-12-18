#if os(tvOS)
import SwiftUI
import UIKit
import AVKit
import TVCore
import AVFoundation

/// Device-local preferences. An unset opt-out flag keeps shortcuts on for existing installations.
enum TVRemote {
    static let skip = "tv.remote.skip"
    static let boost = "tv.remote.boost"
    static let nativeSelect = "tv.remote.nativeSelect"
    static let nativeLive = "tv.remote.nativeLive"
    static let allChannels = "tv.remote.allChannels"
    static let reverse = "tv.remote.reverse"
    static let banner = "tv.remote.banner"
    static let nativePlay = "tv.remote.nativePlay"
    static let disableTop = "tv.remote.disableTop"
    static let forget = "tv.remote.forget"
    static let preview = "watchNow.focusPreview"
    static let delay = "tv.remote.previewDelay"
    static let noLivePreview = "tv.remote.noLivePreview"
    static let sound = "tv.remote.previewSound"
    static let toList = "tv.remote.toList"
    static let sensitivity = "tv.remote.sensitivity"
    static let seen = "tv.remote.tips.v1"
    static let lastSetting = "tv.remote.lastSetting"
    static func enabled(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func number(_ key: String, _ fallback: Int) -> Int {
        let value = UserDefaults.standard.integer(forKey: key)
        return value > 0 ? value : fallback
    }
    static var seconds: Int { number(skip, 10) }
    static var gain: Double { Double(number(sensitivity, 100)) / 100 }
}

enum TVTip: Int, CaseIterable {
    case home, discover, search, favorites, history, catalog, detail, channels, video, live, replay, episodes, quick
    var label: String {
        switch self {
        case .home: L10n.text("Watch Now")
        case .discover: L10n.text("Discover")
        case .search: L10n.text("Search")
        case .favorites: L10n.text("Favorites")
        case .history: L10n.text("History")
        case .catalog: L10n.text("Sources")
        case .detail: L10n.text("Details")
        case .channels: L10n.text("Channel List")
        case .video: L10n.text("Playback")
        case .live: L10n.text("Live TV")
        case .replay: L10n.text("Replay Programs")
        case .episodes: L10n.text("Episodes")
        case .quick: L10n.text("Quick Controls")
        }
    }
    var message: String {
        switch self {
        case .home, .catalog, .favorites, .search:
            if TVRemote.enabled(TVRemote.nativePlay) { return L10n.text("Select a poster for details.") }
            return L10n.text("Select a poster for details. Press Play to start or resume.")
        case .history: return L10n.text("Select for details. Press Play to resume.")
        case .discover: return L10n.text("Hold Up to return to the top. Hold Down to browse faster.")
        case .detail: return L10n.text("Press Play to resume. Move down to choose an episode or source.")
        case .channels: return L10n.text("Pause on a channel to preview it. Press Play to watch.")
        case .video: return L10n.text("Hold Right for 2–4×. While holding, press Play to change speed. Release to restore.")
        case .live: return L10n.text("Up or Down changes channels. Hold to browse, release to tune. Left opens channels, Right opens the guide.")
        case .replay: return L10n.text("On the timeline, press to fine-tune or swipe to jump. Select confirms, Back cancels.")
        case .episodes: return L10n.text("Choose a range to jump 50 episodes. Press Play to start the highlighted episode.")
        case .quick: return L10n.text("Hold Select for quick controls. Use Left or Right to change an option. Back closes one level.")
        }
    }
    var offered: Bool {
        switch self {
        case .live: !TVRemote.enabled(TVRemote.nativeLive)
        case .quick: !TVRemote.enabled(TVRemote.nativeSelect)
        case .discover: !TVRemote.enabled(TVRemote.disableTop)
        case .channels: !TVRemote.enabled(TVRemote.noLivePreview)
        case .detail, .episodes, .history: !TVRemote.enabled(TVRemote.nativePlay)
        default: true
        }
    }
}

/// Each page earns its bit only after the tip has been on screen long enough to read.
/// A cancelled navigation or an early dismissal leaves it eligible on the next visit.
struct TVTipBanner: View {
    let tip: TVTip
    @AppStorage(TVRemote.seen) private var seen = 0
    @State private var showing = false
    var body: some View {
        Group {
            if showing {
                Label(tip.message, systemImage: "appletvremote.gen4.fill")
                    .font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28).padding(.vertical, 16)
                    .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 24))
                    .frame(maxWidth: 940).padding(.top, 64)
                    .accessibilityIdentifier("remote.tip.\(tip.rawValue)")
                    .transition(.opacity)
            } else { Color.clear.frame(width: 0, height: 0) }
        }
        .allowsHitTesting(false)
        .task(id: tip.rawValue) {
            showing = false
            let bit = 1 << tip.rawValue
            guard tip.offered, seen & bit == 0 else { return }
            do {
                try await Task.sleep(for: .milliseconds(950))
                guard seen & bit == 0 else { return }
                withAnimation { showing = true }
                try await Task.sleep(for: .seconds(6))
                seen = UserDefaults.standard.integer(forKey: TVRemote.seen) | bit
                withAnimation { showing = false }
            } catch { showing = false }
        }
    }
}

struct TVRemoteSettings: View {
    @AppStorage(TVRemote.skip) private var skip = 10
    @AppStorage(TVRemote.boost) private var boost = 2.0
    @AppStorage(TVRemote.nativeSelect) private var nativeSelect = false
    @AppStorage(TVRemote.nativeLive) private var nativeLive = false
    @AppStorage(TVRemote.allChannels) private var allChannels = false
    @AppStorage(TVRemote.reverse) private var reverse = false
    @AppStorage(TVRemote.banner) private var banner = 3
    @AppStorage(TVRemote.nativePlay) private var nativePlay = false
    @AppStorage(TVRemote.disableTop) private var disableTop = false
    @AppStorage(TVRemote.forget) private var forget = false
    @AppStorage(TVRemote.preview) private var preview = true
    @AppStorage(TVRemote.delay) private var delay = 800
    @AppStorage(TVRemote.noLivePreview) private var noLivePreview = false
    @AppStorage(TVRemote.sound) private var sound = false
    @AppStorage(TVRemote.toList) private var toList = false
    @AppStorage(TVRemote.sensitivity) private var sensitivity = 100
    @AppStorage(TVRemote.seen) private var seen = 0
    @StoredSetting(TVBack.twiceToStopKey) private var twice = false
    @State private var reset = false

    private func cycle<T: Equatable>(_ title: String, _ binding: Binding<T>, _ choices: [T], _ value: String) -> some View {
        TVSettingsAction(title: title, value: value) {
            binding.wrappedValue = choices[((choices.firstIndex(of: binding.wrappedValue) ?? -1) + 1) % choices.count]
        }
    }
    private func positive(_ title: String, _ off: Binding<Bool>) -> some View {
        TVSettingsToggle(title: title, isOn: Binding(get: { !off.wrappedValue }, set: { off.wrappedValue = !$0 }))
    }
    var body: some View {
        SettingsPage(title: L10n.text("Remote & Interaction"), symbol: "appletvremote.gen4.fill") {
            TVSettingsSection {
                TVSettingsLink(title: L10n.text("Remote Guide")) { TVRemoteGuide() }
                TVSettingsAction(title: L10n.text("Show First-Use Tips Again"), value: reset ? L10n.text("Done") : nil) {
                    seen = 0
                    reset = true
                }.accessibilityIdentifier("remote.resetTips")
            }
            TVSettingsSection(title: L10n.text("Playback"), footer: TVTip.video.message) {
                cycle(L10n.text("Skip Interval"), $skip, [5, 10, 15, 30, 60], L10n.text("%g s", Double(skip)))
                cycle(L10n.text("Hold Right Speed"), $boost, TVRemotePolicy.rates.map(Double.init), boost.formatted() + "×")
                positive(L10n.text("Hold Select for Quick Controls"), $nativeSelect)
                cycle(L10n.text("Swipe Sensitivity"), $sensitivity, [50, 100, 150, 200], "\(sensitivity)%")
            }
            TVSettingsSection(title: L10n.text("Live TV")) {
                positive(L10n.text("Use Channel Shortcuts"), $nativeLive)
                positive(L10n.text("Switch Within Current List"), $allChannels)
                TVSettingsToggle(title: L10n.text("Reverse Channel Buttons"), isOn: $reverse)
                cycle(L10n.text("Channel Banner Duration"), $banner, [2, 3, 5, 8], L10n.text("%g s", Double(banner)))
                positive(L10n.text("Live Channel Preview"), $noLivePreview)
                if !noLivePreview { TVSettingsToggle(title: L10n.text("Preview Sound"), isOn: $sound) }
            }
            TVSettingsSection(title: L10n.text("Watch Now")) {
                positive(L10n.text("Play Directly with Play"), $nativePlay)
                positive(L10n.text("Hold Up to Return to Top"), $disableTop)
                positive(L10n.text("Remember Focus"), $forget)
                TVSettingsToggle(title: L10n.text("Poster Preview"), isOn: $preview)
                if preview {
                    cycle(L10n.text("Preview Delay"), $delay, [500, 800, 1500], L10n.text("%g s", Double(delay) / 1000))
                }
            }
            TVSettingsSection(title: L10n.text("Back")) {
                TVSettingsToggle(title: L10n.text("Press Back Twice to Stop"), isOn: $twice)
                TVSettingsToggle(title: L10n.text("Return to List After Playback"), isOn: $toList)
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Restore Defaults")) {
                    skip = 10; boost = 2; nativeSelect = false; nativeLive = false; allChannels = false
                    reverse = false; banner = 3; nativePlay = false; disableTop = false; forget = false
                    preview = true; delay = 800; noLivePreview = false; sound = false; toList = false
                    sensitivity = 100; twice = false
                    UserDefaults.standard.removeObject(forKey: TVRemote.lastSetting)
                }
            }
        }
    }
}

private struct TVRemoteGuide: View {
    var body: some View {
        SettingsPage(title: L10n.text("Remote Guide"), symbol: "appletvremote.gen4.fill") {
            ForEach(TVTip.allCases.filter(\.offered), id: \.rawValue) { tip in
                VStack(alignment: .leading, spacing: 8) {
                    Label(tip.label, systemImage: "appletvremote.gen4.fill").font(.headline)
                    Text(tip.message).font(.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24).focusable()
            }
        }
    }
}
#endif

#if os(tvOS)
extension View {
    func remotePage(_ tip: TVTip) -> some View {
        modifier(TVRemotePage(tip: tip))
    }
    func remoteVideo(_ video: Video, _ client: CatalogClient, later: Bool = false) -> some View {
        modifier(TVPlayLink(video: video, client: client, later: later))
    }
    func remotePlay(_ action: @escaping () -> Void) -> some View {
        onPlayPauseCommand(perform: TVRemote.enabled(TVRemote.nativePlay) ? nil : action)
    }
}

private struct TVPlayLink: ViewModifier {
    @Environment(\.openRoute) private var open
    let video: Video
    let client: CatalogClient
    let later: Bool

    func body(content: Content) -> some View {
        if let open, video.namesTitle, video.action == nil, !video.isFolder, client.site.raw["indexs"]?.int != 1 {
            content.remotePlay {
                open(Route { AnyView(VideoDetailView(video: video, client: client, listedInWatchLater: later, playOnOpen: true)) })
            }
        } else { content }
    }
}

private struct TVRemotePage: ViewModifier {
    let tip: TVTip
    @FocusState private var active: Bool
    @State private var memory = TVPageMemory()
    func body(content: Content) -> some View {
        content.focused($active)
            .background { TVPageProbe(memory: memory, active: active, usesOwnTop: tip == .home) }
            .overlay(alignment: .top) { if active { TVTipBanner(tip: tip) } }
            .onDisappear { memory.leave() }
    }
}

@MainActor final class TVPageMemory {
    weak var last: UIView?
    var returning = false
    func leave() { returning = last != nil }
    func restore(in window: UIWindow) {
        guard returning else { return }
        returning = false
        guard !TVRemote.enabled(TVRemote.forget), let last, last.window === window, !last.isHidden else { return }
        window.windowScene?.focusSystem?.requestFocusUpdate(to: last)
    }
}

/// Observe the scroll view containing the actual focused item. A hold never captures short presses.
private struct TVPageProbe: UIViewRepresentable {
    let memory: TVPageMemory
    let active: Bool
    let usesOwnTop: Bool
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.memory = memory
        view.active = active
        view.usesOwnTop = usesOwnTop
        if active { view.track() } else { memory.leave() }
    }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var memory: TVPageMemory?
        var active = false
        var usesOwnTop = false
        private var holds = [UILongPressGestureRecognizer]()
        private var moving: Task<Void, Never>?
        private weak var scroll: UIScrollView?
        func detach() {
            moving?.cancel()
            for hold in holds { hold.view?.removeGestureRecognizer(hold) }
            holds.removeAll()
            NotificationCenter.default.removeObserver(self)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(track), name: UIFocusSystem.didUpdateNotification, object: nil)
            for key in [UIPress.PressType.upArrow, .downArrow] {
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
                hold.allowedPressTypes = [NSNumber(value: key.rawValue)]
                hold.allowedTouchTypes = []
                hold.minimumPressDuration = 0.55
                hold.cancelsTouchesInView = false
                hold.delegate = self
                window.addGestureRecognizer(hold)
                holds.append(hold)
            }
        }
        @objc func track() {
            guard active, let window, let current = window.windowScene?.focusSystem?.focusedItem as? UIView else { return }
            if memory?.returning == true {
                memory?.restore(in: window)
                return
            }
            var candidate: UIView? = current
            scroll = nil
            while let node = candidate {
                if let list = node as? UIScrollView, list.contentSize.height > list.bounds.height + 10 {
                    scroll = list
                    break
                }
                candidate = node.superview
            }
            if scroll != nil { memory?.last = current }
        }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            active && scroll != nil && !(gestureRecognizer === holds.first && (usesOwnTop || TVRemote.enabled(TVRemote.disableTop)))
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        @objc private func held(_ press: UILongPressGestureRecognizer) {
            moving?.cancel()
            guard press.state == .began, active, let scroll else { return }
            let top = press === holds.first
            moving = Task { @MainActor [weak self, weak scroll] in
                var count = 0
                while !Task.isCancelled, let self, self.active, let scroll {
                    let start = -scroll.adjustedContentInset.top
                    let end = max(start, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                    let y = top ? start : min(end, scroll.contentOffset.y + scroll.bounds.height * (count < 3 ? 0.45 : 0.8))
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
                    scroll.layoutIfNeeded()
                    await Task.yield()
                    guard !Task.isCancelled, self.active else { return }
                    let visible = scroll.visibleFocusTargets(in: scroll)
                    if let target = top ? visible.first : visible.last {
                        scroll.window?.windowScene?.focusSystem?.requestFocusUpdate(to: target)
                    }
                    if top || y >= end { return }
                    count += 1
                    try? await Task.sleep(for: .milliseconds(290))
                }
            }
        }
    }
}

private extension UIView {
    func visibleFocusTargets(in scroll: UIScrollView) -> [UIView] {
        guard !isHidden, alpha > 0.05, convert(bounds, to: scroll).intersects(scroll.bounds) else { return [] }
        if canBecomeFocused, self !== scroll, scroll.bounds.contains(convert(CGPoint(x: bounds.midX, y: bounds.midY), to: scroll)) { return [self] }
        return subviews.flatMap { $0.visibleFocusTargets(in: scroll) }.sorted {
            $0.convert($0.bounds, to: scroll).minY < $1.convert($1.bounds, to: scroll).minY
        }
    }
}
#endif

#if os(tvOS)
/// A separate recognizer per button keeps the Play key available while Right is held.
@MainActor final class TVPictureRemote: NSObject, UIGestureRecognizerDelegate {
    weak var controller: UIViewController?
    weak var session: PlaybackSession?
    weak var store: Store?
    var channel: Channel?
    var transport: TransportBarVisibility?
    var menus: [UIMenuElement] = []
    var episodes: (@MainActor () -> AnyView)?
    var channels: (@MainActor () -> AnyView)?
    private var keys: [ObjectIdentifier: UIPress.PressType] = [:]
    private var handlers: [UIGestureRecognizer] = []
    private var held: Task<Void, Never>?
    private var boost: TVRemotePolicy.Boost?
    private var candidate: Channel?
    private var rewind: Double?
    private var active: UIPress.PressType?
    let feedback = TVRemoteFeedback()

    func attach(to controller: UIViewController) {
        guard self.controller !== controller else { return }
        detach()
        self.controller = controller
        for key in [UIPress.PressType.leftArrow, .rightArrow, .upArrow, .downArrow, .select, .playPause, .menu] {
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handle))
            press.allowedPressTypes = [NSNumber(value: key.rawValue)]
            press.allowedTouchTypes = []
            press.minimumPressDuration = key == .select ? 0.48 : 0
            press.delegate = self
            keys[ObjectIdentifier(press)] = key
            handlers.append(press)
            controller.view.addGestureRecognizer(press)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: UIApplication.willResignActiveNotification, object: nil)
    }

    func detach() {
        cancel()
        handlers.forEach { $0.view?.removeGestureRecognizer($0) }
        handlers.removeAll()
        keys.removeAll()
        NotificationCenter.default.removeObserver(self)
        controller = nil
        menus = []
        episodes = nil
        channels = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard let key = keys[ObjectIdentifier(gestureRecognizer)], key == press.type,
              let controller, controller.view.window != nil, controller.presentedViewController == nil,
              let session, let channel, session.showsPicture, session.error == nil else { return false }
        if key == .playPause { return boost != nil }
        if key == .menu { return active != nil }
        guard transport?.visible != true, active == nil else { return false }
        if let player = controller as? AVPlayerViewController,
           let focused = controller.view.window?.windowScene?.focusSystem?.focusedItem as? UIView {
            if player.customInfoViewControllers.contains(where: { $0.isViewLoaded && focused.isDescendant(of: $0.view) }) == true { return false }
            if !focused.isDescendant(of: controller.view) && focused !== controller.view { return false }
        }
        if key == .select { return !TVRemote.enabled(TVRemote.nativeSelect) }
        if channel.replay != nil { return false }
        if session.isLive {
            guard !TVRemote.enabled(TVRemote.nativeLive) else { return false }
            if key == .leftArrow { return channels != nil }
            if key == .rightArrow { return true }
            return (store?.steppingLineup(for: channel)?.channels.count ?? 0) > 1
        }
        if key == .downArrow { return episodes != nil }
        return (key == .leftArrow || key == .rightArrow) && session.hasTimeline
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        keys[ObjectIdentifier(other)] != nil
    }

    @objc private func handle(_ press: UILongPressGestureRecognizer) {
        guard let key = keys[ObjectIdentifier(press)], let channel, let session, let store else { return }
        switch press.state {
        case .began:
            if key == .menu { cancel(); return }
            if key == .playPause {
                boost?.advance()
                session.setBoost(boost?.rate)
                return
            }
            if key == .select { quickControls(); return }
            if session.isLive {
                if key == .leftArrow, let channels { panel(channels(), height: 620); return }
                if key == .rightArrow {
                    panel(AnyView(TVProgramList(channel: channel, guide: store.guide(for: channel)).environment(store)), height: 650)
                    return
                }
            } else if key == .downArrow, let episodes { panel(episodes(), height: 470); return }
            active = key
            held = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(KeyHold.delay)) } catch { return }
                guard let self, self.active == key else { return }
                if !session.isLive && key == .rightArrow {
                    guard !session.paused else { return }
                    self.boost = .init(start: UserDefaults.standard.float(forKey: TVRemote.boost))
                    session.setBoost(self.boost?.rate)
                    #if DEBUG
                    self.feedback.lastBoost = session.boost ?? 0
                    #endif
                    return
                }
                var repeats = 0
                while !Task.isCancelled, self.active == key {
                    if session.isLive {
                        self.candidate = self.neighbor(key, from: self.candidate ?? channel)
                        self.feedback.channel = self.candidate
                    } else {
                        let step = TVRemotePolicy.step(duration: session.duration, seconds: TVRemote.seconds, swipe: false, repeats: repeats, sensitivity: 1)
                        let time = self.rewind ?? session.currentSeconds
                        guard time.isFinite else { return }
                        self.rewind = max(0, time - step)
                        self.feedback.position = self.rewind
                    }
                    repeats += 1
                    do { try await Task.sleep(for: .milliseconds(repeats > 6 ? 160 : 300)) } catch { return }
                }
            }
        case .ended:
            guard key == active else { return }
            let chosen = candidate, target = rewind, boosted = boost != nil
            cancel()
            if session.isLive {
                if let next = chosen ?? neighbor(key, from: channel), next.id != channel.id { store.playing = next }
            } else if let target {
                session.seekPlayback(to: target)
            } else if !boosted {
                session.skip(Double(TVRemote.seconds) * (key == .leftArrow ? -1 : 1))
            }
        case .cancelled, .failed:
            if key == active { cancel() }
        default: break
        }
    }

    private func neighbor(_ key: UIPress.PressType, from current: Channel) -> Channel? {
        store?.steppingLineup(for: current)?.neighbor(of: current, back: (key == .upArrow) != TVRemote.enabled(TVRemote.reverse))
    }

    @objc func cancel() {
        held?.cancel()
        held = nil
        if boost != nil { session?.setBoost(nil) }
        boost = nil
        candidate = nil
        rewind = nil
        active = nil
        feedback.channel = nil
        feedback.position = nil
    }

    private func panel(_ content: AnyView, height: CGFloat) {
        guard let controller, let store, controller.presentedViewController == nil else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(TVRemotePanel(content: content, height: height, close: { [weak host] in
            host?.dismiss(animated: true)
        }).environment(store))
        show(host, in: controller)
    }

    private func quickControls() {
        guard let controller, controller.presentedViewController == nil else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(TVQuickControls(items: menus) { [weak host] action in
            host?.dismiss(animated: true) {
                if let action {
                    let button = UIButton(type: .system, primaryAction: action)
                    button.sendActions(for: .primaryActionTriggered)
                }
            }
        })
        show(host, in: controller)
    }

    private func show(_ host: UIViewController, in controller: UIViewController) {
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        host.view.backgroundColor = .clear
        host.overrideUserInterfaceStyle = .dark
        controller.present(host, animated: true)
    }
}

@MainActor @Observable final class TVRemoteFeedback {
    #if DEBUG
    var lastBoost: Float = 0
    #endif
    var channel: Channel?
    var position: Double?
}

struct TVPictureHUD: View {
    let channel: Channel
    let session: PlaybackSession
    let feedback: TVRemoteFeedback
    @Environment(Store.self) private var store
    @State private var banner = false
    @State private var quickHint = false
    @State private var frame: CGImage?

    var body: some View {
        VStack {
            if let rate = session.boost {
                Label(rate.formatted() + "×", systemImage: "forward.fill").font(.title2).monospacedDigit()
                    .padding(20).background(.black.opacity(0.8), in: Capsule())
            } else if let position = feedback.position {
                VStack {
                    if let frame {
                        Image(decorative: frame, scale: 1).resizable().scaledToFit().frame(width: 320, height: 180)
                    }
                    Text(Duration.seconds(position).formatted(.time(pattern: .hourMinuteSecond))).monospacedDigit()
                }.padding(16).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20))
            } else if let item = feedback.channel ?? (banner ? channel : nil) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.name).font(.title3).lineLimit(1).accessibilityIdentifier("remote.channel")
                    if feedback.channel == nil { NowAndNext(channel: item).environment(store.guide(for: item)) }
                }.padding(20).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
            }
            TVTipBanner(tip: quickHint ? .quick : channel.replay != nil ? .replay : session.isLive ? .live : .video)
            Spacer()
        }
        .padding(.top, 60).foregroundStyle(.white).allowsHitTesting(false)
        .task(id: channel.id) {
            quickHint = false
            banner = session.isLive && channel.replay == nil
            do {
                if banner { try await Task.sleep(for: .seconds(TVRemote.number(TVRemote.banner, 3))) }
                banner = false
                try await Task.sleep(for: .seconds(8))
                quickHint = true
            } catch { banner = false }
        }
        .task(id: feedback.position) {
            guard let position = feedback.position, let asset = session.player.currentItem?.asset else { frame = nil; return }
            nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            if let result = try? await generator.image(at: CMTime(seconds: position, preferredTimescale: 600)), !Task.isCancelled {
                frame = result.image
            }
        }
    }
}

private struct TVRemotePanel: View {
    let content: AnyView
    let height: CGFloat
    let close: () -> Void
    @Environment(Store.self) private var store
    var body: some View {
        VStack {
            Spacer()
            content.frame(maxWidth: .infinity).frame(height: height)
                .padding(30).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 36))
        }
        .onExitCommand(perform: close)
        .onChange(of: store.playing?.id) { _, _ in close() }
    }
}

private struct TVProgramList: View {
    let channel: Channel
    let guide: LiveGuide?
    @Environment(Store.self) private var store
    @State private var programs: [Programme] = []
    @State private var loading = true
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(channel.name).font(.title2)
            if programs.isEmpty {
                Text(loading ? L10n.text("Loading…") : L10n.text("No Programs")).focusable()
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack {
                            ForEach(programs.indices, id: \.self) { index in
                                let item = programs[index]
                                let replay = ProgramCatchup.replay(channel, programme: item, line: 0)
                                Button {
                                    if let replay { store.playing = replay }
                                } label: {
                                    HStack {
                                        Text(item.start, format: .dateTime.hour().minute()).monospacedDigit()
                                        Text(item.title).lineLimit(1)
                                        Spacer()
                                        if item.start <= Date(), item.end > Date() { Text(L10n.text("LIVE")) }
                                        else if replay != nil { Image(systemName: "clock.arrow.circlepath") }
                                    }
                                }.glassRow().id(index)
                            }
                        }
                    }.onAppear {
                        if let now = programs.firstIndex(where: { $0.end > Date() }) { reader.scrollTo(now, anchor: .center) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .task {
            programs = await guide?.programmes(for: channel, on: Date()) ?? []
            loading = false
        }
    }
}
#endif

#if os(tvOS)
/// Reuse the transport bar's actions and checked states. The panel never owns a second set of player preferences.
private struct TVQuickControls: View {
    let items: [UIMenuElement]
    let close: (UIAction?) -> Void
    @State private var path: [UIMenu] = []
    @FocusState private var focus: Int?
    @AppStorage(TVRemote.lastSetting) private var last = ""
    private var rows: [UIMenuElement] {
        (path.last?.children ?? items).filter {
            ($0 is UIMenu || $0 is UIAction) && ($0 as? UIAction)?.attributes.contains(.hidden) != true
        }
    }
    private func key(_ item: UIMenuElement) -> String {
        item.title.components(separatedBy: " · ").first ?? item.title
    }
    private func options(_ item: UIMenuElement) -> [UIAction] {
        guard let menu = item as? UIMenu else { return [] }
        let list = menu.children.compactMap { $0 as? UIAction }
        guard list.count == menu.children.count, list.contains(where: { $0.state == .on }) else { return [] }
        return list.filter { !$0.attributes.contains(.disabled) }
    }
    private func adjust(_ item: UIMenuElement, _ offset: Int) {
        let list = options(item)
        if let index = list.firstIndex(where: { $0.state == .on }), list.count > 1 {
            close(list[(index + list.count + offset) % list.count])
        } else if let action = item as? UIAction, action.state == .on {
            close(action)
        } else if offset > 0, let menu = item as? UIMenu { enter(menu) }
        else if offset < 0, !path.isEmpty { back() }
    }
    private func enter(_ menu: UIMenu) {
        path.append(menu)
        focus = rows.firstIndex(where: { ($0 as? UIAction)?.state == .on }) ?? 0
    }
    private func back() {
        guard let previous = path.popLast() else { close(nil); return }
        focus = rows.firstIndex(where: { $0 === previous }) ?? 0
    }
    var body: some View {
        let list = rows
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 20) {
                Text(path.last?.title ?? L10n.text("Quick Controls")).font(.title2).lineLimit(2)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(list.indices, id: \.self) { index in
                                let item = list[index]
                                Button {
                                    if let menu = item as? UIMenu { enter(menu) }
                                    else if let action = item as? UIAction { close(action) }
                                } label: {
                                    HStack {
                                        if let image = item.image { Image(uiImage: image) }
                                        Text(item.title).lineLimit(2)
                                        Spacer()
                                        if item is UIMenu { Image(systemName: "chevron.right") }
                                        else if (item as? UIAction)?.state == .on { Image(systemName: "checkmark") }
                                    }
                                }
                                .glassRow().focused($focus, equals: index)
                                .disabled((item as? UIAction)?.attributes.contains(.disabled) == true).id(index)
                            }
                        }.padding(18)
                    }
                    .onAppear {
                        let row = list.firstIndex { key($0) == last } ?? 0
                        proxy.scrollTo(row, anchor: .center)
                        focus = row
                    }
                    .onChange(of: focus) { _, index in
                        if let index, list.indices.contains(index), path.isEmpty { last = key(list[index]) }
                    }
                    .onMoveCommand { direction in
                        guard let index = focus, list.indices.contains(index) else { return }
                        switch direction {
                        case .left, .right: adjust(list[index], direction == .left ? -1 : 1)
                        case .up, .down:
                            let next = index + (direction == .up ? -1 : 1)
                            if list.indices.contains(next) { focus = next }
                        @unknown default: break
                        }
                    }
                }
            }.padding(36).frame(width: 620).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 38))
        }.onExitCommand(perform: back).accessibilityIdentifier("remote.quick")
    }
}
#endif
