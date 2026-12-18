import AVFoundation
import SwiftUI
import TVCore

/// A built-in live platform: its areas as chips over a grid of rooms, like the platform's own live
/// home, more rooms as the grid scrolls, and its search.
struct LivePlatformView: View {
    let platform: LivePlatform
    var initialQuery = ""
    private let fixedArea: LiveArea?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [LiveAreaGroup] = []
    @State private var groupID: String?
    @State private var area: LiveArea?
    @State private var rooms: [LiveRoom] = []
    @State private var page = 0
    @State private var exhausted = false
    @State private var loader: Task<Void, Never>?
    @State private var error: String?
    @State private var query = ""
    /// Read again on appearing: Douyin becomes searchable once signed in. It starts as the platform is: iOS 26 leaves
    /// the search field's magnifying glass on the page, and on every page after it, when a field goes as its page opens (#893).
    @State private var searchable: Bool
    /// The plugin said it shows nothing until the viewer signs in (Kuaishou, Xiaohongshu).
    @State private var needsSignIn = false
    #if !os(tvOS)
    @State private var signInFlow: LivePluginLoginFlow?
    @State private var signingIn = false
    #endif
    @State private var qrPlan: LivePluginQRPlan?
    @State private var qrSignIn = false
    /// The plugin's recommendations, fetched with the categories and reused when switching filters.
    @State private var feed: LivePluginCatalog.HomeFeed?
    @State private var deviceCode = false
    @State private var deviceSignIn = false
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedGroup: LiveAreaGroup? { groups.first { $0.id == groupID } }

    init(platform: LivePlatform, initialQuery: String = "", fixedArea: LiveArea? = nil) {
        self.platform = platform
        self.initialQuery = initialQuery
        self.fixedArea = fixedArea
        _searchable = State(initialValue: platform.searchable)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if trimmed.isEmpty { browse } else { LiveRoomSearch(platform: platform, query: trimmed) }
            }.pageContainer()
        }
        .screenBackdrop()
        .liveSearchable(fixedArea == nil && searchable, text: $query, prompt: L10n.text("Search %@", platform.name))
        .screenTitle(fixedArea?.name ?? platform.name)
        #if os(iOS)
        .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
        #endif
        .onAppear { searchable = platform.searchable }
        #if os(macOS)
        .toolbar { Button { reload() } label: { Image(systemName: "arrow.clockwise") }.disabled(loader != nil).accessibilityLabel(L10n.text("Refresh")) }
        #endif
        .refreshable { await refresh() }
        .task {
            if query.isEmpty, !initialQuery.isEmpty { query = initialQuery }
            if groups.isEmpty, area == nil, !exhausted, error == nil { reload() }
            else if page == 0, error == nil { more() }
        }
        .onDisappear { loader?.cancel(); loader = nil }
        #if !os(tvOS)
        .sheet(isPresented: $signingIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let signInFlow { LivePluginWebSignIn(plugin: plugin, flow: signInFlow) }
        }
        .sheet(isPresented: $qrSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let qrPlan {
                LivePluginQRPage(plugin: plugin, plan: qrPlan, useWebPage: signInFlow == nil ? nil : { signingIn = true })
            }
        }
        .sheet(isPresented: $deviceSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed) { LivePluginDevicePage(plugin: plugin) }
        }
        #else
        .navigationDestination(isPresented: $deviceSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed) { LivePluginDevicePage(plugin: plugin) }
        }
        // A page, not a sheet: sheets over a pushed page hang on tvOS 27.
        .navigationDestination(isPresented: $qrSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let qrPlan { LivePluginQRPage(plugin: plugin, plan: qrPlan) }
        }
        #endif
        // Signed in (here or in Settings): show the rooms.
        .onReceive(NotificationCenter.default.publisher(for: LivePluginAccounts.changed).receive(on: RunLoop.main)) { note in
            if needsSignIn, note.object as? String == platform.plugin { reload() }
        }
    }

    private var areaPinScope: String { PinnedTabs.scope(kind: "livePlatform", owner: platform.id) }
    @ViewBuilder private var browse: some View {
        if platform.account == "douyin" && !searchable { DouyinSignInBanner() }
        if fixedArea == nil { filters }
        if let error {
            #if !os(tvOS)
            if needsSignIn, signInFlow != nil || qrPlan != nil || deviceCode {
                // The Mac has no camera app to hand: the code first. A phone can't scan its own screen: the page first.
                EmptyPage(symbol: "person.crop.circle.badge.exclamationmark", title: L10n.text("Sign In to %@", platform.name),
                          message: L10n.text("%@ shows its live rooms once you sign in. The sign-in stays on this device.", platform.name),
                          action: L10n.text("Sign In"), actionSymbol: "person.crop.circle", perform: {
                              if deviceCode { deviceSignIn = true; return }
                              #if os(macOS)
                              if qrPlan != nil { qrSignIn = true } else { signingIn = true }
                              #else
                              if signInFlow != nil { signingIn = true } else { qrSignIn = true }
                              #endif
                          }) { EmptyView() }
                    .padding(.vertical, 24)
            } else {
                failure(error)
            }
            #else
            if needsSignIn, qrPlan != nil || deviceCode {
                EmptyPage(symbol: "person.crop.circle.badge.exclamationmark", title: L10n.text("Sign In to %@", platform.name),
                          message: L10n.text("%@ shows its live rooms once you sign in. The sign-in stays on this device.", platform.name),
                          action: deviceCode ? L10n.text("Sign In") : L10n.text("Sign In by QR Code"), actionSymbol: "qrcode",
                          perform: { if deviceCode { deviceSignIn = true } else { qrSignIn = true } }) { EmptyView() }
                    .padding(.vertical, 24).tvFocusSection()
            } else {
                failure(error)
            }
            #endif
        }
        if let feed, let area, LiveCatalog.isHome(area), feed.sections.count > 1 || !feed.banners.isEmpty {
            LiveHomeFeedView(feed: feed, areas: groups.flatMap(\.areas)) { value in
                if let group = groups.first(where: { $0.areas.contains(value) }) { select(value, in: group) }
            }
        } else {
            LiveRoomGrid(rooms: rooms) { room in if room.id == rooms.last?.id { more() } }
        }
        if loader != nil && rooms.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
        if loader == nil && error == nil && rooms.isEmpty && (page > 0 || (exhausted && area == nil)) {
            EmptyResults(symbol: "dot.radiowaves.left.and.right", title: L10n.text("No Live Rooms"))
        }
    }

    @ViewBuilder private var filters: some View {
        if groups.isEmpty && loader != nil {
            ChipSkeletonRow()
        } else if groups.count > 1 || (selectedGroup?.areas.count ?? 0) > 1 {
            VStack(alignment: .leading, spacing: 4) {
                if groups.count > 1 {
                    filterRow(scrollTo: groupID) {
                        ForEach(store.pinnedTabs.arrange(groups, scope: areaPinScope, id: \.id)) { group in
                            let pinned = store.pinnedTabs.contains(scope: areaPinScope, id: group.id)
                            Chip(title: ContentText.display(group.name), selected: group.id == groupID, symbol: pinned ? "pin.fill" : nil) {
                                if group.id != groupID, let first = defaultArea(in: group) { select(first, in: group) }
                            }
                            .id(group.id)
                            .pinTabMenu(pinned: pinned) {
                                store.pinnedTabs.toggle(scope: areaPinScope, id: group.id)
                                if !pinned, group.id != groupID, let first = defaultArea(in: group) { select(first, in: group) }
                            }
                        }
                    }
                }
                if let group = selectedGroup, group.areas.count > 1 {
                    subcategoryRow(group)
                }
            }
        }
    }

    private func filterRow<Content: View>(scrollTo: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        ChipRow(scrollTo: scrollTo) {
            GlassGroup(spacing: 8) {
                LazyHStack(spacing: 8) { content() }
            }.padding(.vertical, 4)
        }.tvFocusSection()
    }

    private func subcategoryRow(_ group: LiveAreaGroup) -> some View {
        let listTitle = L10n.text("All Categories")
        let scope = subcategoryPinScope(group)
        return HStack(spacing: 10) {
            ScrollViewReader { proxy in
                filterRow {
                    ForEach(store.pinnedTabs.arrange(group.areas, scope: scope, id: \.id)) { value in
                        let pinned = store.pinnedTabs.contains(scope: scope, id: value.id)
                        Chip(title: ContentText.display(value.name), selected: value == area, symbol: pinned ? "pin.fill" : nil) { select(value, in: group) }
                            .id(value.id)
                            .pinTabMenu(pinned: pinned) {
                                store.pinnedTabs.toggle(scope: scope, id: value.id)
                                if !pinned { select(value, in: group) }
                            }
                    }
                }
                #if os(tvOS)
                .clipped() // Keep the scrolling chips clear of the fixed button.
                #endif
                .onAppear { if let area { proxy.scrollTo(area.id) } }
                .onChange(of: area?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }
            .id(group.id)
            .frame(maxWidth: .infinity)

            RouteLink {
                LiveSubcategoryPicker(platform: platform, group: group, selection: area?.id) { select($0, in: group) }
            } label: {
                Label(listTitle, systemImage: "list.bullet").labelStyle(.iconOnly)
            }
            .controlButton()
            .accessibilityLabel(listTitle).help(listTitle)
            .accessibilityIdentifier("live.subcategories.open")
        }
        .tvFocusSection()
    }

    private func failure(_ error: String) -> some View {
        let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
        return ErrorState(title: L10n.text("Unable to Load Channels"), message: shown.message,
                   details: shown.details, retry: { reload() }, goBack: { dismiss() }, busy: loader != nil)
            .padding(.vertical, 24).tvFocusSection()
    }

    /// Shows `error`, and whether signing in to the plugin's platform would help.
    private func show(_ error: Error) async {
        let code = (error as? LivePluginError)?.code
        needsSignIn = platform.plugin != nil && (code == "AUTH_REQUIRED" || code == "AUTH_EXPIRED")
        #if !os(tvOS)
        if needsSignIn, signInFlow == nil, let id = platform.plugin { signInFlow = await LivePlugins.shared.loginFlow(id) }
        #endif
        if needsSignIn, qrPlan == nil, let id = platform.plugin { qrPlan = await LivePlugins.shared.qrLogin(id) }
        if needsSignIn, !deviceCode, let id = platform.plugin { deviceCode = await LivePlugins.shared.signsInByDeviceCode(id) }
        self.error = ErrorPresentation.reason(for: error)
    }

    private func reload() {
        loader?.cancel(); loader = nil
        groups = []; groupID = nil; area = fixedArea; rooms = []; page = 0; exhausted = false; error = nil; needsSignIn = false; feed = nil
        if fixedArea != nil { more(); return }
        loader = Task {
            do {
                let listing = try await LiveCatalog.browse(platform)
                guard !Task.isCancelled else { return }
                groups = listing.groups; feed = listing.feed
                var group = store.pinnedTabs.firstPinned(groups, scope: areaPinScope, id: \.id) ?? groups.first
                var chosen = group.flatMap(defaultArea(in:))
                #if DEBUG
                // `-qaLiveArea <name>` opens that area, for screenshots.
                if let name = UserDefaults.standard.string(forKey: "qaLiveArea"),
                   let match = groups.first(where: { $0.name == name || $0.areas.contains { $0.name == name } }) {
                    group = match
                    chosen = match.areas.first { $0.name == name } ?? defaultArea(in: match)
                }
                #endif
                loader = nil
                if let group, let chosen { select(chosen, in: group) } else { exhausted = true }
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) areas", error)
                await show(error); loader = nil
            }
        }
    }

    /// Pulling the page down reloads everything, and keeps the spinner up until the area's first page arrives.
    private func refresh() async {
        reload()
        for _ in 0..<3 {
            guard let task = loader else { return }
            await task.value
            if loader == nil { return }
        }
    }

    private func select(_ value: LiveArea, in group: LiveAreaGroup) {
        guard group.id != groupID || value != area else { return }
        loader?.cancel(); loader = nil
        groupID = group.id; area = value; rooms = []; page = 0; exhausted = false; error = nil
        if LiveCatalog.isHome(value) {
            var seen = Set<String>()
            rooms = (feed?.sections.flatMap(\.rooms) ?? []).filter { seen.insert($0.id).inserted }
            exhausted = true
            return
        }
        more()
    }

    private func subcategoryPinScope(_ group: LiveAreaGroup) -> String { areaPinScope + "|" + group.id }

    private func defaultArea(in group: LiveAreaGroup) -> LiveArea? {
        store.pinnedTabs.firstPinned(group.areas, scope: subcategoryPinScope(group), id: \.id)
            ?? group.areas.first { ["全部", "all", "全部直播"].contains($0.name.lowercased()) }
            ?? group.areas.first
    }

    /// The next page of the selected area.
    private func more() {
        guard loader == nil, !exhausted, let area else { return }
        let next = page + 1
        loader = Task {
            do {
                let found = try await LiveCatalog.rooms(platform, area: area, page: next)
                guard !Task.isCancelled else { return }
                var seen = Set(rooms.map(\.id))
                let fresh = found.filter { seen.insert($0.id).inserted }
                rooms += fresh; page = next
                // A page of only rooms already shown means the list has started over.
                if fresh.isEmpty { exhausted = true }
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) rooms page=\(next)", error)
                if rooms.isEmpty { await show(error) } else { exhausted = true }
            }
            loader = nil
        }
    }
}

/// The games or subcategories in one group, arranged to fit the available width.
private struct LiveSubcategoryPicker: View {
    let platform: LivePlatform
    let group: LiveAreaGroup
    let selection: String?
    let choose: (LiveArea) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedArea: String?
    #if os(tvOS)
    private let minimumWidth: CGFloat = 320, spacing: CGFloat = 16
    #elseif os(macOS)
    private let minimumWidth: CGFloat = 190, spacing: CGFloat = 10
    #else
    private let minimumWidth: CGFloat = 136, spacing: CGFloat = 10
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: spacing)], spacing: spacing) {
                    ForEach(group.areas) { area in
                        tile(area).id(area.id)
                    }
                }.pageContainer()
            }
            .defaultFocus($focusedArea, selection)
            .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
        }
        .screenBackdrop()
        .screenTitle(group.name)
        #if os(iOS)
        .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
        #endif
    }

    private func tile(_ area: LiveArea) -> some View {
        let selected = selection == area.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 0) {
            Button {
                choose(area)
                dismiss()
            } label: {
                Text(area.name)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .glassRow()
            .focused($focusedArea, equals: area.id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("live.subcategories.option.\(area.id)")

            LiveAreaHeartButton(favorite: FavoriteLiveArea(platform: platform, area: area))
        }
        .background(Color.primary.opacity(selected ? 0.09 : 0.045), in: shape)
        .overlay {
            if selected {
                shape.strokeBorder(Brand.accent.opacity(0.75), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }
}

private struct LiveAreaHeartButton: View {
    @Environment(Store.self) private var store
    let favorite: FavoriteLiveArea

    var body: some View {
        let saved = store.favorites.contains(favorite)
        let label = L10n.text(saved ? "Remove %@ from favorites" : "Add %@ to favorites", favorite.area.name)
        Button { store.favorites.toggle(favorite) } label: {
            Image(systemName: saved ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(saved ? Brand.rose : Color.primary.opacity(0.62))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityLabel(label).help(label)
        .accessibilityIdentifier("live.subcategories.favorite.\(favorite.area.id)")
    }
}

/// A plugin platform's home page: its banners in a row that scrolls sideways, then each section under its
/// title. A section whose category is among the platform's areas opens it from the title.
private struct LiveHomeFeedView: View {
    let feed: LivePluginCatalog.HomeFeed
    let areas: [LiveArea]
    let open: (LiveArea) -> Void

    var body: some View {
        if !feed.banners.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                    ForEach(feed.banners) { banner in LiveBannerCard(banner: banner) }
                }
                .padding(.vertical, Self.bleed)
            }
            .scrollClipDisabled()
            .tvFocusSection()
        }
        ForEach(feed.sections) { section in
            let target = section.more.flatMap { more in areas.first { $0.id == more.id } }
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: section.title, action: target.map { area in { open(area) } })
                // The category has the rest: two rows' worth here.
                LiveRoomGrid(rooms: target == nil ? section.rooms : Array(section.rooms.prefix(Self.preview)))
            }
            .tvFocusSection()
        }
    }

    private static var bleed: CGFloat {
        #if os(tvOS)
        24
        #else
        4
        #endif
    }
    private static var preview: Int {
        #if os(tvOS)
        8
        #else
        8
        #endif
    }
}

/// One banner of a platform's home page: its picture, wide, with the title over its foot. Opens the room.
private struct LiveBannerCard: View {
    @Environment(Store.self) private var store
    let banner: LivePluginCatalog.HomeFeed.Banner
    /// Set once the banner's own picture has loaded; until then, and when it never does, the room's cover shows.
    @State private var loaded: CGFloat?

    var body: some View {
        Button { if let room = banner.room { store.watch(room, as: room.channel) } } label: {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { PosterImage(url: banner.room?.cover, headers: [:]) }
                .overlay { PosterImage(url: banner.image, headers: [:], aspect: $loaded).opacity(loaded == nil ? 0 : 1) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(banner.title.isEmpty ? banner.room?.title ?? "" : banner.title).font(.headline).lineLimit(1)
                        let caption = banner.subtitle.isEmpty ? banner.room?.host ?? "" : banner.subtitle
                        if !caption.isEmpty { Text(caption).font(.caption).opacity(0.8).lineLimit(1) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                }
                .posterClip(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(width: Self.width)
        }
        .cardButton()
        .accessibilityLabel(banner.title)
    }

    private static var width: CGFloat {
        #if os(tvOS)
        760
        #elseif os(macOS)
        440
        #elseif os(iOS)
        Layout.isPad ? 440 : 300
        #else
        300
        #endif
    }
}

/// Search results for one platform, as a grid.
private struct LiveRoomSearch: View {
    let platform: LivePlatform
    let query: String
    @State private var rooms: [LiveRoom] = []
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Check your network connection and try again."))
                ErrorState(title: L10n.text("Search Failed"), message: shown.message,
                           details: shown.details, symbol: "exclamationmark.magnifyingglass")
                    .padding(.vertical, 24)
            } else if rooms.isEmpty {
                if searching { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
                else { EmptyResults.search(query) }
            } else {
                LiveRoomGrid(rooms: rooms)
            }
        }
        .task(id: query) {
            // The view is reused as query changes; drop the last keyword's rooms so they don't show as this
            // keyword's while the new search is debounced and in flight (as LiveSearchResults does below).
            searching = true; error = nil; rooms = []
            // Wait for the typing to pause.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            do { rooms = try await LiveCatalog.search(platform, keyword: query) }
            catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) search", error)
                self.error = ErrorPresentation.reason(for: error); rooms = []
            }
            if !Task.isCancelled { searching = false }
        }
    }
}

/// Tracks a room card's favorite context menu so the tap that ends it doesn't also open another room (#7324). SwiftUI
/// hands the outside tap both to the menu (dismissing it) and to the card underneath; on iPhone that made leaving the
/// favorite focus open the room instead. A tap is consumed while the menu is up, or just after it went down — the two
/// orders in which SwiftUI can deliver the menu's dismissal and the card's action.
struct MenuDismissGuard {
    var presented = false
    var dismissedAt: Date = .distantPast

    /// Whether this tap belongs to dismissing the menu rather than to the card.
    mutating func consumesTap(now: Date = Date()) -> Bool {
        if presented { presented = false; dismissedAt = now; return true }
        return now.timeIntervalSince(dismissedAt) < 0.35
    }
}

struct LiveRoomGrid: View {
    let rooms: [LiveRoom]
    var appeared: (LiveRoom) -> Void = { _ in }
    /// Shared across the grid: a menu opened on one card must swallow the tap aimed at another (#7324).
    @State private var menuGuard = MenuDismissGuard()
    var body: some View {
        // Search results can list a room twice.
        var seen = Set<String>()
        let unique = rooms.filter { seen.insert($0.id).inserted }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)], spacing: Layout.gridRowSpacing) {
            ForEach(unique) { room in
                LiveRoomCard(room: room, choices: { unique.map { ($0.channel, $0) } }, menuGuard: $menuGuard)
                    .onAppear { appeared(room) }
            }
        }
    }
}

/// The Live tab's search: rooms from each built-in platform that can search, then the matching
/// channels of the subscription's live playlists.
struct LiveSearchResults: View {
    let query: String
    let sources: [LiveSource]
    @Environment(Store.self) private var store
    @State private var found: [LivePlatform: [LiveRoom]] = [:]
    @State private var failures: [LivePlatform: String] = [:]
    @State private var playlists: [String: [Channel]] = [:]
    @State private var loadingPlaylists = true
    private var platforms: [LivePlatform] { sources.compactMap(\.platform).filter(\.searchable) }
    private var playlistSources: [LiveSource] { sources.filter { !$0.isBuiltIn } }
    private var channels: [Channel] {
        var seen = Set<String>()
        return playlistSources.flatMap { playlists[$0.id] ?? [] }
            .filter { $0.name.localizedCaseInsensitiveContains(query) && seen.insert($0.id).inserted }
    }
    private var finished: Bool { !loadingPlaylists && platforms.allSatisfy { found[$0] != nil || failures[$0] != nil } }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(platforms) { platform in
                if found[platform]?.isEmpty != true || failures[platform] != nil { section(platform) }
            }
            if !channels.isEmpty {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    SectionHeader(title: L10n.text("Live Channels"))
                    LazyVGrid(columns: Layout.channelColumns, spacing: 12) {
                        ForEach(channels.prefix(60)) { ChannelCard(channel: $0, compact: Layout.usesCompactChannelCards, play: watch) }
                    }
                }
            }
            if finished && channels.isEmpty && platforms.allSatisfy({ found[$0]?.isEmpty != false }) {
                EmptyResults.search(query)
            }
        }
        .task(id: query) {
            found = [:]; failures = [:]
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (LivePlatform, Result<[LiveRoom], Error>).self) { group in
                for platform in platforms {
                    group.addTask {
                        do { return (platform, .success(try await LiveCatalog.search(platform, keyword: query))) }
                        catch { return (platform, .failure(error)) }
                    }
                }
                for await (platform, result) in group where !Task.isCancelled {
                    switch result {
                    case .success(let rooms): found[platform] = rooms
                    case .failure(let error): failures[platform] = error.localizedDescription
                    }
                }
            }
        }
        .task {
            // Playlists load once; searching them is a filter.
            guard playlists.isEmpty else { return }
            await withTaskGroup(of: (String, [Channel]).self) { group in
                for source in playlistSources {
                    group.addTask { (source.id, (try? await HTTPClient().channels(source)) ?? []) }
                }
                for await (id, list) in group { playlists[id] = list }
            }
            loadingPlaylists = false
        }
    }

    /// Plays a channel found here with the rest of its playlist to switch through in the player (#1172).
    private func watch(_ channel: Channel) {
        let lists = playlistSources.map { (title: $0.name, channels: playlists[$0.id] ?? []) }
        if let lineup = LiveLineup.first(holding: channel, in: lists) { store.watch(channel, in: lineup) } else { store.playing = channel }
    }

    private func section(_ platform: LivePlatform) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            RouteLink { LivePlatformView(platform: platform, initialQuery: query) } label: {
                HStack(spacing: 10) {
                    LivePlatformMark(platform: platform, size: 28)
                    SectionHeader(title: platform.name)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    #if !os(tvOS)
                    Spacer(minLength: 0)
                    #endif
                }.contentShape(Rectangle()).foregroundStyle(.primary)
            }.buttonStyle(.plain)
            if let rooms = found[platform] {
                LiveRoomGrid(rooms: Array(rooms.prefix(8)))
            } else if let failure = failures[platform] {
                Text(failure).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            } else {
                ProgressView().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            }
        }
    }
}

/// A live room: its 16:9 cover with the audience, then the title and the streamer.
struct LiveRoomCard: View {
    @Environment(Store.self) private var store
    let room: LiveRoom
    var savedChannel: Channel?
    var previewRevision: UUID?
    var compactPreview = false
    var choices: () -> [(Channel, LiveRoom)] = { [] }
    var menuGuard: Binding<MenuDismissGuard>? = nil
    @State private var previewFrame: CGImage?
    private var channel: Channel { savedChannel ?? room.channel }

    var body: some View {
        Group {
            #if os(tvOS)
            // Lift the captions and platform badge with the picture, within the grid's focus insets.
            if compactPreview {
                playButton.panelCardButton(cornerRadius: LiveBannerMetrics.radius)
            } else {
                playButton.cardButton()
            }
            #else
            playButton.cardButton()
            #endif
        }
        .contextMenu {
            let favorite = store.isFavorite(channel)
            Button(favorite ? L10n.text("Remove %@ from favorites", room.host) : L10n.text("Add %@ to favorites", room.host),
                   systemImage: favorite ? "heart.slash" : "heart") { store.toggleFavorite(channel) }
                .onAppear { menuGuard?.wrappedValue.presented = true }
                .onDisappear { menuGuard?.wrappedValue = MenuDismissGuard(dismissedAt: Date()) }
        }
        .task(id: previewRevision) {
            guard previewRevision != nil else { return }
            let frame = await LiveRoomPreview.capture(channel)
            if !Task.isCancelled { previewFrame = frame }
        }
    }

    private var playButton: some View {
        let subtitle = (savedChannel == nil || compactPreview ? [] : [room.platform.name]) + [room.host, room.area]
        let title = ContentText.display(room.title.isEmpty ? room.host : room.title)
        let detail = ContentText.display(subtitle.filter { !$0.isEmpty }.joined(separator: " · "))
        return Button {
            #if os(iOS)
            if menuGuard?.wrappedValue.consumesTap() == true { return }
            #endif
            store.watch(room, as: channel, choices: choices)
        } label: {
            if compactPreview {
                Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay { PosterImage(url: room.cover, headers: [:], previewFrame: previewFrame) }
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.20), .black.opacity(0.9)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) {
                            Circle().fill(.red).frame(width: 6, height: 6)
                            Text(room.platform.brandName).font(LiveBannerMetrics.detailFont.weight(.semibold)).lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.56), in: Capsule())
                        .padding(LiveBannerMetrics.padding * 0.8)
                    }
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(LiveBannerMetrics.titleFont)
                            if !detail.isEmpty {
                                Text(detail).font(LiveBannerMetrics.detailFont).foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .foregroundStyle(.white).lineLimit(1)
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                        .padding(LiveBannerMetrics.padding)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: LiveBannerMetrics.radius, style: .continuous))
            } else {
                gridLabel(title: title, detail: detail)
            }
        }
        .accessibilityLabel("\(room.host), \(room.title)")
    }

    private func gridLabel(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { PosterImage(url: room.cover, headers: [:], previewFrame: previewFrame) }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .coverOverlay(alignment: .bottomTrailing) {
                    if room.online > 0 {
                        Label(room.online.formatted(.number.notation(.compactName)), systemImage: "person.2.fill")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.white).labelStyle(.titleAndIcon)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .glassSurface(.regular.tint(.black.opacity(0.45)), in: Capsule()).padding(8)
                    }
                }
                .coverOverlay(alignment: .bottomLeading) {
                    if savedChannel != nil, previewFrame == nil, room.cover != nil {
                        Text(L10n.text("Cover")).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .glassSurface(.regular.tint(.black.opacity(0.45)), in: Capsule()).padding(8)
                    }
                }
            Text(title).font(.subheadline.bold()).foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.tail).cardCaption()
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .cardCaption()
        }
        // Cards in a row share its height; a one-line title leaves the space below, not between.
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

@MainActor private enum LiveRoomPreview {
    private static var active = 0

    static func capture(_ channel: Channel) async -> CGImage? {
        // Only visible cards request frames. Limit concurrent readers even when several cards appear at once.
        while active >= 2 {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return nil }
        }
        guard !Task.isCancelled else { return nil }
        active += 1
        defer { active -= 1 }

        guard let stream = try? await LiveCatalog.resolve(channel).channel else { return nil }
        var url = stream.url
        if FLVLive.names(url) {
            guard !Task.isCancelled, let hls = try? await FLVLive.open(url, headers: stream.headers) else { return nil }
            url = hls
        }
        defer { Remux.stop(url); CENCStreams.stop(url) }
        guard !Task.isCancelled, url != channel.url else { return nil }
        let asset = CENCStreams.asset(for: url) ?? LiveRepair.asset(for: url)
            ?? AVURLAsset(url: url, options: PlaybackSession.assetOptions(headers: stream.headers))
        let reader = StreamPreviewReader(asset: asset)
        defer { reader.stop() }
        return await reader.liveFrame()
    }
}

extension LivePlatform {
    var brandName: String {
        switch LivePlatformBrand(self) {
        case .bilibili: L10n.text("Bilibili")
        case .douyin: L10n.text("Douyin")
        default: name
        }
    }

    /// The platform's brand colour, behind its mark and its card.
    var color: Color {
        let hex = tint.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return Brand.rose }
        return Color(red: Double(value >> 16 & 0xff) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

/// A platform’s logo and name on the same pastel backdrop AngelLive gives its platform cards.
struct LivePlatformCard: View {
    let platform: LivePlatform

    var body: some View {
        LivePlatformSurface { LivePlatformBrandLabel(platform: platform) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(platform.name)
    }
}

/// A favorite live category in the same pastel card style as a platform card.
struct LiveCategoryCard: View {
    let platform: LivePlatform?
    let title: String
    let subtitle: String

    var body: some View {
        LivePlatformSurface {
            LivePlatformBrandLabel(platform: platform, title: title, subtitle: subtitle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
    }
}

private struct LivePlatformSurface<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isFocused) private var isFocused
    #if os(tvOS)
    private var focused: Bool { isFocused }
    private let radius: CGFloat = 26
    #else
    private let focused = false
    private let radius: CGFloat = 16
    #endif
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background {
                Image("LivePlatformBackdrop")
                    .resizable()
                    .scaledToFill()
                    .allowsHitTesting(false)
            }
            .overlay { content.allowsHitTesting(false) }
            .clipShape(shape)
            .contentShape(shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(focused ? 0.7 : 0.08), lineWidth: focused ? 4 : 1)
                    .allowsHitTesting(false)
            }
    }
}

private enum LivePlatformBrand: Equatable {
    case huya, douyu, douyin, hongguo, bilibili, generic

    init(_ platform: LivePlatform) {
        guard platform.plugin == nil else { self = .generic; return }
        let id = platform.id.lowercased()
        let scheme = platform.scheme.lowercased()
        if platform.mark == "bilibili" || id.contains("bilibili") || scheme.hasPrefix("bilibili") {
            self = .bilibili
        } else if id.contains("huya") || scheme.hasPrefix("huya") {
            self = .huya
        } else if id.contains("douyu") || scheme.hasPrefix("douyu") {
            self = .douyu
        } else if id.contains("douyin") || scheme.hasPrefix("douyin") {
            self = .douyin
        } else if id.contains("hongguo") || scheme.hasPrefix("hongguo") {
            self = .hongguo
        } else {
            self = .generic
        }
    }

    var tagline: String? {
        switch self {
        case .huya: "huya.com"
        case .douyu: "DOUYU.COM"
        default: nil
        }
    }

    var markScale: CGFloat {
        switch self {
        case .huya: 0.25
        case .douyu: 0.31
        case .douyin: 0.30
        case .hongguo: 0.26
        case .bilibili: 0.28
        case .generic: 0.30
        }
    }
}

private struct LivePlatformBrandLabel: View {
    let platform: LivePlatform?
    private let title: String?
    private let subtitle: String?

    init(platform: LivePlatform?, title: String? = nil, subtitle: String? = nil) {
        self.platform = platform
        self.title = title
        self.subtitle = subtitle
    }

    private var brand: LivePlatformBrand? { platform.map(LivePlatformBrand.init) }
    private var displayedTitle: String {
        if let title, !title.isEmpty { return title }
        return platform?.brandName ?? ""
    }
    private var displayedSubtitle: String? {
        if let subtitle { return subtitle.isEmpty ? nil : subtitle }
        return brand?.tagline
    }
    private var markScale: CGFloat {
        guard let platform else { return 0.30 }
        return LivePlatformBrand(platform).markScale
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let markHeight = min(max(height * markScale, 18), 78)
            let titleSize = max(13, min(width * 0.08, 36))
            let subtitleSize = max(7.5, min(width * 0.038, 16))
            let spacing = max(5, min(width * 0.032, 14))
            HStack(spacing: spacing) {
                LiveBrandMark(platform: platform, height: markHeight)
                label(titleSize: titleSize, subtitleSize: subtitleSize)
            }
            .frame(width: width * 0.84, alignment: .center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func label(titleSize: CGFloat, subtitleSize: CGFloat) -> some View {
        let titleColor: Color = brand == .douyu ? Color(red: 1.0, green: 0.36, blue: 0.12) : .primary
        let subtitleOpacity = brand == .huya ? 0.72 : 0.9
        return VStack(alignment: .leading, spacing: subtitleSize * 0.12) {
            Text(displayedTitle)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let displayedSubtitle {
                Text(displayedSubtitle)
                    .font(.system(size: subtitleSize, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(subtitleOpacity))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

struct LiveBrandMark: View {
    let platform: LivePlatform?
    let height: CGFloat

    var body: some View {
        if let platform {
            switch LivePlatformBrand(platform) {
            case .huya:
                Image("LivePlatformHuya").resizable().interpolation(.high).scaledToFit().frame(height: height)
            case .douyu:
                Image("LivePlatformDouyu").resizable().interpolation(.high).scaledToFit().frame(height: height)
            case .hongguo:
                Image("LivePlatformHongguo").resizable().interpolation(.high).scaledToFit().frame(width: height, height: height)
            case .douyin:
                DouyinMark(size: height)
            case .bilibili:
                Image("BilibiliLogo")
                    .resizable().renderingMode(.template).scaledToFit()
                    .foregroundStyle(BilibiliMark.blue)
                    .frame(width: height, height: height)
            case .generic:
                LivePlatformMark(platform: platform, size: height)
            }
        } else {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: height * 0.45, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: height, height: height)
                .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: height * 0.26, style: .continuous))
        }
    }
}

private struct DouyinMark: View {
    let size: CGFloat

    var body: some View {
        let shift = size * 0.045
        ZStack {
            note.foregroundStyle(Color(red: 0.15, green: 0.93, blue: 0.93)).offset(x: -shift, y: shift)
            note.foregroundStyle(Color(red: 1.0, green: 0.18, blue: 0.33)).offset(x: shift, y: -shift)
            note.foregroundStyle(Color.primary)
        }
        .frame(width: size, height: size)
    }

    private var note: some View {
        Image("LivePlatformDouyin")
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .padding(size * 0.08)
    }
}

/// A live platform's icon: Bilibili's own mark, a plugin's own icon, the others as their initial on the platform's colour.
struct LivePlatformMark: View {
    let platform: LivePlatform
    var size: CGFloat = 44

    var body: some View {
        #if os(tvOS)
        let size = size >= 44 ? max(size, 56) : size
        #endif
        if platform.mark == "bilibili" { BilibiliMark(size: size) }
        else if platform.plugin != nil { PluginIconView(file: platform.icon, fallback: platform.name, size: size) }
        // A split glyph has cyan and red offsets, like Douyin's.
        else { tile(platform.glyph, platform.color, size: size, split: platform.split) }
    }

    private func tile(_ glyph: String, _ color: Color, size: CGFloat, split: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        let offset = split ? size * 0.03 : 0
        return Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            .background { Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 0.15, green: 0.96, blue: 0.94)).offset(x: -offset, y: -offset).opacity(split ? 1 : 0) }
            .background { Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: offset, y: offset).opacity(split ? 1 : 0) }
            .frame(width: size, height: size)
            .background(color, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

extension View {
    /// The system search, on platforms that can search.
    @ViewBuilder func liveSearchable(_ enabled: Bool, text: Binding<String>, prompt: String) -> some View {
        if enabled && !Self.hidesSearchForScreenshots { catalogSearchable(text: text, prompt: prompt) } else { self }
    }
    /// `-qaHideSearch 1` (debug builds) leaves out the search field, whose tvOS keyboard would fill
    /// the top of website screenshots.
    private static var hidesSearchForScreenshots: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaHideSearch")
        #else
        false
        #endif
    }
}
