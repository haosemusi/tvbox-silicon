import SwiftUI
import AVKit
import TVCore
import UniformTypeIdentifiers

@MainActor @Observable final class CatalogDanmakuModel: NSObject {
    private(set) var comments: [CatalogDanmakuComment] = []
    private(set) var track = ""
    private(set) var revision = UUID()
    var offset = 0.0
    /// The matched service's timing correction for this file; the viewer's `offset` remains separate.
    private(set) var automaticShift = 0.0
    var enabled = UserDefaults.standard.object(forKey: "danmakuEnabled") == nil ? true : UserDefaults.standard.bool(forKey: "danmakuEnabled") {
        didSet {
            guard enabled != oldValue, !synchronizingPreferences else { return }
            UserDefaults.standard.set(enabled, forKey: "danmakuEnabled")
            if !enabled { cancelAutomatic() }
            else if comments.isEmpty { resumeAutomatic() }
        }
    }
    var automatic = UserDefaults.standard.object(forKey: DanmakuService.automaticKey) == nil ? true : UserDefaults.standard.bool(forKey: DanmakuService.automaticKey) {
        didSet {
            guard automatic != oldValue, !synchronizingPreferences else { return }
            UserDefaults.standard.set(automatic, forKey: DanmakuService.automaticKey)
            if automatic || (nativeURL != nil && comments.isEmpty && nativeComments.isEmpty) { resumeAutomatic() }
            else { cancelAutomatic() }
        }
    }
    /// Applies to every track, Bilibili's own and live rooms included; the player's danmaku menu sets it too.
    var opacity = UserDefaults.standard.object(forKey: DanmakuStyle.opacityKey) as? Double ?? DanmakuStyle.standardOpacity {
        didSet { if opacity != oldValue { UserDefaults.standard.set(opacity, forKey: DanmakuStyle.opacityKey) } }
    }
    var fontSize = UserDefaults.standard.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize {
        didSet { if fontSize != oldValue { UserDefaults.standard.set(fontSize, forKey: DanmakuStyle.fontSizeKey) } }
    }
    private var generation = UUID()
    private var automaticTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var automaticContext: PlaybackHistoryContext?
    private var nativeURL: URL?
    private var nativeComments: [Danmaku] = []
    private var allowsAutomatic = true
    private var manuallySelected = false
    private var selectedOverridesSource = false
    @ObservationIgnored private var currentResolver: DanmakuResolver?
    @ObservationIgnored private var synchronizingPreferences = false
    @ObservationIgnored private var preferences = Preferences.load()
    @ObservationIgnored private var preferencesTask: Task<Void, Never>?
    @ObservationIgnored private var retriesSavedPreferences = false
    private(set) var automaticState = "idle"
    private(set) var source = ""
    private(set) var fromCache = false
    var context: PlaybackHistoryContext? { automaticContext }
    var commentCount: Int { comments.isEmpty ? nativeComments.count : comments.count }
    /// Native source comments remain the default; an explicit service/platform or manual track takes priority.
    var overridesSourceComments: Bool { !comments.isEmpty && (manuallySelected || selectedOverridesSource) }

    private struct Preferences: Equatable {
        /// In the order automatic matching asks them (#1408); the first is the one the settings call the server.
        let servers: [String]
        var server: String { servers[0] }
        let preferredSource: DanmakuProvider
        let automatic: Bool
        let priority: DanmakuPriority
        let dmkuServer: String
        let officialLookup: Bool
        static func load() -> Self {
            let defaults = UserDefaults.standard
            return Self(servers: DanmakuService.servers(), preferredSource: DanmakuService.preferredSource(),
                        automatic: defaults.object(forKey: DanmakuService.automaticKey) == nil || defaults.bool(forKey: DanmakuService.automaticKey),
                        priority: DanmakuService.priority(defaults: defaults),
                        dmkuServer: defaults.string(forKey: "danmakuDmkuServer") ?? "https://dmku.hls.one/",
                        officialLookup: defaults.object(forKey: DanmakuService.officialLookupKey) == nil || defaults.bool(forKey: DanmakuService.officialLookupKey))
        }
        func resolver(server: String? = nil) -> DanmakuResolver {
            DanmakuResolver(dandanServer: server ?? self.server,
                            dmkuServer: URL(string: dmkuServer) ?? URL(string: "https://dmku.hls.one/")!,
                            officialLookup: officialLookup, preferredSource: preferredSource)
        }
        func chain() -> DanmakuChain { DanmakuChain(servers.map { resolver(server: $0) }) }
    }

    override init() {
        super.init()
        // Selector observers are weak: Settings must not keep a closed playback session alive.
        NotificationCenter.default.addObserver(self, selector: #selector(serviceChanged), name: DanmakuService.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    @objc nonisolated private func serviceChanged() {
        Task { @MainActor [weak self] in self?.schedulePreferencesRefresh(retry: true) }
    }
    @objc nonisolated private func defaultsChanged() {
        Task { @MainActor [weak self] in self?.schedulePreferencesRefresh() }
    }
    private func schedulePreferencesRefresh(retry: Bool = false) {
        retriesSavedPreferences = retriesSavedPreferences || retry
        preferencesTask?.cancel()
        // Saving updates several keys and posts a service notification. Treat that as one change.
        preferencesTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            let retry = self.retriesSavedPreferences
            self.retriesSavedPreferences = false; self.preferencesTask = nil
            self.refreshPreferences(retry: retry)
        }
    }
    private func refreshPreferences(retry: Bool = false) {
        let defaults = UserDefaults.standard
        let updated = Preferences.load(), previous = preferences
        preferences = updated
        let wasEnabled = enabled
        synchronizingPreferences = true
        enabled = defaults.object(forKey: "danmakuEnabled") == nil || defaults.bool(forKey: "danmakuEnabled")
        automatic = updated.automatic
        opacity = defaults.object(forKey: DanmakuStyle.opacityKey) as? Double ?? DanmakuStyle.standardOpacity
        fontSize = defaults.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize
        synchronizingPreferences = false
        let serviceChanged = updated.servers != previous.servers || updated.preferredSource != previous.preferredSource
            || updated.dmkuServer != previous.dmkuServer || updated.officialLookup != previous.officialLookup
        let priorityChanged = updated.priority != previous.priority
        if serviceChanged || (retry && automatic) || (priorityChanged && !manuallySelected) {
            cancelAutomatic()
            if retry, let context = automaticContext {
                let chain = updated.chain()
                chain.forget(context); chain.forgetUnreachableServers()
            }
            resetComments(); resumeAutomatic()
        } else if (wasEnabled && !enabled) || (previous.automatic && !automatic) {
            // Only when one was just switched off: any other key changing (a display setting, a system write) must
            // not cancel an episode being loaded by hand while matching is off, or reset its state to idle.
            cancelAutomatic()
            if enabled, nativeURL != nil, comments.isEmpty, nativeComments.isEmpty { resumeAutomatic() }
        } else if ((enabled && !wasEnabled) || (automatic && !previous.automatic)) && comments.isEmpty {
            resumeAutomatic()
        }
    }

    @ObservationIgnored private var renderedKey: String?
    @ObservationIgnored private var rendered: [Danmaku] = []
    var renderedRevision: String { "\(revision):\(automaticShift):\(offset)" }
    var renderedComments: [Danmaku] {
        if comments.isEmpty { return nativeComments }
        let key = renderedRevision
        if renderedKey != key {
            renderedKey = key
            rendered = comments.map { comment in
                Danmaku(time: max(0, comment.time + automaticShift + offset),
                    position: comment.mode == .top ? .top : comment.mode == .bottom ? .bottom : .scroll,
                    color: comment.color, text: comment.text)
            }
        }
        return rendered
    }

    /// What the video page's TMDB match says about the title (`DanmakuQuery.Hint`), read as matching starts.
    @ObservationIgnored private var hint: (@Sendable () async -> DanmakuQuery.Hint?)?
    /// The last one read: a show's next episode asks with it too (`prefetch`).
    @ObservationIgnored private var lastHint: DanmakuQuery.Hint?

    /// The names automatic matching asks for (`DanmakuQuery`), with the file's name for a server's match. A show
    /// picked by hand under its names as they were (before they were read) keeps them, so the pick is still followed.
    nonisolated static func matching(_ context: PlaybackHistoryContext, hint: DanmakuQuery.Hint?, chain: DanmakuChain) -> (context: PlaybackHistoryContext, lookup: DanmakuResolver.Lookup) {
        let query = DanmakuQuery(context, hint: hint)
        let asked = query.context(context)
        // A drive's folder may name no work ("Season 1"): then only the file's name is matched.
        let lookup = DanmakuResolver.Lookup(fileName: query.fileName, searchesTitle: context.sourceKey != CloudFiles.sourceKey || query.hasTitle)
        if asked != context, chain.hasPick(for: context), !chain.hasPick(for: asked) { return (context, lookup) }
        return (asked, lookup)
    }

    func startAutomatic(_ context: PlaybackHistoryContext?, nativeURL: URL? = nil, allowsAutomatic: Bool = true,
                        hint: (@Sendable () async -> DanmakuQuery.Hint?)? = nil) {
        cancelAutomatic()
        automaticContext = context
        self.nativeURL = nativeURL
        self.allowsAutomatic = allowsAutomatic
        self.hint = hint
        // Resolve using preferences now, including when an episode starts after Settings was changed.
        let settings = Preferences.load()
        preferences = settings
        synchronizingPreferences = true; automatic = settings.automatic; synchronizingPreferences = false
        #if DEBUG
        if QADanmaku.rate > 0 {
            nativeComments = QADanmaku.comments(rate: QADanmaku.rate)
            automaticShift = 0
            revision = UUID()
            return
        }
        #endif
        guard enabled, comments.isEmpty, context != nil || nativeURL != nil else { return }
        currentResolver = nil
        let active = generation
        automaticState = "searching"
        automaticTask = Task { [weak self] in
            do {
                let hinted = context == nil ? nil : await hint?()
                try Task.checkCancellation()
                let match = context.map { Self.matching($0, hint: hinted, chain: settings.chain()) }
                if let self {
                    guard self.generation == active else { return }
                    self.automaticContext = match?.context
                    self.lastHint = hinted
                } else { return }
                let result = try await Self.findTrack(allowsAutomatic ? match?.context : nil, nativeURL: nativeURL,
                                                      settings: settings, lookup: match?.lookup ?? .init())
                try Task.checkCancellation()
                guard let self, self.generation == active, self.enabled, Preferences.load() == settings else { return }
                self.nativeComments = []
                switch result {
                case .catalog(let result, let picked):
                    self.comments = result.comments
                    self.track = result.track; self.source = result.source; self.fromCache = result.cached
                    self.automaticShift = result.shift ?? 0
                    self.manuallySelected = picked; self.selectedOverridesSource = settings.priority == .appFirst
                    self.automaticState = result.state
                case .native(let comments):
                    self.nativeComments = comments
                    self.automaticShift = 0
                    self.automaticState = "loaded"
                case nil:
                    self.automaticShift = 0
                    self.automaticState = "idle"
                }
                self.offset = 0; self.revision = UUID()
                self.automaticTask = nil
            } catch {
                guard let self, self.generation == active else { return }
                // Optional overlay failures never interrupt video playback or show alerts.
                self.automaticState = error is CancellationError ? "idle" : "unavailable"
                self.automaticTask = nil
            }
        }
    }

    private enum Track {
        case catalog(AutomaticDanmakuResult, picked: Bool)
        case native([Danmaku])
    }

    private static func findTrack(_ context: PlaybackHistoryContext?, nativeURL: URL?, settings: Preferences,
                                  lookup: DanmakuResolver.Lookup, ticket: MediaCache.Ticket? = nil) async throws -> Track? {
        let ticket = ticket ?? MediaCache.shared.ticket()
        let chain = settings.chain()
        if let context, let track = chain.manualTrack(for: context) { return .catalog(track, picked: true) }
        // A deliberate per-show pick wins on later episodes, including with automatic matching off.
        if let context, chain.hasPick(for: context) {
            let picked = try await chain.resolve(context, ticket: ticket, savedOnly: true, lookup: lookup)
            if !picked.comments.isEmpty { return .catalog(picked, picked: true) }
        }
        var empty: AutomaticDanmakuResult?
        let track: Track? = try await settings.priority.firstAvailable(app: {
            guard settings.automatic, let context else { return nil }
            let result = try await chain.resolve(context, ticket: ticket, lookup: lookup)
            if !result.comments.isEmpty { return .catalog(result, picked: false) }
            empty = result
            return nil
        }, subscription: {
            if let nativeURL, let comments = await DanmakuSource.comments(for: nativeURL), !comments.isEmpty {
                return .native(comments)
            }
            try Task.checkCancellation()
            guard settings.automatic, let context,
                  let result = try await CatPawDanmaku.cachedComments(for: context, ticket: ticket) else { return nil }
            return .catalog(result, picked: false)
        })
        return track ?? empty.map { .catalog($0, picked: false) }
    }

    private func resumeAutomatic() {
        startAutomatic(automaticContext, nativeURL: nativeURL, allowsAutomatic: allowsAutomatic, hint: hint)
    }
    private func cancelAutomatic() {
        generation = UUID(); automaticTask?.cancel(); automaticTask = nil; prefetchTask?.cancel(); prefetchTask = nil; automaticState = "idle"
    }

    func prefetch(_ context: PlaybackHistoryContext?) {
        prefetchTask?.cancel()
        let settings = Preferences.load()
        guard let context, settings.automatic, enabled, allowsAutomatic else { return }
        let active = generation, ticket = MediaCache.shared.ticket()
        let automaticTask = automaticTask
        prefetchTask = Task { [weak self] in
            await automaticTask?.value
            guard !Task.isCancelled, self?.generation == active, self?.comments.isEmpty == false else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self?.generation == active, Preferences.load() == settings else { return }
            let (asked, lookup) = Self.matching(context, hint: self?.lastHint, chain: settings.chain())
            _ = try? await Self.findTrack(asked, nativeURL: nil, settings: settings, lookup: lookup, ticket: ticket)
        }
    }

    func retryAutomatic() {
        let chain = Preferences.load().chain()
        if let context = automaticContext { chain.forget(context); CatPawDanmaku.forget(context) }
        chain.forgetUnreachableServers()
        cancelAutomatic(); resetComments(); resumeAutomatic()
    }

    func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime, client: CatalogDanmakuClient, siblings: [CatalogDanmakuEpisode] = []) async throws {
        let settings = Preferences.load(), resolver = settings.resolver(server: client.server.absoluteString)
        let active = generation
        let comments = try await client.comments(episode)
        try Task.checkCancellation()
        guard generation == active, Preferences.load() == settings else { throw CancellationError() }
        guard !comments.isEmpty else { throw TVError.unsupported(L10n.text("No danmaku found. Try another title or server.")) }
        cancelAutomatic()
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0) } ?? MediaCache.shared.ticket()
        self.comments = comments; track = anime.title + " · " + episode.title
        let platform = episode.source.isEmpty ? anime.source : episode.source
        source = platform.isEmpty ? L10n.text("Danmaku Service") : episode.source.isEmpty ? anime.sourceTitle : episode.sourceTitle
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        automaticShift = 0
        cacheCurrent(resolver: resolver, ticket: ticket)
        if let context = automaticContext, !siblings.isEmpty, !resolver.isCustomServer {
            // The official server: saved as Dandanplay's, which is where automatic matching looks for (and first asks)
            // a title already matched there. Saved under the platform instead, the next episode searched again.
            resolver.remember(DanmakuMapping(provider: "dandan", title: context.videoName, year: context.year,
                tracks: siblings.map { DanmakuTrack(number: CatalogDanmakuMatcher.episodeNumber($0.title), title: $0.title, id: $0.id) }),
                for: context, ticket: ticket, picked: true)
        } else if let context = automaticContext, !siblings.isEmpty {
            let provider = DanmakuProvider(source: platform)
            let selectedTracks = siblings.filter { sibling in
                let siblingSource = sibling.source.isEmpty ? anime.source : sibling.source
                return provider == .automatic ? siblingSource == platform : DanmakuProvider(source: siblingSource) == provider
            }
            resolver.remember(DanmakuMapping(provider: provider == .automatic ? platform : provider.rawValue,
                title: context.videoName, year: context.year,
                tracks: selectedTracks.map { DanmakuTrack(number: $0.episodeNumber ?? CatalogDanmakuMatcher.episodeNumber($0.title),
                    title: $0.title, page: $0.url, id: $0.id, source: $0.source) }, animeID: anime.id, source: platform),
                for: context, ticket: ticket, picked: true)
        }
        if let context = automaticContext, !siblings.isEmpty {
            // Picked on this server: one picked on another before no longer goes first (`DanmakuChain`).
            for other in settings.chain().resolvers where other.dandanServer != resolver.dandanServer { other.forgetPick(context) }
        }
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }

    /// Comments for an episode page the viewer pasted, from `server` (#1089).
    func load(page: String, server: String) async throws {
        let settings = Preferences.load(), resolver = settings.resolver(server: server)
        let active = generation
        let result = try await resolver.comments(page: page)
        try Task.checkCancellation()
        guard generation == active, Preferences.load() == settings else { throw CancellationError() }
        guard !result.comments.isEmpty else { throw TVError.unsupported(L10n.text("No comments were found for this link.")) }
        cancelAutomatic()
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0) } ?? MediaCache.shared.ticket()
        comments = result.comments; track = result.track; source = result.source
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        automaticShift = result.shift ?? 0
        cacheCurrent(resolver: resolver, ticket: ticket)
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }

    func clear(keepingContext: Bool = false) {
        cancelAutomatic()
        let native = keepingContext ? nativeComments : []
        if keepingContext, let context = automaticContext {
            // Cleared by hand: the show's next episodes no longer follow the pick either, on any server.
            let chain = Preferences.load().chain()
            chain.forget(context); chain.forgetPick(context)
            CatPawDanmaku.forget(context)
            currentResolver?.forget(context); currentResolver?.forgetPick(context)
        }
        if !keepingContext { automaticContext = nil; nativeURL = nil; allowsAutomatic = true }
        resetComments()
        nativeComments = native
    }
    private func resetComments() {
        comments = []; nativeComments = []; track = ""; source = ""; fromCache = false; offset = 0; automaticShift = 0; revision = UUID()
        manuallySelected = false; selectedOverridesSource = false; currentResolver = nil
    }

    func importFile(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= CatalogDanmakuParser.maximumBytes else { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
        let parsed = try CatalogDanmakuParser.parse(Data(contentsOf: url, options: .mappedIfSafe))
        guard !parsed.isEmpty else { throw TVError.unsupported(L10n.text("No matching episode has comments.")) }
        cancelAutomatic()
        comments = parsed; track = url.deletingPathExtension().lastPathComponent
        source = L10n.text("Imported file"); fromCache = false; manuallySelected = true; selectedOverridesSource = true; automaticShift = 0
        let resolver = Preferences.load().resolver(); currentResolver = resolver; cacheCurrent(resolver: resolver)
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }
    private func cacheCurrent(resolver: DanmakuResolver, ticket: MediaCache.Ticket? = nil) {
        guard let context = automaticContext, !comments.isEmpty else { return }
        resolver.cache(AutomaticDanmakuResult(comments: comments, track: track, source: source,
                       shift: automaticShift == 0 ? nil : automaticShift, state: "loaded", manuallySelected: true),
                       for: context, ticket: ticket ?? MediaCache.shared.ticket())
    }
}

enum PlayerDanmakuPanel: String, Identifiable {
    case search, settings
    var id: String { rawValue }
}

/// The player opens search and settings separately. The combined panel is also used by QA.
struct CatalogDanmakuSettingsView: View {
    let model: CatalogDanmakuModel
    let channelName: String
    var panel: PlayerDanmakuPanel? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DanmakuService.serverKey) private var server = CatalogDanmakuClient.defaultServer
    @AppStorage(DanmakuService.preferredSourceKey) private var preferredSource = ""
    @State private var keyword = ""
    @AppStorage(DanmakuService.officialLookupKey) private var officialLookup = true
    @State private var officialPages: [CatalogDanmakuAnime: [CatalogDanmakuEpisode]] = [:]
    @State private var animes: [CatalogDanmakuAnime] = []
    @State private var episodes: [CatalogDanmakuEpisode] = []
    @State private var selectedAnime: CatalogDanmakuAnime?
    @State private var busy = false
    @State private var searched = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var workGeneration = UUID()
    @State private var showsImporter = false
    /// The servers in Settings, and the one searched here (#1408).
    @State private var servers = DanmakuService.servers()
    @State private var searchServer = DanmakuService.servers()[0]
    @State private var link = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    if panel != .search {
                        #if !os(tvOS)
                        DanmakuServiceSettings()
                        #endif
                        Section {
                            Text(status).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("danmaku.status")
                            Button(L10n.text("Retry automatic matching")) { cancelWork(); model.retryAutomatic() }.disabled(model.context == nil)
                            if !model.track.isEmpty {
                                Text(model.track).font(.subheadline)
                                Text(model.source + (model.fromCache ? " · " + L10n.text("From local cache") : "")).font(.caption).foregroundStyle(.secondary)
                                Text(L10n.text("Loaded %lld comments", model.comments.count)).foregroundStyle(.secondary)
                                #if os(tvOS)
                                Text(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                                #else
                                Stepper(value: $model.offset, in: -300...300, step: 0.5) {
                                    Text(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                                }
                                #endif
                                // In an iOS Form a row whose HStack holds several Buttons is one tappable row:
                                // tapping any of them fired every Button in it, so a single tap added both 5 s and
                                // 0.5 s (+/-5.5 s) instead of the one pressed (#6882). Borderless gives each Button
                                // its own hit target and keeps its accent colour; the TV and the Mac never merged them.
                                HStack {
                                    Button(L10n.text("Advance 5 s")) { shift(by: -5) }
                                    Button(L10n.text("Advance 0.5 s")) { shift(by: -0.5) }
                                }
                                #if os(iOS)
                                .buttonStyle(.borderless)
                                #endif
                                HStack {
                                    Button(L10n.text("Delay 0.5 s")) { shift(by: 0.5) }
                                    Button(L10n.text("Delay 5 s")) { shift(by: 5) }
                                    Button(L10n.text("Reset Timing")) { model.offset = 0 }.disabled(model.offset == 0)
                                }
                                #if os(iOS)
                                .buttonStyle(.borderless)
                                #endif
                                Text(L10n.text("A positive offset shows comments later. Playback controls stay available."))
                                    .font(.caption).foregroundStyle(.secondary)
                                Button(L10n.text("Clear Danmaku"), role: .destructive) { cancelWork(); model.clear(keepingContext: true) }
                            }
                        } header: { Text(L10n.text("Current Danmaku")) }
                    }
                    if panel != .settings {
                        Section {
                            if servers.count > 1 {
                                #if os(tvOS)
                                // A form Picker pushes its own selection list on the TV, and pushing one over
                                // the player's controls closed the whole overlay mid-choice (#3647). A row that
                                // steps through the servers in place, as Settings > Danmaku does, stays put.
                                Button {
                                    searchServer = servers[((servers.firstIndex(of: searchServer) ?? 0) + 1) % servers.count]
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(L10n.text("Search On"))
                                        Text(DanmakuService.title(for: searchServer)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityIdentifier("danmaku.searchServer")
                                #else
                                Picker(L10n.text("Search On"), selection: $searchServer) {
                                    ForEach(servers, id: \.self) { Text(DanmakuService.title(for: $0)).tag($0) }
                                }
                                .accessibilityIdentifier("danmaku.searchServer")
                                #endif
                            }
                            #if os(tvOS)
                            // On tvOS the row focuses as a unit, so the field never got its own focus and the
                            // pre-filled title could not be edited — only the Search button worked (#3427).
                            // Separate rows so focus can land on the field itself.
                            TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                            Button(L10n.text("Search")) { search() }.disabled(busy || keyword.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("danmaku.search")
                            #else
                            HStack {
                                TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                                Button(L10n.text("Search")) { search() }.disabled(busy || keyword.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("danmaku.search")
                            }
                            #endif
                            if busy { ProgressView(L10n.text("Loading…")) }
                            if let error { Text(error).foregroundStyle(.red).font(.callout) }
                            if let anime = selectedAnime {
                                Button(L10n.text("Back to search results")) { cancelWork(); selectedAnime = nil; episodes = []; error = nil }
                                Text(anime.title).font(.headline)
                                Text(animeDetails(anime)).font(.caption).foregroundStyle(.secondary)
                                ForEach(episodes, id: \.self) { episode in
                                    Button { load(episode, anime: anime) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(episode.title)
                                            if !episode.source.isEmpty { Text(episode.sourceTitle).font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }
                                    .disabled(busy).accessibilityIdentifier("danmaku.episode." + episode.id).id(episode.id)
                                }
                            } else {
                                ForEach(animes, id: \.self) { anime in
                                    Button { select(anime) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(anime.title)
                                            Text(animeDetails(anime)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.disabled(busy).accessibilityIdentifier("danmaku.anime." + anime.id)
                                }
                                if searched && animes.isEmpty && !busy && error == nil {
                                    Text(L10n.text("No danmaku found. Try another title or server.")).foregroundStyle(.secondary)
                                }
                            }
                        } header: { if panel == nil { Text(L10n.text("Find Danmaku")) } }
                          footer: { Text(L10n.text("Search sends the title to the selected service. With official lookup enabled, built-in search also checks the iQIYI catalog if no results are found. Choose the season and episode.")) }
                        Section {
                            TextField(L10n.text("Episode page address"), text: $link)
                                .autocorrectionDisabled()
                                #if !os(macOS)
                                .textInputAutocapitalization(.never).keyboardType(.URL)
                                #endif
                                .onSubmit { loadLink() }
                                .accessibilityIdentifier("danmaku.link")
                            Button(L10n.text("Load from Link")) { loadLink() }
                                .disabled(busy || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .accessibilityIdentifier("danmaku.link.load")
                        } header: { Text(L10n.text("Episode Link")) }
                          footer: { Text(L10n.text("Paste the episode's page from iQIYI, Tencent Video, Youku, Mango TV or Bilibili. The link is sent to the selected danmaku service to fetch its comments.")) }
                        #if !os(tvOS)
                        Section {
                            Button(L10n.text("Import Danmaku File")) { showsImporter = true }.disabled(busy)
                        } footer: { Text(L10n.text("Import Bilibili XML or Dandanplay JSON from Files. Imported comments do not require a network connection.")) }
                        #endif
                    }
                }
                // Grouped forms scroll on Mac, including a show with thousands of episodes.
                .formStyle(.grouped)
                #if os(tvOS)
                // Keep the focused row's plate and label inside the margins in the full-width QA panel.
                .safeAreaPadding(.horizontal, 60)
                #endif
                .navigationTitle(L10n.text(panel == .search ? "Find Danmaku" : panel == .settings ? "Danmaku Settings" : "Danmaku"))
                #if !os(tvOS)
                // The remote's Back closes it on Apple TV.
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
                #endif
                #if DEBUG
                .task {
                    let pick = UserDefaults.standard.integer(forKey: "qaDanmakuSearch")
                    guard pick > 0 else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    search(); await work?.value
                    guard animes.indices.contains(pick - 1) else { return }
                    select(animes[pick - 1]); await work?.value
                    try? await Task.sleep(for: .seconds(1))
                    if let last = episodes.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 500, idealHeight: 640)
        #endif
        .onAppear { keyword = CatalogDanmakuMatcher.withoutReleaseNotes(channelName.components(separatedBy: " · ").first ?? channelName) }
        .onDisappear { cancelWork() }
        .onChange(of: server) { _, _ in resetSearch() }
        .onChange(of: officialLookup) { _, _ in resetSearch() }
        .onChange(of: preferredSource) { _, _ in resetSearch() }
        .onChange(of: searchServer) { _, selected in
            // A server picked for this search becomes the first one asked for the shows that follow, including
            // automatic matching, until another is picked here or in Settings.
            try? DanmakuService.prefer(selected)
            resetSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers()
            if !servers.contains(searchServer) { searchServer = servers[0] }
            resetSearch()
        }
        #if !os(tvOS)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.xml, .json]) { result in
            do { try model.importFile(result.get()); dismiss() }
            catch { self.error = error.localizedDescription }
        }
        #endif
    }

    private var status: String {
        switch model.automaticState {
        case "searching": L10n.text("Finding matching danmaku…")
        case "loaded": L10n.text("Loaded %lld comments", model.commentCount)
        case "unmatched": L10n.text("No matching episode has comments.")
        case "unavailable": L10n.text("Danmaku services are temporarily unavailable. Video playback is unaffected.")
        default: L10n.text("Automatic matching is idle.")
        }
    }
    private var source: DanmakuProvider { DanmakuProvider(rawValue: preferredSource) ?? .automatic }
    private func animeDetails(_ anime: CatalogDanmakuAnime) -> String {
        let platform = anime.source.isEmpty ? L10n.text("Unknown Source") : anime.sourceTitle
        return ([platform, anime.year ?? L10n.text("Unknown Year"), anime.type]).filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func shift(by seconds: Double) { model.offset = min(300, max(-300, model.offset + seconds)) }
    private func cancelWork() { workGeneration = UUID(); work?.cancel(); work = nil; busy = false }
    private func resetSearch() {
        cancelWork(); animes = []; officialPages = [:]; episodes = []; selectedAnime = nil; searched = false; error = nil
    }
    private func perform(onSuccess: (@MainActor () -> Void)? = nil, _ operation: @escaping @MainActor () async throws -> Void) {
        cancelWork(); busy = true; error = nil
        let active = workGeneration
        work = Task { @MainActor in
            defer { if workGeneration == active { busy = false; work = nil } }
            do {
                try Task.checkCancellation()
                try await operation()
                if !Task.isCancelled, workGeneration == active { onSuccess?() }
            } catch {
                if !Task.isCancelled, workGeneration == active, !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                    self.error = error.localizedDescription
                }
            }
        }
    }
    private func search() {
        guard !busy else { return }
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        selectedAnime = nil; episodes = []; animes = []; officialPages = [:]; searched = true
        let address = searchServer, source = source
        perform {
            let results = try await CatalogDanmakuClient(address: address)
                .manualSearch(query, source: source, officialLookup: officialLookup)
            try Task.checkCancellation()
            officialPages = results.pages
            animes = results.shows
        }
    }
    private func select(_ anime: CatalogDanmakuAnime) {
        if let pages = officialPages[anime] {
            episodes = pages
            selectedAnime = anime
            return
        }
        let address = searchServer
        perform {
            let results = try await CatalogDanmakuClient(address: address).episodes(anime)
            try Task.checkCancellation(); episodes = results; selectedAnime = anime
            if results.isEmpty { error = L10n.text("No danmaku found. Try another title or server.") }
        }
    }
    private func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime) {
        let address = searchServer
        perform(onSuccess: { dismiss() }) {
            if officialPages[anime] != nil, let page = episode.url {
                try await model.load(page: page.absoluteString, server: address)
            } else {
                try await model.load(episode, anime: anime, client: CatalogDanmakuClient(address: address), siblings: episodes)
            }
        }
    }
    private func loadLink() {
        guard !busy else { return }
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines), server = searchServer
        guard !text.isEmpty else { return }
        perform(onSuccess: { dismiss() }) { try await model.load(page: text, server: server) }
    }
}
