import SwiftUI
import AVFoundation
import TVCore

/// The program guide of a live playlist (#802): what's on each channel now and next. An XMLTV file loads once for the
/// whole playlist; a per-channel address (DIYP) is asked for each channel as it shows on screen.
@MainActor @Observable final class LiveGuide {
    /// A list containing DIYP needs to resolve priority for each channel and day.
    let addresses: [GuideAddress]
    var queriesByDay: Bool {
        addresses.contains { if case .perChannel = $0 { return true }; return false }
    }
    var todayOnly: Bool {
        addresses.allSatisfy { if case let .perChannel(template) = $0 { return !template.contains("{date}") }; return false }
    }
    let context: GuideRequestContext
    private var guides: [ProgramGuide] = []
    private var perChannel: [RowRequestID: [Programme]] = [:]
    @ObservationIgnored private var lookup: GuideDayLookup?
    private(set) var loadingXMLTV = false
    /// Why the guide shows nothing, when it doesn't (#3810): it didn't load, or it has nothing for these channels.
    /// Saving an address used to give no sign either way.
    private(set) var problem: String?
    @ObservationIgnored private var asked: [RowRequestID: Date] = [:]
    @ObservationIgnored private var answered = false
    @ObservationIgnored private var xmltvLoad: Task<Void, Never>?
    private let rowOwner = UUID()

    struct RowRequestID: Hashable {
        let owner: UUID
        let name: String
        let guideID: String?
    }

    func rowRequestID(for channel: Channel) -> RowRequestID {
        RowRequestID(owner: rowOwner, name: channel.name, guideID: channel.guideID)
    }

    init(address: GuideAddress, context: GuideRequestContext = .init()) { self.addresses = [address]; self.context = context }

    /// A guide for `addresses`, nil when there are none.
    init?(addresses: [GuideAddress], context: GuideRequestContext = .init()) {
        guard !addresses.isEmpty else { return nil }
        self.addresses = addresses; self.context = context
    }

    /// The guides a playlist uses, in order: the addresses the viewer typed in for it, else its subscription entry's
    /// `epg` and then the `x-tvg-url` its M3U header names (each may list several).
    static func addresses(for source: LiveSource, playlist: String?, in store: Store) -> [GuideAddress] {
        if let typed = store.guideAddresses[source.url.absoluteString] {
            let list = GuideAddress.list(typed: typed)
            if !list.isEmpty { return list }
        }
        var list: [GuideAddress] = []
        for text in [source.guide, playlist].compactMap({ $0 }) {
            for address in GuideAddress.list(text, relativeTo: source.url) where !list.contains(address) { list.append(address) }
        }
        return list
    }

    /// What to say when the address typed in for the playlist can't be used; the playlist's own guide is used then.
    static func unusableAddress(for source: LiveSource, in store: Store) -> String? {
        guard let typed = store.guideAddresses[source.url.absoluteString], GuideAddress.list(typed: typed).isEmpty else { return nil }
        return L10n.text("This program guide address can't be used. Enter an http(s) address of an XMLTV file, or one with {name} for each channel.")
    }

    private static var nothing: String { L10n.text("The program guide has nothing for these channels right now.") }

    func schedule(for channel: Channel) -> [Programme]? {
        if queriesByDay { return perChannel[rowRequestID(for: channel)] }
        for guide in guides {
            if let programmes = guide.schedule(for: channel), !programmes.isEmpty { return programmes }
        }
        return nil
    }

    /// Load whole files once. A DIYP address, even a backup, is only queried for visible channels.
    func load(_ channels: [Channel]) {
        guard !channels.isEmpty else { return }
        if queriesByDay {
            lookup = GuideDayLookup(addresses: addresses, channels: channels, context: context)
            return
        }
        xmltvLoad?.cancel()
        loadingXMLTV = true
        xmltvLoad = Task {
            await loadXMLTV(channels)
            if !Task.isCancelled {
                loadingXMLTV = false
                xmltvLoad = nil
            }
        }
    }

    private func loadXMLTV(_ channels: [Channel]) async {
        var reason: String?
        var missing = channels, matches: [ProgramGuide] = []
        for case let .xmltv(url) in addresses {
            do {
                let loaded = try await ProgramGuides.shared.guide(url, for: missing, context: context)
                guard !Task.isCancelled else { return }
                // Normalizing thousands of names can take longer than fetching a cached file.
                let remaining = await Task.detached(priority: .utility) { [missing] in
                    missing.filter { loaded.schedule(for: $0)?.isEmpty != false }
                }.value
                guard !Task.isCancelled else { return }
                if remaining.count < missing.count {
                    missing = remaining
                    matches.append(loaded)
                    guides = matches
                    problem = nil
                    if missing.isEmpty { return }
                } else {
                    reason = reason ?? Self.nothing
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                Diagnostics.shared.record(.warning, "live", "guide not loaded host=\(url.host() ?? "-"): \(error.localizedDescription)")
                reason = reason ?? L10n.text("Couldn't load the program guide: %@", error.localizedDescription)
            }
        }
        if matches.isEmpty { problem = reason }
    }

    /// Asks for today's programmes when the channel reappears, with a short UI retry interval.
    func fetch(_ channel: Channel) async {
        guard let lookup else { return }
        // A fast scroll can pass dozens of rows before a single guide request completes.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let key = rowRequestID(for: channel), now = Date()
        if let last = asked[key], now.timeIntervalSince(last) < 30 { return }
        asked[key] = now
        let programmes = await lookup.schedule(for: channel, on: now)
        guard !Task.isCancelled else { asked[key] = nil; return }
        if !programmes.isEmpty { perChannel[key] = programmes; answered = true; problem = nil }
        else if !answered { problem = Self.nothing }
    }

    /// Replay follows the same address order as the channel list.
    func programmes(for channel: Channel, on date: Date) async -> [Programme] {
        if let lookup { return await lookup.schedule(for: channel, on: date) }
        while schedule(for: channel) == nil, let load = xmltvLoad, !Task.isCancelled {
            await load.value
        }
        return Task.isCancelled ? [] : schedule(for: channel) ?? []
    }
}

/// Redraws a programme line when a programme ends, and at no other time.
struct ProgrammeTimes: TimelineSchedule {
    let ends: [Date]
    init(_ schedule: [Programme]) { ends = schedule.map(\.end) }
    func entries(from start: Date, mode: TimelineScheduleMode) -> [Date] { [start] + ends.filter { $0 > start } }
}

/// What's on the channel now, as a line under its name; `otherwise` (or nothing) without a guide or a programme.
struct NowOnText: View {
    let channel: Channel
    var otherwise: String? = nil
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    var body: some View {
        let schedule = guide?.schedule(for: channel) ?? []
        Group {
            if schedule.isEmpty {
                if let otherwise { Text(otherwise) }
            } else {
                TimelineView(ProgrammeTimes(schedule)) { context in
                    if let now = schedule.now(at: context.date) { Text(ContentText.display(now.title)) } else if let otherwise { Text(otherwise) }
                }
            }
        }
        .task(id: guide?.rowRequestID(for: channel)) { await guide?.fetch(channel) }
    }
}

/// The programme on now, with its times and how far in it is, and the one after: for the Apple TV guide's highlighted
/// channel. Nothing without a guide.
struct NowAndNext: View {
    let channel: Channel
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    var body: some View {
        let schedule = guide?.schedule(for: channel) ?? []
        Group {
            if !schedule.isEmpty {
                TimelineView(.everyMinute) { context in
                    let date = context.date
                    VStack(alignment: .leading, spacing: 10) {
                        if let now = schedule.now(at: date) {
                            line(L10n.text("Now On"), now, emphasis: true)
                            ProgressView(value: date.timeIntervalSince(now.start), total: max(1, now.end.timeIntervalSince(now.start)))
                                .frame(maxWidth: 420)
                        }
                        if let next = schedule.next(after: date) { line(L10n.text("Coming Up"), next, emphasis: false) }
                    }
                }
            }
        }
        .task(id: guide?.rowRequestID(for: channel)) { await guide?.fetch(channel) }
    }

    private func line(_ label: String, _ programme: Programme, emphasis: Bool) -> some View {
        HStack(spacing: 14) {
            Text(label).foregroundStyle(.secondary)
            Text(programme.start, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary)
            Text(ContentText.display(programme.title)).fontWeight(emphasis ? .semibold : .regular).lineLimit(1)
        }
    }
}

/// Edits a local draft. Back or Cancel leaves the playlist and its running guide alone.
struct GuideAddressEditor: View {
    private struct Row: Identifiable {
        let id = UUID()
        var text: String
    }

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row]
    @FocusState private var focusedRow: UUID?
    private let automatic: String?
    private let save: (String) -> Void

    init(text: String?, automatic: String?, save: @escaping (String) -> Void) {
        let pieces = GuideAddress.pieces(text ?? "")
        _rows = State(initialValue: (pieces.isEmpty ? [""] : pieces).map { Row(text: $0) })
        self.automatic = GuideAddress.pieces(automatic ?? "").first
        self.save = save
    }

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack {
                    Text(L10n.text("Program Guide")).font(.title2.bold())
                    Spacer()
                    cancel
                    confirm
                }.tvFocusSection()
                instructions
                fields
            }.pageContainer()
        }.screenBackdrop()
        #else
        NavigationStack {
            Form {
                Section { fields } footer: { instructions }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Program Guide"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancel }
                ToolbarItem(placement: .confirmationAction) { confirm }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 360, idealHeight: 460)
        #endif
        #endif
    }

    private var cancel: some View {
        Button(L10n.text("Cancel")) { dismiss() }
    }

    private var confirm: some View {
        let value = GuideAddress.edited(rows.map(\.text))
        return Button(L10n.text("Save")) {
            guard let value else { return }
            save(value)
            dismiss()
        }.disabled(value == nil)
    }

    private var instructions: some View {
        Text(L10n.text("Addresses are tried in order. Use XMLTV or a URL with {name}. Leave all fields blank to use the playlist’s guide."))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var fields: some View {
        ForEach($rows) { $row in
            if let index = rows.firstIndex(where: { $0.id == row.id }) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(index == 0 ? L10n.text("Primary Address") : L10n.text("Backup Address %lld", index))
                            .font(.headline)
                        Spacer()
                        if rows.count > 1 {
                            Button { rows.swapAt(index, index - 1) } label: {
                                Label(L10n.text("Move Up"), systemImage: "arrow.up")
                            }.disabled(index == 0)
                            Button { rows.swapAt(index, index + 1) } label: {
                                Label(L10n.text("Move Down"), systemImage: "arrow.down")
                            }.disabled(index == rows.count - 1)
                        }
                        Button(role: .destructive) {
                            if rows.count == 1 { row.text = "" } else { rows.remove(at: index) }
                        } label: {
                            Label(L10n.text("Remove"), systemImage: "trash")
                        }.disabled(rows.count == 1 && row.text.isEmpty)
                    }
                    .labelStyle(.iconOnly)
                    #if !os(tvOS)
                    .buttonStyle(.borderless)
                    #endif
                    let placeholder = index == 0 ? automatic ?? "https://…/epg.xml.gz" : "https://…/epg.xml.gz"
                    #if os(tvOS)
                    TextField(placeholder, text: $row.text)
                        .focused($focusedRow, equals: row.id)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                    #else
                    TextField(placeholder, text: $row.text, axis: .vertical)
                        .focused($focusedRow, equals: row.id)
                        .lineLimit(1...4)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        #endif
                    #endif
                    if GuideAddress.edited([row.text]) == nil {
                        Text(L10n.text("Enter a valid program guide URL.")).foregroundStyle(.red).font(.caption)
                    }
                }.tvFocusSection()
            }
        }
        Button {
            let row = Row(text: "")
            rows.append(row)
            focusedRow = row.id
        } label: {
            Label(L10n.text("Add Backup Address"), systemImage: "plus.circle")
        }
    }
}

// MARK: - Channel previews and response times (#3843)

/// Whether a playlist's channels show their response times: off until asked for, as it sends one request for each
/// channel that comes on screen (a few at a time, kept five minutes: `ChannelProbe`). Some IPTV accounts count every
/// connection against a small limit, which a list that asked on its own could use up.
enum ChannelResponseTimes {
    static let key = "liveResponseTimes"
}

/// Response Times on or off, for a channel list's toolbar or top bar.
struct ChannelResponseTimesButton: View {
    @AppStorage(ChannelResponseTimes.key) private var shows = false
    var body: some View {
        toggle
            .accessibilityLabel(L10n.text("Response Times"))
            .accessibilityIdentifier("live.responseTimes")
            #if !os(tvOS)
            .help(shows ? L10n.text("Hide Response Times") : L10n.text("Show Response Times"))
            #endif
    }

    #if os(tvOS)
    private var toggle: some View {
        Button { shows.toggle() } label: {
            Image(systemName: shows ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.0percent")
        }
        .accessibilityValue(shows ? L10n.text("On") : L10n.text("Off"))
    }
    #else
    /// A toggle drawn as a button, which a toolbar shows filled while on: the toolbar kept a plain button's first
    /// symbol and colour.
    private var toggle: some View {
        Toggle(isOn: $shows) {
            Label(L10n.text("Response Times"), systemImage: "gauge.with.dots.needle.67percent")
        }
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
    }
    #endif
}

/// How quickly the channel's address answers, as a dot and milliseconds (or No Response), when Response Times is on.
/// Asked a moment after the row shows, so rows passed in a fast scroll ask nothing.
struct ChannelResponseBadge: View {
    let channel: Channel
    @AppStorage(ChannelResponseTimes.key) private var shows = false
    @State private var result: ChannelProbe.Result?

    var body: some View {
        // Always a view, so the task runs: an empty Group never appears.
        content.task(id: shows && ChannelProbe.probes(channel.url) ? channel.url : nil) {
            guard shows, ChannelProbe.probes(channel.url) else { result = nil; return }
            let probe = ChannelProbe.shared
            if let kept = await probe.cached(channel.url) { result = kept; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            if let answer = await probe.probe(channel.url, headers: channel.headers) { result = answer }
        }
    }

    @ViewBuilder private var content: some View {
        if shows, let result { label(result) } else { Color.clear.frame(width: 0, height: 0) }
    }

    private func label(_ result: ChannelProbe.Result) -> some View {
        let text: String = switch result {
        case .answered(let milliseconds): L10n.text("%lld ms", milliseconds)
        case .failed: L10n.text("No Response")
        }
        let color: Color = switch ChannelProbe.speed(result) {
        case .fast: .green
        case .fair: .yellow
        case .slow: .orange
        case .failed: .red
        }
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("Response Times") + ", " + text)
    }
}

/// Whether a favorited live room is on the air, as a dot and a word: green and On Air while its platform gives it a
/// stream, grey and Off Air when the platform says it isn't broadcasting, nothing when the platform didn't say or for
/// a playlist channel. Asked a moment after the card shows, so cards passed in a fast scroll ask nothing, and never
/// with On-Air Badges off (`LiveStatusProbe`).
struct LiveStatusBadge: View {
    let channel: Channel
    @StoredSetting(LiveStatusProbe.enabledKey) private var shows = true
    @State private var status: LiveStatusProbe.Status?

    var body: some View {
        // Always a view, so the task runs: an empty Group never appears.
        content.task(id: shows && LiveStatusProbe.probes(channel) ? channel.url : nil) {
            guard shows, LiveStatusProbe.probes(channel) else { status = nil; return }
            let probe = LiveStatusProbe.shared
            if let kept = await probe.cached(channel) { status = kept; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let answer = await probe.probe(channel)
            if !Task.isCancelled { status = answer }
        }
    }

    @ViewBuilder private var content: some View {
        // Its own gap after it, so a card without a badge has none.
        if shows, let status { label(status).padding(.trailing, 8) } else { Color.clear.frame(width: 0, height: 0) }
    }

    private func label(_ status: LiveStatusProbe.Status) -> some View {
        let text = status == .live ? L10n.text("On Air") : L10n.text("Off Air")
        return HStack(spacing: 4) {
            Circle().fill(status == .live ? Color.green : Color.gray).frame(width: 7, height: 7)
            Text(text)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

#if !os(macOS)
/// A channel's live picture, muted and small, for the Apple TV guide's highlighted channel and a long press on a
/// channel on iPhone and iPad (#3843). One stream at a time and only while it shows, at the lowest quality an HLS
/// stream offers; the logo stays when the address doesn't play here (a plugin's, RTMP's, or one the player has to
/// repackage first).
struct LiveChannelPreview: View {
    let channel: Channel
    @State private var playback = LiveChannelPreviewPlayback()

    /// Whether the channel's address can show a preview at all.
    static func previews(_ url: URL) -> Bool { LiveChannelPreviewPlayback.previews(url) }

    var body: some View {
        // Nothing until frames move, so what's under it (the logo) shows while the stream opens.
        ZStack {
            LiveChannelPreviewLayer(player: playback.player)
                .background(Color.black)
                .opacity(playback.showing ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: playback.showing)
            if playback.showing {
                Text(L10n.text("LIVE")).font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.red, in: RoundedRectangle(cornerRadius: 4))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .accessibilityHidden(true)
        .task(id: channel.url) { if !Task.isCancelled { await playback.play(channel) } }
        .onDisappear { playback.stop() }
    }
}

@MainActor @Observable private final class LiveChannelPreviewPlayback {
    let player = AVPlayer()
    var showing = false
    private var generation = 0

    init() {
        #if os(tvOS)
        player.isMuted = !TVRemote.enabled(TVRemote.sound)
        #else
        player.isMuted = true
        #endif
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = true
    }

    /// Addresses AVPlayer opens as they are: a web address, not one of the containers the player repackages.
    static func previews(_ url: URL) -> Bool {
        ChannelProbe.probes(url) && !["flv", "ts", "mkv", "rmvb", "avi"].contains(url.pathExtension.lowercased())
    }

    func play(_ channel: Channel) async {
        stop()
        guard Self.previews(channel.url) else { return }
        generation += 1
        let current = generation
        var options: [String: Any] = [:]
        if !channel.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = channel.headers }
        let item = AVPlayerItem(asset: AVURLAsset(url: channel.url, options: options))
        item.preferredForwardBufferDuration = 2
        // The lowest variant of an HLS stream: a picture the size of a stamp needs no more.
        item.preferredPeakBitRate = 800_000
        item.preferredMaximumResolution = CGSize(width: 640, height: 360)
        player.replaceCurrentItem(with: item)
        if player.isMuted { MutedPreviewAudio.prepare() }
        player.play()
        // Shown once frames move; given up on after 12 s.
        for _ in 0..<48 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, generation == current else { return }
            if item.status == .failed { stop(); return }
            if player.timeControlStatus == .playing, item.currentTime().seconds > 0.1 || !item.loadedTimeRanges.isEmpty {
                showing = true
                return
            }
        }
        stop()
    }

    func stop() {
        generation += 1
        showing = false
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

private struct LiveChannelPreviewLayer: UIViewRepresentable {
    let player: AVPlayer
    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Host, context: Context) { view.playerLayer.player = player }
    static func dismantleUIView(_ view: Host, coordinator: ()) { view.playerLayer.player = nil }
}
#endif

#if os(iOS)
/// A long press on a channel of a playlist shows its live picture over Play and the heart (#3843), as APTV does.
struct ChannelPreviewMenu: ViewModifier {
    let channel: Channel
    let enabled: Bool
    let play: () -> Void
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        if enabled && LiveChannelPreview.previews(channel.url) {
            content.contextMenu {
                Button(action: play) { Label(L10n.text("Play"), menuIcon: "play.fill") }
                // On the Favorites page: Pin to Top and the folders.
                FavoriteShelfMenuItems(item: .live(channel))
                let favorite = store.isFavorite(channel)
                Button { store.toggleFavorite(channel) } label: {
                    Label(favorite ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name),
                          systemImage: favorite ? "heart.slash" : "heart")
                }
                ChannelLineMenuItems(channel: channel)
            } preview: {
                ZStack {
                    ChannelLogo(channel: channel, size: 64)
                    // The line the player would start on: Check Lines may have hidden the channel's own.
                    LiveChannelPreview(channel: LiveLineCheck.firstLine(of: channel))
                }
                .frame(width: 320, height: 180)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
            }
        } else if enabled {
            content.contextMenu {
                // On the Favorites page: Pin to Top and the folders, as in the preview menu above. Without
                // them a channel AVPlayer cannot preview (a Douyin FLV room, #7593) could not be filed.
                FavoriteShelfMenuItems(item: .live(channel))
                ChannelLineMenuItems(channel: channel)
            }
        } else {
            content
        }
    }
}
#endif
