import SwiftUI
import TVCore

struct LiveView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var searching = false
    @State private var liveNow = LiveNow()
    #if os(tvOS)
    @FocusState private var focusedSearchControl: PageSearchFocus?
    #else
    @State private var editing = false
    #endif
    /// The open profile's live searches, as Music keeps its own (#3864).
    @AppStorage("liveSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    /// Play Last Channel (#3985): Live TV opens on the channel watched last.
    @StoredSetting(LastLiveChannel.resumeKey) private var playsLastChannel = false
    /// Play Last Channel ran when the tab first showed; coming back from a playlist or the player doesn't run it again.
    @State private var resumedOnAppear = false
    @State private var resuming = false
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var favoriteChannels: [Channel] { store.favoriteRoomChannels }
    private var platforms: [LivePlatform] { store.liveSources.compactMap(\.platform) }
    private var searchFocus: FocusState<PageSearchFocus?>.Binding? {
        #if os(tvOS)
        $focusedSearchControl
        #else
        nil
        #endif
    }

    /// A search the viewer asked for (Return, or a past one picked): newest first in Recent Searches.
    private func remember(_ text: String) {
        guard Incognito.remembers else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: SearchHistory.decode(historyData)))
    }
    var body: some View {
        Group {
            if case let sources = store.liveSources, !sources.isEmpty || !favoriteChannels.isEmpty {
                ScrollView {
                    Group {
                        if trimmed.isEmpty {
                            VStack(alignment: .leading, spacing: LivePreviewMetrics.sectionSpacing) {
                                if searching {
                                    let past = SearchHistory.decode(historyData)
                                    RecentSearches(history: past, clear: { historyData = Data() },
                                                   remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: past)) },
                                                   focus: searchFocus) { item in
                                        query = item; remember(item)
                                    }
                                }
                                favoriteRooms
                                let saved = store.favorites.liveAreas.filter { favorite in platforms.contains { $0.id == favorite.platformID } }
                                if !saved.isEmpty {
                                    FavoriteLiveAreasSection(areas: saved, platforms: platforms, rooms: previewRooms)
                                }
                                if sources.isEmpty {
                                    emptySources
                                } else {
                                    LiveSourceGrid(sources: sources, grouped: true, rooms: previewRooms)
                                }
                            }
                            // The page's full width, at its leading edge: with every playlist section folded and no
                            // recent searches, nothing in the stack was wider than its headings, and the page centred
                            // them (#6667).
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            LiveSearchResults(query: trimmed, sources: sources)
                        }
                    }.pageContainer()
                }
                #if os(iOS)
                .scrollBounceBehavior(.always, axes: .vertical)
                #endif
                .refreshable { await liveNow.refresh(favoriteChannels) }
                #if os(tvOS)
                .tvCatalogSearchable(text: $query, prompt: L10n.text("Search live rooms and channels"),
                                     isPresented: $searching, buttonID: "live.search", focus: searchFocus,
                                     submit: { remember(query) }) {
                    refreshButton
                    if !sources.isEmpty {
                        RouteLink { LiveSourcesEditor(presented: false) } label: {
                            Label(L10n.text("Hide or Show Live TV"), systemImage: "slider.horizontal.3").lineLimit(1)
                        }
                        .controlButton()
                        .accessibilityIdentifier("live.edit")
                    }
                }
                .onChange(of: focusedSearchControl) { previous, current in
                    // Moving among the search controls, including recent searches, keeps the field open.
                    if previous != nil && current == nil { searching = false }
                }
                #else
                .catalogSearchable(text: $query, prompt: L10n.text("Search live rooms and channels"),
                                   isPresented: $searching, buttonID: "live.search", focus: searchFocus) { remember(query) }
                #endif
                .task { store.refreshLiveLineIndex() }
                #if os(macOS)
                .searchBackButton(!trimmed.isEmpty) { query = "" }
                #endif
                #if DEBUG
                // `-qaSection live -qaQuery <text>` shows the Live tab's search.
                .task { if QALaunch.page == nil, let text = UserDefaults.standard.string(forKey: "qaQuery") { query = text } }
                #endif
            } else {
                emptySources
            }
        }
        .task(id: FavoritesInput(channels: favoriteChannels, sources: store.allLiveSources)) { await liveNow.refresh(favoriteChannels) }
        .screenBackdrop()
        .tabTitle(L10n.text("Live TV"))
        // Each time Live TV is opened: the first time its page shows, and on coming back to its tab later.
        .task { if !resumedOnAppear { resumedOnAppear = true; await resumeLastChannel() } }
        .onChange(of: store.section) { _, section in if section == .live { Task { await resumeLastChannel() } } }
        #if !os(tvOS)
        .toolbar {
            #if os(macOS)
            if trimmed.isEmpty, !store.liveSources.isEmpty || !favoriteChannels.isEmpty {
                ToolbarItem { refreshButton.labelStyle(.iconOnly) }
            }
            #endif
            // Hiding a platform, bringing one back, and adding or removing a playlist (#601, #837).
            if !store.allLiveSources.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = true } label: {
                        Label(L10n.text("Edit"), systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                    }
                    .help(L10n.text("Edit"))
                    .accessibilityIdentifier("live.edit")
                }
            }
        }
        .sheet(isPresented: $editing) { LiveSourcesEditor(presented: true) }
        #if DEBUG
        // `-qaEditLive 1` opens Hide or Show Live TV for screenshots.
        .task { if UserDefaults.standard.bool(forKey: "qaEditLive") { try? await Task.sleep(for: .seconds(2)); editing = true } }
        #endif
        #endif
    }

    private struct FavoritesInput: Equatable {
        let channels: [Channel]
        let sources: [LiveSource]
    }

    private var previewRooms: [LiveRoom] {
        favoriteChannels.compactMap { liveNow.entries[$0.id]?.room }
    }

    @ViewBuilder private var favoriteRooms: some View {
        let channels = favoriteChannels
        let liveRoomCount = channels.filter { liveNow.entries[$0.id] != nil }.count
        // One unreachable room among several is request noise, not a section-wide failure: the
        // other rooms still show, and the next refresh asks again. Only say so when nothing could
        // be checked at all.
        let allFailed = !channels.isEmpty && liveNow.failures.count == channels.count
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: LivePreviewMetrics.headerSpacing) {
                HStack(spacing: 10) {
                    SectionHeader(title: L10n.text("Live Now"))
                    if liveRoomCount > 0 {
                        Text(liveRoomCount, format: .number)
                            .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if liveNow.checking { ProgressView().appControlSize(.small) }
                    Spacer(minLength: 0)
                    if liveRoomCount > 4 {
                        LiveSeeAllLink(id: "live.rooms.seeAll") {
                            FavoriteLiveRooms(liveNow: liveNow)
                        }
                    }
                }
                if liveRoomCount > 0 {
                    FavoriteLiveRooms(liveNow: liveNow, preview: true)
                } else if !liveNow.checking, !allFailed {
                    Text(L10n.text("No Favorite Rooms Are Live"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if allFailed {
                    Text(L10n.text("Some favorite rooms could not be checked."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .tvFocusSection()
        }
    }

    private var refreshButton: some View {
        Button { Task { await liveNow.refresh(favoriteChannels) } } label: {
            Label(L10n.text("Refresh"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
        }
            .controlButton().disabled(liveNow.checking)
            .accessibilityIdentifier("live.refresh")
    }

    @ViewBuilder private var emptySources: some View {
        if !store.allLiveSources.isEmpty {
            #if os(tvOS)
            VStack(spacing: 40) {
                EmptyResults(symbol: "eye.slash", title: L10n.text("All Live TV Is Hidden"),
                             message: L10n.text("Show platforms and playlists again in Hide or Show Live TV."))
                RouteLink { LiveSourcesEditor(presented: false) } label: { Text(L10n.text("Hide or Show Live TV")) }.buttonStyle(.bordered)
            }
            #else
            EmptyPage(symbol: "eye.slash", title: L10n.text("All Live TV Is Hidden"),
                      message: L10n.text("Show platforms and playlists again in Hide or Show Live TV."),
                      action: L10n.text("Hide or Show Live TV"), actionSymbol: "eye", perform: { editing = true })
            #endif
        } else {
            EmptyPage(symbol: AppSection.live.icon, title: L10n.text("Connect a Live Subscription"),
                      message: L10n.text("In Settings, add a TVBox subscription with live playlists, an M3U or TXT live playlist, or live plugins."),
                      action: AppSection.settings.title, actionSymbol: AppSection.settings.icon, perform: { store.section = .settings })
        }
    }
}

private extension Store {
    var favoriteRoomChannels: [Channel] {
        var seen = Set<URL>()
        return favorites.liveChannels.filter { LiveCatalog.isRoomAddress($0.url) && seen.insert($0.url).inserted }
    }
}

private struct FavoriteLiveRooms: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let liveNow: LiveNow
    var preview = false

    var body: some View {
        let channels = store.favoriteRoomChannels.filter { liveNow.entries[$0.id] != nil }
        if preview {
            LivePreviewGrid(count: channels.count) { cards(channels) }
        } else {
            ScrollView {
                Group {
                    if channels.isEmpty {
                        Text(L10n.text("No Favorite Rooms Are Live"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)],
                                  spacing: Layout.gridRowSpacing) {
                            cards(channels)
                        }
                    }
                }.pageContainer()
            }
            #if os(iOS)
            .scrollBounceBehavior(.always, axes: .vertical)
            #endif
            .refreshable { await liveNow.refresh(store.favoriteRoomChannels) }
            .screenBackdrop()
            .screenTitle(L10n.text("Live Now"))
            #if os(iOS)
            .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
            #endif
        }
    }

    private func cards(_ channels: [Channel]) -> some View {
        let entries = liveNow.entries
        let previews = store.playing == nil
        return ForEach(channels) { channel in
            if let entry = entries[channel.id] {
                LiveRoomCard(room: entry.room, savedChannel: channel, previewRevision: previews ? entry.revision : nil, compactPreview: preview) {
                    channels.compactMap { item in entries[item.id].map { (item, $0.room) } }
                }
            }
        }
    }
}

private struct LiveSeeAllLink<Destination: View>: View {
    let id: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        RouteLink { destination() } label: {
            Image(systemName: "chevron.forward")
                #if os(tvOS)
                .frame(minWidth: 16)
                #else
                .font(.subheadline.bold()).foregroundStyle(.secondary)
                .frame(width: 44, height: 44, alignment: .trailing).contentShape(Rectangle())
                #endif
        }
        #if os(tvOS)
        .controlButton()
        #else
        .buttonStyle(.plain)
        #endif
        .padding(.vertical, -8)
        .accessibilityLabel(L10n.text("See All"))
        .accessibilityIdentifier(id)
    }
}

extension LiveView {
    /// Plays the channel watched last, from its playlist as it loads now, so Previous/Next Channel and the channel list
    /// work as if it had been picked there (#3985). Nothing when the switch is off, something already plays, the
    /// playlist is gone or hidden, or the playlist no longer lists the channel. A playlist that can't be loaded right now
    /// still gets its channel tried, alone.
    private func resumeLastChannel() async {
        guard playsLastChannel, !resuming, store.playing == nil,
              let last = LastLiveChannel.load(from: Profiles.shared.currentDefaults),
              let source = store.liveSources.first(where: { $0.id == last.source }) else { return }
        resuming = true
        defer { resuming = false }
        var channel = last.channel, lineup = LiveLineup(title: source.name, channels: [last.channel]), guide: LiveGuide?
        if let playlist = try? await HTTPClient().playlist(source) {
            guard let found = last.match(in: playlist.channels) else { return }
            channel = found
            lineup = LiveLineup(title: source.name, channels: playlist.channels)
            guide = LiveGuide.forPlaylist(source, named: playlist.guide, channels: playlist.channels, in: store)
        }
        guard !Task.isCancelled, store.playing == nil else { return }
        store.watch(channel, in: lineup, guide: guide, source: source)
    }
}

extension LiveGuide {
    /// A playlist's guide as its channel list makes it: the address typed in, the subscription's or the playlist's own,
    /// loading it now when it is an XMLTV file.
    static func forPlaylist(_ source: LiveSource, named playlistGuide: String?, channels: [Channel], in store: Store) -> LiveGuide? {
        guard let guide = LiveGuide(addresses: LiveGuide.addresses(for: source, playlist: playlistGuide, in: store),
                                    context: GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers)) else { return nil }
        guide.load(channels)
        return guide
    }
}

/// Live sources as the Live tab and Home show them: the built-in platforms as a row of brand cards
/// followed by the subscription's playlists as launcher tiles. Touching and holding
/// one hides it, or removes a playlist that was added on its own (#601, #837).
struct LiveSourceGrid: View {
    @Environment(Store.self) private var store
    let sources: [LiveSource]
    /// Section titles; Home's Live TV section has its own header and leaves them out.
    var titled = true
    /// The playlists in one section per subscription (#815), as the Live tab shows them.
    var grouped = false
    var rooms: [LiveRoom] = []
    @State private var removing: (source: LiveSource, entry: SubscriptionEntry)?
    var body: some View {
        let platforms = sources.compactMap(\.platform)
        let playlists = sources.filter { !$0.isBuiltIn }
        let groups = grouped ? store.livePlaylistGroups(playlists) : []
        VStack(alignment: .leading, spacing: titled ? LivePreviewMetrics.sectionSpacing : Layout.cardSpacing) {
            if !platforms.isEmpty {
                VStack(alignment: .leading, spacing: LivePreviewMetrics.headerSpacing) {
                    HStack {
                        if titled { SectionHeader(title: L10n.text("Live Platforms")) }
                        Spacer(minLength: 0)
                        if titled, platforms.count > LivePreviewMetrics.limit {
                            LiveSeeAllLink(id: "live.platforms.seeAll") { LivePlatformsPage() }
                        }
                    }
                    if titled {
                        LivePreviewGrid(count: platforms.count, singleRow: true) {
                            ForEach(platforms.prefix(LivePreviewMetrics.limit)) { platform in
                                LivePlatformLink(platform: platform, preview: true, rooms: rooms)
                            }
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)], spacing: Layout.cardSpacing) {
                            ForEach(platforms) { platform in LivePlatformLink(platform: platform) }
                        }
                    }
                }.tvFocusSection()
            }
            if !playlists.isEmpty {
                VStack(alignment: .leading, spacing: LivePreviewMetrics.headerSpacing) {
                    if titled { SectionHeader(title: L10n.text("Live Playlists")) }
                    if groups.count > 1 {
                        ForEach(groups) { group in
                            playlistSection(group.title, group.sources, showsTitle: true)
                        }
                    } else {
                        playlistSection(nil, groups.first?.sources ?? playlists, showsTitle: false)
                    }
                }.tvFocusSection()
            }
        }
        .confirmationDialog(removing.map { L10n.text("Remove the playlist %@?", $0.entry.title) } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Remove Playlist"), role: .destructive) { if let removing { store.removeSubscription(removing.entry) } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("It was added as a subscription of its own, so the subscription is removed too."))
        }
    }

    private func playlistSection(_ title: String?, _ playlists: [LiveSource], showsTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: showsTitle ? 8 : 0) {
            if showsTitle, let title, !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            if titled {
                LivePreviewGrid(count: playlists.count) {
                    playlistCards(playlists)
                }
            } else {
                LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
                    playlistCards(playlists)
                }
            }
        }
    }

    @ViewBuilder private func playlistCards(_ playlists: [LiveSource]) -> some View {
        ForEach(playlists) { source in
            RouteLink { ChannelListView(source: source) } label: {
                LiveSourceCard(source: source)
            }
            .panelCardButton(cornerRadius: LiveBannerMetrics.radius)
                .contextMenu {
                    hideButton(source)
                    if let entry = store.playlistSubscription(source) {
                        Button(role: .destructive) { removing = (source, entry) } label: {
                            Label(L10n.text("Remove Playlist"), menuIcon: "trash")
                        }
                    }
                }
        }
    }

    private func hideButton(_ source: LiveSource) -> some View {
        Button { withAnimation(.smooth) { store.hiddenLiveSources.setHidden([source], hidden: true) } } label: {
            Label(L10n.text("Hide"), menuIcon: "eye.slash")
        }
    }
}

private enum LivePreviewMetrics {
    #if os(tvOS)
    static let limit = 6
    static let sectionSpacing: CGFloat = 28, headerSpacing: CGFloat = 10, gap: CGFloat = 22
    static let roomMin: CGFloat = 242, inset: CGFloat = 10
    #else
    static let limit = 5
    static let sectionSpacing: CGFloat = 26, headerSpacing: CGFloat = 10, gap: CGFloat = 10
    static let roomMin: CGFloat = 158, inset: CGFloat = 0
    #endif
}

/// Keep a single line when all rooms fit. A second line adds capacity without taking over the page.
private struct LivePreviewGrid<Content: View>: View {
    let count: Int
    var singleRow = false
    @ViewBuilder let content: Content
    @State private var width: CGFloat = 0

    var body: some View {
        let gap = LivePreviewMetrics.gap
        let inset = LivePreviewMetrics.inset
        let available = max(0, width - 2 * inset)
        let columns = max(2, Int((available + gap) / (LivePreviewMetrics.roomMin + gap)))
        let cardWidth = max(0, (available + gap) / CGFloat(columns) - gap)
        let rows = Array(repeating: GridItem(.fixed(cardWidth * 9 / 16), spacing: gap), count: !singleRow && count > columns ? 2 : 1)
        ScrollView(.horizontal) {
            if cardWidth > 0 {
                LazyHGrid(rows: rows, spacing: gap) {
                    content.frame(width: cardWidth)
                }
                .padding(inset)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        #if !os(macOS)
        .scrollIndicators(.hidden)
        #endif
    }
}

/// Shared by every section on the Live tab. Only a broadcasting room gets the red live indicator.
struct LivePreviewCard<Artwork: View>: View {
    let title: String
    var detail = ""
    var badge = ""
    var live = false
    @ViewBuilder let artwork: Artwork

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LiveBannerMetrics.radius, style: .continuous)
        Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay { artwork }
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.20), .black.opacity(0.9)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .topLeading) {
                if !badge.isEmpty {
                    HStack(spacing: 4) {
                        if live { Circle().fill(.red).frame(width: 6, height: 6) }
                        Text(badge).font(LiveBannerMetrics.detailFont.weight(.semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.56), in: Capsule())
                    .padding(LiveBannerMetrics.padding * 0.8)
                }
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
            .clipShape(shape)
            .contentShape(shape)
            .accessibilityElement(children: .combine)
    }
}

/// Use covers already returned by Live Now. Browsing categories should never open more streams.
private struct LiveDestinationArtwork: View {
    let platform: LivePlatform
    let cover: URL?
    let symbol: String

    var body: some View {
        ZStack(alignment: .topTrailing) {
            platform.color
            if let cover {
                PosterImage(url: cover, headers: [:])
            } else {
                Color.clear.overlay { Image("LivePlatformBackdrop").resizable().scaledToFill().opacity(0.55) }
                Image(systemName: symbol)
                    .resizable().scaledToFit().foregroundStyle(.white.opacity(0.32))
                    .rotationEffect(.degrees(-12)).padding(.trailing, LiveBannerMetrics.mark)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            LiveBrandMark(platform: platform, height: LiveBannerMetrics.mark)
                .padding(4).background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                .padding(LiveBannerMetrics.padding * 0.8)
        }
    }
}

enum LiveBannerMetrics {
    #if os(tvOS)
    static let mark: CGFloat = 48, padding: CGFloat = 18, radius: CGFloat = 24
    static let titleFont = Font.system(size: 27, weight: .bold), detailFont = Font.system(size: 20, weight: .medium)
    #elseif os(macOS)
    static let mark: CGFloat = 28, padding: CGFloat = 10, radius: CGFloat = 16
    static let titleFont = Font.subheadline.weight(.semibold), detailFont = Font.caption2
    #else
    static var mark: CGFloat { Layout.isPad ? 40 : 28 }
    static var padding: CGFloat { Layout.isPad ? 16 : 10 }
    static let radius: CGFloat = 16
    static var titleFont: Font {
        Layout.isPad ? .headline.weight(.semibold) : .subheadline.weight(.semibold)
    }
    static var detailFont: Font { Layout.isPad ? .caption : .caption2 }
    #endif
}

/// Each playlist observes its own result. Finishing a download must not redraw every visible row.
@MainActor @Observable private final class LiveBannerArtwork {
    private static var entries: [String: LiveBannerArtwork] = [:]

    static func entry(for source: LiveSource) -> LiveBannerArtwork {
        let id = source.id
        if let entry = entries[id] { return entry }
        let entry = LiveBannerArtwork()
        entries[id] = entry
        return entry
    }

    struct Playlist: Sendable {
        let channelCount: Int
        let logos: [URL]
    }

    private(set) var playlist: Playlist?
    @ObservationIgnored private var loading = false

    func load(_ source: LiveSource) async {
        guard playlist == nil, !loading else { return }
        // Skip rows passed during a fling. Once started the shared request can finish off screen.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, playlist == nil, !loading else { return }
        loading = true
        Task {
            playlist = await Self.summary(source)
            loading = false
        }
    }

    private nonisolated static func summary(_ source: LiveSource) async -> Playlist? {
        guard let channels = try? await HTTPClient().channels(source) else { return nil }
        var logos: [URL] = []
        for channel in channels {
            guard let logo = channel.logo, !logos.contains(logo) else { continue }
            logos.append(logo)
            if logos.count == 2 { break }
        }
        return Playlist(channelCount: channels.count, logos: logos)
    }
}

/// A built-in live platform, opened from the Live tab's preview row or its See All page.
private struct LivePlatformLink: View {
    @Environment(Store.self) private var store
    let platform: LivePlatform
    var preview = false
    var rooms: [LiveRoom] = []

    var body: some View {
        RouteLink { LivePlatformView(platform: platform) } label: {
            if preview {
                let cover = rooms.first { $0.platform.id == platform.id && $0.cover != nil }?.cover
                LivePreviewCard(title: platform.brandName) {
                    LiveDestinationArtwork(platform: platform, cover: cover, symbol: "dot.radiowaves.left.and.right")
                }
                .accessibilityLabel(platform.name)
            } else {
                LivePlatformCard(platform: platform)
            }
        }
        .panelCardButton(cornerRadius: LiveBannerMetrics.radius)
        .contextMenu {
            Button { withAnimation(.smooth) { store.hiddenLiveSources.setHidden([platform.source], hidden: true) } } label: {
                Label(L10n.text("Hide"), menuIcon: "eye.slash")
            }
        }
    }
}

private struct LivePlatformsPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            Group {
                let platforms = store.liveSources.compactMap(\.platform)
                if platforms.isEmpty {
                    Text(L10n.text("All Live TV Is Hidden")).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)],
                              spacing: Layout.cardSpacing) {
                        ForEach(platforms) { platform in LivePlatformLink(platform: platform) }
                    }
                }
            }.pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Live Platforms"))
        #if os(iOS)
        .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
        #endif
    }
}

/// A playlist keeps its note visible and shows the channel count once the list has loaded.
struct LiveSourceCard: View {
    let source: LiveSource

    var body: some View {
        let entry = LiveBannerArtwork.entry(for: source)
        let artwork = entry.playlist
        let name = Self.split(source.name)
        let label = SourceLabel(name.title)
        let note = (label.parts.dropFirst() + [name.note].compactMap { $0 }).joined(separator: " · ")
        let count = artwork.map { L10n.text("Channels: %lld", $0.channelCount) } ?? ""
        LivePreviewCard(title: label.parts[0], detail: note, badge: count) {
            ZStack {
                Rectangle().fill(MonogramIcon.tint(for: source.name).gradient)
                if let logos = artwork?.logos, !logos.isEmpty {
                    HStack(spacing: 2) {
                        ForEach(logos.prefix(2), id: \.self) { url in
                            Color.clear.overlay {
                                PosterImage(url: url, headers: source.headers, symbol: "tv")
                            }.clipped()
                        }
                    }
                } else {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .resizable().scaledToFit().foregroundStyle(.white.opacity(0.28))
                        .padding(8).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .task(id: source.id) { await entry.load(source) }
    }

    /// "范明明（需开启V6网络）" → ("范明明", "需开启V6网络").
    static func split(_ name: String) -> (title: String, note: String?) {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard let last = text.last, "）)".contains(last),
              let open = text.lastIndex(where: { "（(".contains($0) }), open > text.startIndex else { return (text, nil) }
        let note = text[text.index(after: open)..<text.index(before: text.endIndex)].trimmingCharacters(in: .whitespaces)
        return (text[..<open].trimmingCharacters(in: .whitespaces), note.isEmpty ? nil : note)
    }
}

struct ChannelListView: View {
    let source: LiveSource
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var channels: [Channel] = []
    @State private var query = ""
    @State private var group: String?
    @State private var showsFavorites = false
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    /// The guide the playlist's header names, and the guide in use (#802).
    @State private var playlistGuide: String?
    @State private var guide: LiveGuide?
    #if !os(tvOS)
    @State private var editingGuide = false
    #endif
    @State private var groups: [String] = []
    @State private var openedOnPlaying = false
    private var waiting: Bool { channels.isEmpty && error == nil && (loading || !loaded) }
    /// The groups the viewer hid from this playlist's row, to get unused ones out of the way (#5562).
    private var hiddenGroups: [String] { groups.filter { store.tabLayout.isHidden(scope: groupPinScope, id: $0) } }
    private var shownGroups: [String] { groups.filter { !store.tabLayout.isHidden(scope: groupPinScope, id: $0) } }
    private var filtered: [Channel] {
        // All leaves out the channels of hidden groups, unless every group is hidden.
        let hidden = Set(hiddenGroups)
        let skipHidden = hidden.count < groups.count
        let group = group, query = query, favoritesOnly = showsFavorites
        if group == nil, !skipHidden || hidden.isEmpty, query.isEmpty, !favoritesOnly { return channels }
        return channels.filter {
            (group == nil ? !(skipHidden && hidden.contains($0.group)) : $0.group == group)
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
                && (!favoritesOnly || store.isFavorite($0))
        }
    }
    private func hideGroup(_ value: String) {
        store.tabLayout.setHidden(scope: groupPinScope, id: value, true, current: groups)
        if group == value { group = nil }
    }
    /// Why the program guide shows nothing, once it's known (#3810).
    private var guideNote: String? { LiveGuide.unusableAddress(for: source, in: store) ?? guide?.problem }
    private func guideEditor() -> GuideAddressEditor {
        let key = source.url.absoluteString
        return GuideAddressEditor(text: store.guideAddresses[key], automatic: source.guide ?? playlistGuide) { value in
            store.guideAddresses[key] = value.isEmpty ? nil : value
            applyGuide()
        }
    }

    var body: some View {
        let visible = filtered
        let hasFavorites = store.favorites.containsAnyChannel(in: channels)
        #if os(tvOS)
        let channelsByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        TVChannelGuide(source: source, channels: channels, filtered: visible, channelsByID: channelsByID,
                       groups: groups, hasFavorites: hasFavorites, query: $query, group: $group,
                       showsFavorites: $showsFavorites,
                       loading: waiting, refreshing: loading, error: error, guideNote: guideNote,
                       reload: { Task { await load() } }, guideEditor: guideEditor)
            .environment(guide)
            .task(id: source.id) { if !loaded { await load() } }
            .onChange(of: hasFavorites) { _, has in if !has { showsFavorites = false } }
        #else
        // Jump once on entry (#6197). Tracking the centered channel throughout a scroll is unnecessary.
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !channels.isEmpty { filterBar(count: visible.count, hasFavorites: hasFavorites) } else if waiting { ChipSkeletonRow() }
                    if waiting {
                        LoadingCard { .server(source.url.host(), title: L10n.text("Loading channels…")) }
                        ChannelSkeletonGrid()
                    }
                    if let error {
                        let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                        ErrorState(
                            title: L10n.text("Unable to Load Channels"),
                            message: shown.message,
                            details: shown.details,
                            retry: { Task { await load() } },
                            // A dead playlist can be removed right here (#3120), but only when it was added as its
                            // own subscription: built-in platforms and subscription-member playlists can only be
                            // hidden, not deleted, so the button is hidden (not a Hide action) otherwise.
                            alternate: store.playlistSubscription(source).map { entry in
                                (L10n.text("Remove Playlist"), "trash", { store.removeSubscription(entry); dismiss() })
                            },
                            goBack: { dismiss() },
                            busy: loading
                        ).padding(.vertical, 24).tvFocusSection()
                    }
                    if !waiting && error == nil && visible.isEmpty {
                        EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Channels"))
                    }
                    if !visible.isEmpty {
                        LazyVGrid(columns: Layout.channelColumns, spacing: 12) {
                            ForEach(visible) { ChannelCard(channel: $0, compact: Layout.usesCompactChannelCards, play: watch) }
                        }
                    }
                }.pageContainer()
            }
            .onChange(of: channels.count, initial: true) { _, _ in
                openOnPlaying(in: visible, using: proxy)
            }
        }
        .screenBackdrop()
        .catalogSearchable(text: $query, prompt: L10n.text("Search channels")).screenTitle(source.name)
        #if os(iOS)
        .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
        #endif
        .toolbar {
            ChannelResponseTimesButton()
            Button { editingGuide = true } label: { Image(systemName: "calendar") }.accessibilityLabel(L10n.text("Program Guide"))
            Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.disabled(loading).accessibilityLabel(L10n.text("Refresh"))
        }
        .environment(guide)
        .sheet(isPresented: $editingGuide) { guideEditor() }
        .task(id: source.id) { if !loaded { await load() } }
        .onChange(of: hasFavorites) { _, has in if !has { showsFavorites = false } }
        #endif
    }
    /// Opens the list on the channel playing now, once the list holds it (#6197), or, with the player closed, on the
    /// one last watched from this playlist (kept by `Store.rememberLiveChannel`, not in incognito): the report's
    /// case is coming back to the list after watching. Nothing when the channel is from another playlist, or a filter
    /// leaves it out: a list that scrolled somewhere it had nothing to show would jump nowhere.
    private func openOnPlaying(in shown: [Channel], using proxy: ScrollViewProxy) {
        guard !openedOnPlaying, !shown.isEmpty else { return }
        openedOnPlaying = true
        let target = store.playing.flatMap { playing in shown.first { $0.id == playing.id } }
            ?? LastLiveChannel.load(from: Profiles.shared.currentDefaults).flatMap { $0.source == source.id ? $0.match(in: shown) : nil }
        if let target { proxy.scrollTo(target.id, anchor: .center) }
    }
    private var groupPinScope: String { PinnedTabs.scope(kind: "live", owner: source.id) }
    private func filterBar(count: Int, hasFavorites: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipRow(scrollTo: group) {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        if hasFavorites {
                            Chip(title: L10n.text("Favorited"), selected: showsFavorites, icon: "heart.fill") {
                                showsFavorites = true
                                group = nil
                            }
                            .accessibilityIdentifier("live.channels.favorites")
                        }
                        Chip(title: L10n.text("All"), selected: group == nil && !showsFavorites) {
                            showsFavorites = false
                            group = nil
                        }
                        .accessibilityIdentifier("live.channels.all")
                        ForEach(store.pinnedTabs.arrange(shownGroups, scope: groupPinScope, id: \.self), id: \.self) { value in
                            let pinned = store.pinnedTabs.contains(scope: groupPinScope, id: value)
                            Chip(title: value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value), selected: group == value && !showsFavorites, symbol: pinned ? "pin.fill" : nil) {
                                showsFavorites = false
                                group = value
                            }
                                .id(value)
                                .contextMenu {
                                    PinTabButton(pinned: pinned) {
                                        store.pinnedTabs.toggle(scope: groupPinScope, id: value)
                                        if !pinned { showsFavorites = false; group = value }
                                    }
                                    Button { hideGroup(value) } label: { Label(L10n.text("Hide"), menuIcon: "eye.slash") }
                                }
                        }
                        // Apple TV shows its own Hidden category in TVChannelGuide; this menu is for the other platforms.
                        #if !os(tvOS)
                        if !hiddenGroups.isEmpty { hiddenGroupMenu }
                        #endif
                    }
                }.padding(.vertical, 4)
            }
            Text(L10n.text("Channels: %lld", count)).font(.caption).foregroundStyle(.secondary)
            if let guideNote { Text(guideNote).font(.caption).foregroundStyle(Brand.amber) }
            LineCheckNote().font(.caption).foregroundStyle(.secondary)
        }
    }
    /// Plays a channel with the whole playlist to switch through in the player (#1010), and its guide (#802).
    private func watch(_ channel: Channel) { store.watch(channel, in: LiveLineup(title: source.name, channels: channels), guide: guide, source: source) }

    /// Uses the guide the viewer typed in, the subscription names or the playlist names, and loads it if it's XMLTV.
    private func applyGuide() {
        let addresses = LiveGuide.addresses(for: source, playlist: playlistGuide, in: store)
        let context = GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers)
        if addresses != guide?.addresses ?? [] || context != guide?.context { guide = LiveGuide(addresses: addresses, context: context) }
        guide?.load(channels)
    }

    private func load() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false; if !Task.isCancelled { loaded = true } }
        do {
            let playlist = try await HTTPClient().playlist(source)
            channels = playlist.channels; playlistGuide = playlist.guide
            groups = Array(Set(channels.lazy.map(\.group))).sorted()
            if let group, !groups.contains(group) { self.group = nil }
            // With groups pinned the page opens the first pin, not All.
            if group == nil { group = store.pinnedTabs.firstPinned(shownGroups, scope: groupPinScope, id: \.self) }
            applyGuide()
        }
        catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            // A loopback playlist says which kind it is (`LoopbackPlaylist.label`), never its address.
            let route = LoopbackPlaylist.label(source.url).map { " " + $0 } ?? ""
            Diagnostics.shared.failure("live", "playlist host=\(source.url.host() ?? "-")\(route)", error)
            self.error = ErrorPresentation.reason(for: error)
        }
    }
}

private func matchingChannels(_ channels: [Channel], group: String?, query: String) -> [Channel] {
    channels.filter { (group == nil || $0.group == group) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
}

#if !os(tvOS)
extension ChannelListView {
    /// The row's hidden groups, to bring one (or all) back, as a source's hidden categories do (#5562).
    @ViewBuilder fileprivate var hiddenGroupMenu: some View {
        Menu {
            ForEach(hiddenGroups, id: \.self) { value in
                Button(value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value)) {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, false, current: groups)
                }
            }
            Divider()
            Button(L10n.text("Show All")) { store.tabLayout.showAll(scope: groupPinScope) }
        } label: {
            FilterChipLabel(title: L10n.text("Hidden"))
        }
    }
}
#endif

#if os(tvOS)
/// A living-room channel guide, with what's on now and next when the playlist has a program guide (#802).
private struct TVChannelGuide: View {
    let source: LiveSource
    let channels: [Channel]
    let filtered: [Channel]
    let channelsByID: [String: Channel]
    let groups: [String]
    let hasFavorites: Bool
    @Binding var query: String
    @Binding var group: String?
    @Binding var showsFavorites: Bool
    let loading: Bool
    let refreshing: Bool
    let error: String?
    let guideNote: String?
    let reload: () -> Void
    let guideEditor: () -> GuideAddressEditor
    @Environment(Store.self) private var store
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedChannel: String?
    @FocusState private var searchFocused: Bool
    @State private var highlightedID: String?
    @State private var previewID: String?
    @State private var showingSearch = false
    /// Groups hidden from this playlist's row (#5562), as on iPhone, iPad and Mac.
    private var hiddenGroups: [String] { groups.filter { store.tabLayout.isHidden(scope: groupPinScope, id: $0) } }
    private var shownGroups: [String] { groups.filter { !store.tabLayout.isHidden(scope: groupPinScope, id: $0) } }
    private var highlighted: Channel? { highlightedID.flatMap { channelsByID[$0] } ?? filtered.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 18) {
                Text(source.name).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Spacer()
                Button { showingSearch = true } label: {
                    Label(query.isEmpty ? L10n.text("Search channels") : query, systemImage: "magnifyingglass")
                        .lineLimit(1)
                }.controlButton().focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark") }
                        .controlButton().accessibilityLabel(L10n.text("Clear search"))
                }
                ChannelResponseTimesButton().controlButton()
                RouteLink { guideEditor() } label: { Image(systemName: "calendar") }
                    .controlButton().accessibilityLabel(L10n.text("Program Guide"))
                Button(action: reload) { Image(systemName: "arrow.clockwise") }
                    .controlButton().disabled(refreshing).accessibilityLabel(L10n.text("Refresh"))
            }
            .tvFocusSection()
            // Up from below comes back to Search, where Down left, rather than the end of the bar.
            .defaultFocus($searchFocused, true, priority: .userInitiated)

            if let channel = highlighted {
                HStack(alignment: .center, spacing: 48) {
                    VStack(alignment: .leading, spacing: 18) {
                        Label(L10n.text("Live TV"), systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 21, weight: .semibold)).foregroundStyle(.secondary)
                        Text(channel.displayName).font(.system(size: 52, weight: .bold)).lineLimit(2)
                            .accessibilityIdentifier("live.guide.highlight")
                        HStack(spacing: 18) {
                            Text(channel.displayGroup)
                            if store.isFavorite(channel) { Image(systemName: "heart.fill") }
                        }.font(.system(size: 24)).foregroundStyle(.secondary)
                        NowAndNext(channel: channel).font(.system(size: 24))
                        if let guideNote { Text(guideNote).font(.system(size: 21)).foregroundStyle(Brand.amber).lineLimit(2) }
                        ProgrammeCatchupButton(channel: channel, play: watch).controlButton()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    TVGuideLogo(channel: channel, size: 112)
                        .frame(width: 350, height: 198)
                        .background(TVStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                        // Mount the AVPlayer and its layer once focus has settled.
                        .overlay {
                            if previewID == channel.id {
                                LiveChannelPreview(channel: channel).id(channel.id)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .frame(minHeight: 218)
                // The full width is one section, so Down from anywhere in the top bar reaches Replay Programs (at the
                // left, it was out of line with the search button) before the groups, and Up from the groups returns.
                .tvFocusSection()
            }

            if !channels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if hasFavorites { favoritesCategory }
                        category(L10n.text("All"), value: nil)
                        ForEach(store.pinnedTabs.arrange(shownGroups, scope: groupPinScope, id: \.self), id: \.self) { value in
                            category(value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value), value: value)
                        }
                        if !hiddenGroups.isEmpty { hiddenGroupsCategory }
                    }.padding(4)
                }.scrollClipDisabled().tvFocusSection()
            }

            if loading {
                LoadingCard(maxWidth: LoadingCard.compact) { .server(source.url.host(), title: L10n.text("Loading channels…")) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                ErrorState(title: L10n.text("Unable to Load Channels"),
                           message: shown.message,
                           details: shown.details, retry: reload,
                           // A dead playlist can be removed right here (#3120), but only when it was added as its
                           // own subscription; built-in platforms and subscription-member playlists can only be
                           // hidden, so the button is hidden otherwise.
                           alternate: store.playlistSubscription(source).map { entry in
                               (L10n.text("Remove Playlist"), "trash", { store.removeSubscription(entry); dismiss() })
                           },
                           goBack: { dismiss() }, busy: refreshing)
                Spacer()
            } else if filtered.isEmpty {
                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Channels"), fills: true)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L10n.text("Channels: %lld", filtered.count))
                        Spacer()
                        Text(L10n.text("Live TV"))
                    }.font(.system(size: 20)).foregroundStyle(.secondary)
                    LineCheckNote().font(.system(size: 20)).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filtered) { channel in
                                channelRow(channel)
                                    .focused($focusedChannel, equals: channel.id)
                                    .remotePlay { watch(channel) }
                            }
                        }.padding(4)
                    }.scrollClipDisabled().tvFocusSection()
                }
            }
        }
        .padding(.horizontal, Layout.gutter).padding(.top, 24).padding(.bottom, 24)
        .screenBackdrop()
        .toolbar(.hidden, for: .navigationBar)
        .remotePage(.channels)
        .onChange(of: store.playing?.id) { last, current in
            guard current == nil, let last, !TVRemote.enabled(TVRemote.forget),
                  filtered.contains(where: { $0.id == last }) else { return }
            focusedChannel = last
        }
        .task(id: focusedChannel) {
            previewID = nil
            guard let id = focusedChannel, let channel = channelsByID[id] else { return }
            do {
                // Avoid laying out the guide header or opening streams while the remote is passing through rows.
                try await Task.sleep(for: .milliseconds(150))
                highlightedID = id
                guard !TVRemote.enabled(TVRemote.noLivePreview), LiveChannelPreview.previews(channel.url) else { return }
                try await Task.sleep(for: .milliseconds(850))
                previewID = id
            } catch { }
        }
        #if DEBUG
        // `-qaGuideFocus <index>` puts focus on that channel once the list shows, for the preview (#3843).
        .task(id: filtered.count) {
            let index = UserDefaults.standard.integer(forKey: "qaGuideFocus")
            guard index > 0, filtered.indices.contains(index - 1) else { return }
            try? await Task.sleep(for: .seconds(1))
            focusedChannel = filtered[index - 1].id
        }
        #endif
        .fullScreenCover(isPresented: $showingSearch) {
            NavigationStack {
                let matches = matchingChannels(channels, group: group, query: query)
                    .filter { !showsFavorites || store.isFavorite($0) }
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(matches) { channel in
                            Button {
                                showingSearch = false
                                watch(channel)
                            } label: {
                                HStack(spacing: 24) {
                                    TVGuideLogo(channel: channel, size: 54)
                                    Text(channel.displayName)
                                    Spacer()
                                    Image(systemName: "play.fill")
                                }.padding(20)
                            }.buttonStyle(TVGuideRowStyle())
                        }
                        if matches.isEmpty { Text(L10n.text("No Matching Channels")) }
                    }.padding(48)
                }
                .pageSearchable(text: $query, prompt: L10n.text("Search channels"))
                .screenBackdrop()
            }.onExitCommand { showingSearch = false }
        }
    }

    private var groupPinScope: String { PinnedTabs.scope(kind: "live", owner: source.id) }
    /// Opens the hidden groups, each of which shows again when chosen.
    private var hiddenGroupsCategory: some View {
        Menu {
            ForEach(hiddenGroups, id: \.self) { value in
                Button(value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value)) {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, false, current: groups)
                }
            }
            Divider()
            Button(L10n.text("Show All")) { store.tabLayout.showAll(scope: groupPinScope) }
        } label: {
            Text(L10n.text("Hidden"))
        }
        .buttonStyle(TVGuideCategoryStyle(selected: false))
    }


    private var favoritesCategory: some View {
        Button { selectFavorites() } label: {
            Image(systemName: "heart.fill").font(.system(size: 20, weight: .semibold))
        }
        .buttonStyle(TVGuideCategoryStyle(selected: showsFavorites))
        .accessibilityLabel(L10n.text("Favorited"))
        .accessibilityAddTraits(showsFavorites ? [.isSelected] : [])
        .accessibilityIdentifier("live.channels.favorites")
    }
    @ViewBuilder private func category(_ title: String, value: String?) -> some View {
        let pinned = value.map { store.pinnedTabs.contains(scope: groupPinScope, id: $0) } ?? false
        let button = Button { selectGroup(value) } label: {
            HStack(spacing: 8) {
                if pinned { Image(systemName: "pin.fill").font(.system(size: 16)) }
                Text(title)
            }
        }
        .buttonStyle(TVGuideCategoryStyle(selected: group == value && !showsFavorites))
        .accessibilityAddTraits(group == value && !showsFavorites ? [.isSelected] : [])
        // "All" (nil) is the row's fixed head: only the source's own groups pin.
        if let value {
            button.contextMenu {
                PinTabButton(pinned: pinned) {
                    store.pinnedTabs.toggle(scope: groupPinScope, id: value)
                    if !pinned { selectGroup(value) }
                }
                Button {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, true, current: groups)
                    if group == value { selectGroup(nil) }
                } label: { Label(L10n.text("Hide"), menuIcon: "eye.slash") }
            }
        } else {
            button.accessibilityIdentifier("live.channels.all")
        }
    }

    private func selectGroup(_ value: String?) {
        showsFavorites = false
        group = value
        focusedChannel = nil
        highlightedID = nil
        previewID = nil
    }

    private func selectFavorites() {
        showsFavorites = true
        group = nil
        focusedChannel = nil
        highlightedID = nil
        previewID = nil
    }

    private func watch(_ channel: Channel) {
        let lineup = LiveLineup(title: source.name, channels: channels)
        store.watch(channel, in: lineup, guide: guide, source: source)
        if !TVRemote.enabled(TVRemote.allChannels), filtered.count != channels.count {
            store.remoteLineup = LiveLineup(title: source.name, channels: filtered)
        }
    }

    private func channelRow(_ channel: Channel) -> some View {
        Button { watch(channel) } label: {
            HStack(spacing: 26) {
                TVGuideLogo(channel: channel, size: 52).frame(width: 100)
                Rectangle().fill(.primary.opacity(0.12)).frame(width: 1, height: 48)
                Text(channel.displayName).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 20)
                NowOnText(channel: channel, otherwise: channel.displayGroup).font(.system(size: 22)).opacity(0.65).lineLimit(1)
                ChannelResponseBadge(channel: channel).font(.system(size: 20)).opacity(0.75)
                if store.isFavorite(channel) { Image(systemName: "heart.fill").font(.system(size: 20)) }
                Image(systemName: "play.fill").font(.system(size: 20)).frame(width: 44)
            }.padding(.horizontal, 22).frame(height: 90)
        }
        .buttonStyle(TVGuideRowStyle())
        .contextMenu {
            Button { store.toggleFavorite(channel) } label: {
                Label(store.isFavorite(channel) ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name),
                      systemImage: store.isFavorite(channel) ? "heart.slash" : "heart")
            }
            ChannelLineMenuItems(channel: channel)
        }
        .accessibilityLabel("\(channel.name), \(channel.displayGroup), \(L10n.text("Play"))")
    }
}

private struct TVGuideLogo: View {
    let channel: Channel
    let size: CGFloat
    @State private var loaded: (url: URL, image: CGImage)?

    private var image: CGImage? {
        guard let url = channel.logo else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return PosterPalette.cachedImage(url)
    }

    var body: some View {
        ZStack {
            Text(String(channel.name.prefix(1))).font(.system(size: size * 0.55, weight: .bold))
                .foregroundStyle(Color.white)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(5).background(TVStyle.raised)
            }
        }.frame(width: size, height: size)
            .background(TVStyle.raised, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: channel.logo) {
                guard let url = channel.logo, image == nil,
                      let bitmap = await PosterPalette.image(url), !Task.isCancelled else { return }
                loaded = (url, bitmap)
            }
    }
}

private struct TVGuideRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background(focused ? Color.white : TVStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                .scaleEffect(configuration.isPressed ? 0.99 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

private struct TVGuideCategoryStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Category(configuration: configuration, selected: selected) }
    private struct Category: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label.font(.system(size: 23, weight: .semibold))
                .padding(.horizontal, 24).padding(.vertical, 13)
                .foregroundStyle(selected ? Brand.onAccent : Color.white)
                .background(selected ? Brand.accent : TVStyle.raised, in: Capsule())
                .overlay { Capsule().strokeBorder(focused ? Color.white : .clear, lineWidth: 3).padding(-5) }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
        }
    }
}
#endif

struct FavoritesView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var openedFromHistory = false
    /// The kind the chips show alone, e.g. only live channels (#480), or one of the viewer's folders as
    /// `folder:<id>` (#1540); empty shows every kind. An older build reads a folder's value as no kind: everything.
    @AppStorage("favoritesFilter") private var filterKind = ""
    /// What the page's search looks for (#7271).
    @State private var query = ""
    /// How each kind is ordered (#7190); pinned favorites come first in every order.
    @StoredSetting(FavoriteSort.key) private var sort = FavoriteSort.added
    #if !os(tvOS)
    /// Two posters to a row on a phone, or the usual three (#4469).
    @StoredSetting(FavoritePosterSize.key) private var posterSize = FavoritePosterSize.medium
    @State private var naming: FavoriteFolderNaming?
    #endif
    /// The chosen folder while it exists.
    private var folder: FavoriteFolder? {
        guard !openedFromHistory, filterKind.hasPrefix(Self.folderPrefix) else { return nil }
        return store.favorites.folder(id: String(filterKind.dropFirst(Self.folderPrefix.count)))
    }
    private static let folderPrefix = "folder:"
    /// The chosen kind while there are favorites of it; else everything, so the page is never empty.
    private var filter: FavoriteKind? {
        guard !openedFromHistory else { return nil }
        return FavoriteKind(rawValue: filterKind).flatMap { visibleKinds.contains($0) ? $0 : nil }
    }
    /// The visible favorites the page shows: in the chosen folder, found by the search, pinned ones first, then in the
    /// chosen order.
    private func shelf() -> [FavoriteItem] {
        var items = store.visibleFavorites(filmsOnly: openedFromHistory)
        if let folder {
            let keys = Set(folder.keys)
            items = items.filter { keys.contains($0.key) }
        }
        items = Favorites.matching(items, query)
        return Favorites.arranged(items, sort: sort, pins: store.favorites.pins, watched: sort == .watched ? lastWatched : [:])
    }
    /// When each title was last played, by its place in Continue Watching.
    private var lastWatched: [String: Date] {
        var dates: [String: Date] = [:]
        for entry in store.playbackHistory.entries {
            let scope = EpisodeSkipSettings.scope(origin: entry.context.origin, source: entry.context.sourceKey, video: entry.context.videoID)
            if entry.updatedAt > dates[scope] ?? .distantPast { dates[scope] = entry.updatedAt }
        }
        return dates
    }
    private func shows(_ kind: FavoriteKind, in shelf: [FavoriteItem]) -> Bool {
        (filter == nil || filter == kind) && shelf.contains { $0.kind == kind }
    }
    /// Whether the movies starred on Discover show here too (#6854). Off by default: then this page is as it was.
    @StoredSetting("favorites.discoverMovies") private var showsDiscoverMovies = false
    /// The movies favorited from Discover (#2782) live in their own store, not among the hearted kinds above;
    /// when the viewer asks for them they show with everything, and with Films, which is what they are (#6854). They
    /// are in no folder.
    private var movies: [FollowedTitle] {
        guard showsDiscoverMovies, folder == nil, filter == nil || filter == .video else { return [] }
        let titles = store.followedTitles.titles
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return titles }
        return titles.filter { SourceNameMatch.matches(typed, $0.name) }
    }
    private var visibleKinds: [FavoriteKind] {
        let items = store.visibleFavorites(filmsOnly: openedFromHistory)
        let visible = Set(items.map(\.kind))
        let hasMovies = showsDiscoverMovies && !store.followedTitles.titles.isEmpty
        let order: [FavoriteKind] = openedFromHistory ? [.video, .episode] : [.video, .live, .episode, .music, .cloud]
        return order.filter { visible.contains($0) || ($0 == .video && hasMovies) }
    }

    var body: some View {
        let kinds = visibleKinds
        Group {
            if kinds.isEmpty {
                if openedFromHistory {
                    EmptyPage(symbol: AppSection.favorites.icon, title: L10n.text("No Film Favorites Yet"),
                              message: L10n.text("Films and episodes you save appear here."),
                              action: AppSection.sites.title, actionSymbol: AppSection.sites.icon, perform: { store.section = .sites })
                } else {
                    EmptyPage(symbol: AppSection.favorites.icon, title: L10n.text("No Favorites Yet"),
                              message: L10n.text("Save a live channel, a video, an episode, a song, or a cloud file with the heart."),
                              action: AppSection.live.title, actionSymbol: AppSection.live.icon, perform: { store.section = .live })
                }
            } else {
                let shelf = shelf()
                let movies = movies
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        if let error = store.favorites.persistenceError {
                            StatusNotice(text: L10n.text("Unable to save favorites: %@", error))
                        }
                        if !openedFromHistory { filterBar }
                        if shelf.isEmpty && movies.isEmpty {
                            if !query.isEmpty {
                                EmptyResults.search(query)
                            } else if folder != nil {
                                EmptyResults(symbol: "folder", title: L10n.text("No Favorites in This Folder"),
                                             message: L10n.text("Add favorites to this folder from their menus."))
                            }
                        }
                        if shows(.live, in: shelf) { liveSection(shelf) }
                        if shows(.video, in: shelf) { filmSection(shelf) }
                        if !movies.isEmpty { movieSection(movies) }
                        if shows(.episode, in: shelf) { episodeSection(shelf) }
                        if shows(.music, in: shelf) { musicSection(shelf) }
                        if shows(.cloud, in: shelf) { cloudSection(shelf) }
                    }
                    .pageContainer()
                }
                .catalogSearchable(text: $query, prompt: L10n.text("Search Favorites"))
            }
        }
        .screenBackdrop()
        #if os(tvOS)
        .screenTitle(L10n.text("Film Favorites"), shown: openedFromHistory)
        .remotePage(.favorites)
        #else
        .screenTitle(openedFromHistory ? L10n.text("Film Favorites") : L10n.text("Favorites"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(AppSection.history.title, systemImage: AppSection.history.icon) {
                    if openedFromHistory { dismiss() } else { store.section = .history }
                }
                .help(AppSection.history.title)
                .accessibilityIdentifier("favorites.history")
            }
            if !openedFromHistory, !store.visibleFavorites.isEmpty {
                ToolbarItem(placement: .primaryAction) { optionsMenu }
            }
        }
        #endif
        #if !os(tvOS)
        .favoriteFolderNaming($naming) { filterKind = Self.folderPrefix + $0 }
        #if DEBUG
        // `-qaFavoritesQuery <text>` opens the page with that search typed.
        .onAppear { if let typed = UserDefaults.standard.string(forKey: "qaFavoritesQuery") { query = typed } }
        #endif
        .environment(\.favoritesShelf, FavoriteShelfActions(newFolder: { naming = .new($0) }))
        #else
        .environment(\.favoritesShelf, FavoriteShelfActions(newFolder: nil))
        #endif
    }

    #if !os(tvOS)
    /// Order, poster size and the viewer's folders, in the bar.
    private var optionsMenu: some View {
        Menu {
            sortPicker
            Picker(L10n.text("Poster Size"), menuIcon: "square.grid.2x2", selection: $posterSize) {
                Label(L10n.text("Large"), menuIcon: "square.grid.2x2").tag(FavoritePosterSize.large)
                Label(L10n.text("Medium"), menuIcon: "square.grid.3x3").tag(FavoritePosterSize.medium)
            }
            .pickerStyle(.inline)
            Divider()
            Button(L10n.text("New Folder…"), menuIcon: "folder.badge.plus") { naming = .new(nil) }
                .accessibilityIdentifier("favorites.newFolder")
            if let folder {
                Button(L10n.text("Rename Folder…"), menuIcon: "pencil") { naming = .rename(folder) }
                Button(L10n.text("Delete Folder"), menuIcon: "trash", role: .destructive) {
                    withAnimation(.smooth) { filterKind = ""; store.favorites.deleteFolder(folder.id) }
                }
            }
        } label: {
            Label(L10n.text("View Options"), systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("favorites.options")
        .help(L10n.text("View Options"))
    }
    #endif

    private var sortPicker: some View {
        Picker(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down", selection: $sort) {
            Label(L10n.text("Date Added"), menuIcon: "calendar").tag(FavoriteSort.added)
            Label(L10n.text("Name"), menuIcon: "textformat").tag(FavoriteSort.name)
            Label(L10n.text("Recently Watched"), menuIcon: "clock").tag(FavoriteSort.watched)
            Label(L10n.text("By Source"), menuIcon: "square.stack").tag(FavoriteSort.source)
        }
        .pickerStyle(.inline)
    }

    /// One chip per kind that has favorites, with the sections' own names, then one per folder (#1540). Apple TV leads
    /// with the order, which its page has no bar for.
    @ViewBuilder private var filterBar: some View {
        let folders = store.favorites.folders
        #if os(tvOS)
        let shown = true
        #else
        let shown = visibleKinds.count > 1 || !folders.isEmpty
        #endif
        if shown {
            ChipRow {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        #if os(tvOS)
                        Menu { sortPicker } label: {
                            Label(L10n.text("Sort By"), systemImage: "arrow.up.arrow.down").lineLimit(1).fixedSize()
                        }
                        .controlButton()
                        #endif
                        Chip(title: L10n.text("All"), selected: filter == nil && folder == nil) { filterKind = "" }
                        if visibleKinds.count > 1 {
                            ForEach(visibleKinds, id: \.self) { kind in
                                Chip(title: title(kind), selected: filter == kind) { filterKind = kind.rawValue }
                                    .accessibilityIdentifier("favorites.filter.\(kind.rawValue)")
                            }
                        }
                        ForEach(folders) { item in
                            Chip(title: item.name, selected: folder?.id == item.id, symbol: "folder") {
                                filterKind = Self.folderPrefix + item.id
                            }
                            .accessibilityIdentifier("favorites.folder.\(item.name)")
                            #if !os(tvOS)
                            .contextMenu {
                                Button(L10n.text("Rename Folder…"), menuIcon: "pencil") { naming = .rename(item) }
                                Button(L10n.text("Delete Folder"), menuIcon: "trash", role: .destructive) {
                                    withAnimation(.smooth) {
                                        if folder?.id == item.id { filterKind = "" }
                                        store.favorites.deleteFolder(item.id)
                                    }
                                }
                            }
                            #endif
                        }
                    }
                }.padding(.vertical, 4)
            }
            .tvFocusSection()
        }
    }

    private func title(_ kind: FavoriteKind) -> String {
        switch kind {
        case .live: L10n.text("Live TV")
        case .video: L10n.text("Films")
        case .episode: L10n.text("Saved Episodes")
        case .music: L10n.text("Liked Songs")
        case .cloud: L10n.text("Cloud Files")
        }
    }

    private var posterColumns: [GridItem] {
        #if os(tvOS)
        Layout.posterColumns
        #else
        posterSize.columns
        #endif
    }

    /// A kind's favorites as poster cards; ordered by source, each source's under its own name (#4657).
    @ViewBuilder private func posterGrid<Card: View>(_ items: [FavoriteItem], @ViewBuilder card: @escaping (FavoriteItem) -> Card) -> some View {
        if sort == .source {
            let pinned = items.filter { store.favorites.isPinned($0) }
            let groups = FavoriteSourceGroup.make(items.filter { !store.favorites.isPinned($0) })
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if !pinned.isEmpty { sourceGrid(L10n.text("Pinned"), pinned, card: card) }
                ForEach(groups) { group in sourceGrid(group.name, group.items, card: card) }
            }
        } else {
            LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(items) { card($0) }
            }
            .levelsPosterTitles()
        }
    }

    private func sourceGrid<Card: View>(_ name: String, _ items: [FavoriteItem], @ViewBuilder card: @escaping (FavoriteItem) -> Card) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            Text(name).font(.headline).foregroundStyle(.secondary).lineLimit(1)
            LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(items) { card($0) }
            }
            .levelsPosterTitles()
        }
    }

    /// Whether a channel's card has a menu of its own showing Pin to Top and the folders: iPhone, iPad and
    /// Mac do, previewable or not (#7593); Apple TV's card has none, so the page adds one.
    private static var hasOwnMenu: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    private func liveSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Live TV"))
            LazyVGrid(columns: Layout.channelColumns, spacing: 12) {
                ForEach(shelf.filter { $0.kind == .live }) { item in
                    if case .live(let channel) = item {
                        // The other favorite channels are the ones to switch through in the player (#1010).
                        ChannelCard(channel: channel, showsStatus: true, compact: Layout.usesCompactChannelCards) { store.watchFavorite($0) }
                            .favoriteMenu(item, name: channel.name, hasMenu: Self.hasOwnMenu)
                    }
                }
            }
        }
        .tvFocusSection()
    }

    private func filmSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Films"))
            posterGrid(shelf.filter { $0.kind == .video }) { item in
                if case .video(let video) = item { FavoriteFilmCard(video: video) }
            }
        }
        .tvFocusSection()
    }

    /// The movies starred on Discover (#2782), as its own shelf draws them; the star promised Favorites, so
    /// they are here too, not only on Discover (#6854).
    private func movieSection(_ titles: [FollowedTitle]) -> some View {
        let sources = movieSourceNames
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Favorite Movies"))
            LazyVGrid(columns: Layout.posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(titles) { title in
                    DiscoverFavoriteLink(title: title) {
                        VStack(alignment: .leading, spacing: 4) {
                            DiscoverFavoriteTile(title: title, width: Layout.posterMin)
                            if let source = title.viewingSource, let name = sources[source] {
                                Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                                    .frame(width: Layout.posterMin, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .tvFocusSection()
        // The tiles' scores, as on Discover's shelf: kept without scores, the Worker has them.
        .task(id: titles.map(\.id)) { await LibraryRatings.shared.load(titles.map(\.ratingTitle)) }
    }

    /// Discover records a source only when it has already matched the movie to a catalog.
    private var movieSourceNames: [ViewingSource: String] {
        guard let config = store.subscription, store.followedTitles.titles.contains(where: { $0.viewingSource != nil }) else { return [:] }
        var names: [ViewingSource: String] = [:]
        for site in config.sites {
            let source = ViewingSource(origin: site.origin(or: config.origin), sourceKey: site.sourceKey)
            names[source] = SourceLabel(site.name).text
        }
        return names
    }

    private func episodeSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Saved Episodes"))
            posterGrid(shelf.filter { $0.kind == .episode }) { item in
                if case .episode(let episode) = item { FavoriteEpisodeCard(episode: episode) }
            }
        }
        .tvFocusSection()
    }

    private func musicSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Liked Songs"))
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                ForEach(shelf.filter { $0.kind == .music }) { item in
                    if case .music(let saved) = item {
                        let track = store.favorites.liked(saved)
                        HStack(spacing: 10) {
                            // Its menu (FavoriteMenuButton) has Pin to Top and the folders here.
                            MusicTrackRow(track: track, showsFavoriteMark: false) { store.music.play(track) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            // The row's own menu has Unlike, which is how the remote removes it.
                            #if !os(tvOS)
                            FavoriteHeartButton(item: .music(track), name: track.title)
                                .fixedSize()
                            #endif
                        }
                    }
                }
            }
        }
        .tvFocusSection()
    }

    private func cloudSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Cloud Files"))
            LazyVStack(alignment: .leading, spacing: Layout.cardSpacing) {
                ForEach(shelf.filter { $0.kind == .cloud }) { item in
                    if case .cloud(let file) = item { FavoriteCloudRow(file: file) }
                }
            }
        }
        .tvFocusSection()
    }
}

private struct FavoriteLiveAreasSection: View {
    let areas: [FavoriteLiveArea]
    let platforms: [LivePlatform]
    let rooms: [LiveRoom]

    var body: some View {
        VStack(alignment: .leading, spacing: LivePreviewMetrics.headerSpacing) {
            HStack {
                SectionHeader(title: L10n.text("Favorite Live Categories"))
                Spacer(minLength: 0)
                if areas.count > LivePreviewMetrics.limit {
                    LiveSeeAllLink(id: "live.favoriteCategories.seeAll") { FavoriteLiveAreasPage() }
                }
            }
            LivePreviewGrid(count: areas.count, singleRow: true) {
                ForEach(areas.prefix(LivePreviewMetrics.limit)) { favorite in
                    FavoriteLiveAreaCard(favorite: favorite,
                                         platform: platforms.first { $0.id == favorite.platformID },
                                         preview: true, rooms: rooms)
                }
            }
        }
        .tvFocusSection()
    }
}

private struct FavoriteLiveAreasPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    private var compact: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    var body: some View {
        ScrollView {
            Group {
                if store.favorites.liveAreas.isEmpty {
                    Text(L10n.text("No Favorites Yet")).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    FavoriteLiveAreasGrid(areas: store.favorites.liveAreas,
                                          platforms: store.allLiveSources.compactMap(\.platform), compact: compact)
                }
            }.pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Favorite Live Categories"))
        #if os(iOS)
        .background { EdgeSwipeBack(enabled: true, hidesNavigationBar: false, goBack: { dismiss() }) }
        #endif
    }
}

private struct FavoriteLiveAreasGrid: View {
    let areas: [FavoriteLiveArea]
    let platforms: [LivePlatform]
    let compact: Bool

    var body: some View {
        let columns = compact ? Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2)
            : [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)]
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(areas) { favorite in
                FavoriteLiveAreaCard(favorite: favorite,
                                     platform: platforms.first { $0.id == favorite.platformID })
            }
        }
    }
}

private struct FavoriteLiveAreaCard: View {
    @Environment(Store.self) private var store
    let favorite: FavoriteLiveArea
    let platform: LivePlatform?
    var preview = false
    var rooms: [LiveRoom] = []

    var body: some View {
        Group {
            if let platform {
                RouteLink { LivePlatformView(platform: platform, fixedArea: favorite.area) } label: { label }
            } else {
                Button { store.error = L10n.text("This live platform is unavailable.") } label: { label }
            }
        }
        .panelCardButton(cornerRadius: LiveBannerMetrics.radius)
        .contextMenu {
            Button(L10n.text("Remove from Favorites"), systemImage: "heart.slash") { store.favorites.toggle(favorite) }
        }
        .accessibilityIdentifier("live.favoriteCategory.\(favorite.platformID).\(favorite.area.id)")
    }

    @ViewBuilder private var label: some View {
        if preview, let platform {
            let cover = rooms.first { $0.platform.id == platform.id && $0.area == favorite.area.name && $0.cover != nil }?.cover
            LivePreviewCard(title: favorite.area.name, badge: platform.brandName) {
                LiveDestinationArtwork(platform: platform, cover: cover, symbol: "heart.fill")
            }
        } else {
            LiveCategoryCard(platform: platform, title: favorite.area.name,
                             subtitle: platform?.name ?? favorite.platformName)
        }
    }
}

/// Opens a saved film on its detail page, or reports that the source is gone.
struct FavoriteVideoOpener<Label: View>: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    private let video: FavoriteVideo
    private let label: Label

    init(video: FavoriteVideo, @ViewBuilder label: () -> Label) {
        self.video = video
        self.label = label()
    }

    var body: some View {
        if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
            RouteLink { VideoDetailView(video: listing, client: client) } label: { label }
                .buttonStyle(IgnoreStripDragCardStyle(drag: drag))
        #if os(tvOS)
        .remoteVideo(listing, client)
        #endif
        } else {
            Button {
                if drag?.active != true { store.reportMissingFavoriteSource() }
            } label: { label }
            .cardButton()
        }
    }
}

/// NavigationLink activates on mouse-up; ignore that click while the home strip is dragging.
private struct IgnoreStripDragCardStyle: PrimitiveButtonStyle {
    var drag: StripDrag?
    func makeBody(configuration: Configuration) -> some View {
        Button {
            if drag?.active != true { configuration.trigger() }
        } label: {
            configuration.label
        }
        .cardButton()
    }
}

/// A saved film. The heart is a sibling of the poster button, so it does not open the title.
private struct FavoriteFilmCard: View {
    let video: FavoriteVideo
    @State private var hovering = false
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #else
        true
        #endif
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            FavoriteVideoOpener(video: video) {
                VStack(alignment: .leading, spacing: 6) {
                    if let listing = video.listingVideo() {
                        PosterCard(video: listing)
                    } else {
                        Text(video.videoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    }
                    if !sourceName.isEmpty {
                        Text(sourceName).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .favoriteMenu(.video(video), name: video.videoName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .video(video), name: video.videoName, onArtwork: true, revealed: heartRevealed)
                .fixedSize()
                .padding(8)
            #endif
        }
        #if os(macOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
    }

    private var sourceName: String { SourceLabel(video.sourceName).text }
}

/// A saved episode. Playing it does not remove the film favorite, and the heart removes only this episode.
private struct FavoriteEpisodeCard: View {
    @Environment(Store.self) private var store
    let episode: FavoriteEpisode
    @State private var hovering = false
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #else
        true
        #endif
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button { store.play(episode) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if let listing = episode.video.listingVideo() {
                        PosterCard(video: listing)
                    } else {
                        Text(episode.video.videoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    }
                    Text(episodeLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardButton()
            #if os(tvOS)
            .remotePlay { store.play(episode) }
            #endif
            .favoriteMenu(.episode(episode), name: episode.video.videoName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .episode(episode), name: episode.video.videoName, onArtwork: true, revealed: heartRevealed)
                .fixedSize()
                .padding(8)
            #endif
        }
        .overlay(alignment: .topTrailing) { if hovering { detailsLink.padding(8).transition(.opacity) } }
        #if !os(tvOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
    }

    private var episodeLine: String {
        let source = SourceLabel(episode.video.sourceName).text
        return source.isEmpty ? episode.episodeName : "\(episode.episodeName) · \(source)"
    }

    /// The title's page, where a click on the card only plays the episode. A pointer shows it, as on history cards.
    @ViewBuilder private var detailsLink: some View {
        if let listing = episode.video.listingVideo(), let client = store.catalogClient(for: episode.video) {
            RouteLink { VideoDetailView(video: listing, client: client) } label: {
                Image(systemName: "info").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).artworkBadge()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Show Details")).help(L10n.text("Show Details"))
        }
    }
}

/// A saved cloud file, using the same panel as a channel card and the file row's label.
private struct FavoriteCloudRow: View {
    @Environment(Store.self) private var store
    let file: FavoriteCloudFile

    var body: some View {
        let cloud = CloudFile(id: file.fileID, name: file.fileName, isFolder: false, size: file.size)
        let driveName = CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey
        HStack(spacing: 10) {
            Button { store.play(file) } label: {
                FileRowLabel(symbol: cloud.symbol, tint: cloud.tint, title: file.fileName, subtitle: driveName)
            }
            .glassRow()
            .favoriteMenu(.cloud(file), name: file.fileName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .cloud(file), name: file.fileName)
                .fixedSize()
            #endif
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel()
    }
}

struct ChannelLogo: View {
    let channel: Channel
    var size: CGFloat = 50
    private static let palette: [[Color]] = [
        [Brand.cyan, Color(red: 0.05, green: 0.36, blue: 0.75)], [Brand.indigo, Color(red: 0.20, green: 0.22, blue: 0.62)],
        [Brand.teal, Color(red: 0.04, green: 0.42, blue: 0.55)], [Color(red: 0.62, green: 0.50, blue: 1.0), Color(red: 0.32, green: 0.18, blue: 0.62)],
        [Color(red: 0.45, green: 0.66, blue: 0.95), Color(red: 0.16, green: 0.30, blue: 0.55)],
    ]
    private var colors: [Color] {
        Self.palette[channel.name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % Self.palette.count]
    }
    @State private var loaded: ChannelLogoArt?
    /// The loaded logo or, until it arrives, the one already decoded for this address, so a row made again draws it at once.
    private var art: ChannelLogoArt? {
        if let loaded, loaded.url == channel.logo { return loaded }
        return channel.logo.flatMap(ChannelLogoArt.cached)
    }
    var body: some View {
        #if os(tvOS)
        let size: CGFloat = 72
        #endif
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(channel.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(.system(size: size * 0.4, weight: .bold, design: .rounded)).foregroundStyle(.white)
            if let art {
                Image(decorative: art.image, scale: 1).resizable().scaledToFit().padding(size * 0.12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(art.plate)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .task(id: channel.logo) {
            guard let url = channel.logo, art == nil else { return }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            if let cached = ChannelLogoArt.cached(url) { loaded = cached; return }
            loaded = await ChannelLogoArt.load(url)
        }
    }
}

/// A channel's logo and the plate it sits on: light grey, or dark grey for a light logo with a transparent background,
/// whose white lettering vanished on the light plate (#3643).
struct ChannelLogoArt {
    let url: URL
    let image: CGImage
    let light: Bool
    var plate: Color { light ? Color(white: 0.24) : Color(white: 0.85) }

    // Even the preview is at most 64 pt on a phone. Use the same thumbnail key for reads and loads.
    private static let pixels = 192
    /// NSCache is safe from any thread; the tone is worked out once per logo.
    private nonisolated(unsafe) static let tones = NSCache<NSURL, NSNumber>()

    static func cached(_ url: URL) -> ChannelLogoArt? {
        guard let image = PosterPalette.cachedImage(url, pixels: pixels), let light = tones.object(forKey: url as NSURL) else { return nil }
        return ChannelLogoArt(url: url, image: image, light: light.boolValue)
    }

    /// Through the poster loader, which keeps logos on disk too: a long channel list no longer fetches them every visit.
    static func load(_ url: URL) async -> ChannelLogoArt? {
        guard let image = await PosterPalette.image(url, pixels: pixels) else { return nil }
        let light = tones.object(forKey: url as NSURL)?.boolValue ?? LogoTone.isLight(image)
        tones.setObject(NSNumber(value: light), forKey: url as NSURL)
        return ChannelLogoArt(url: url, image: image, light: light)
    }
}

struct ChannelCard: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    let channel: Channel
    /// Whether the card shows if the channel is on the air: the Favorites page does, where a room can be off.
    var showsStatus = false
    /// The two-across phone card: a logo, the channel and what's on, without the wide row's side buttons.
    var compact = false
    /// How the card plays its channel, when it is one of a list to switch through (#1010).
    var play: ((Channel) -> Void)? = nil
    var body: some View {
        Group {
            if compact { compactCard } else { regularCard }
        }
        #if os(tvOS)
        .remotePlay { if let play { play(channel) } else { store.playing = channel } }
        #endif
        #if os(iOS)
        // Not in a strip that reorders by dragging: there a long press starts a drag.
        .modifier(ChannelPreviewMenu(channel: channel, enabled: drag == nil) {
            if let play { play(channel) } else { store.playing = channel }
        })
        #elseif os(macOS)
        .contextMenu { FavoriteShelfMenuItems(item: .live(channel)); ChannelLineMenuItems(channel: channel) }
        #endif
    }

    private var regularCard: some View {
        let favorite = store.isFavorite(channel)
        return HStack(spacing: 10) {
            Button {
                guard drag?.active != true else { return }
                if let play { play(channel) } else { store.playing = channel }
            } label: {
                HStack(spacing: 14) {
                    ChannelLogo(channel: channel)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(channel.displayName).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            // How quickly it answers, with Response Times on (#3843).
                            ChannelResponseBadge(channel: channel).font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 0) {
                            // On the air or not, for a live room on the Favorites page.
                            if showsStatus, LiveStatusProbe.probes(channel) { LiveStatusBadge(channel: channel) }
                            // What's on now, when the playlist has a guide (#802).
                            NowOnText(channel: channel, otherwise: channel.displayGroup).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.rowCardButton()
            ProgrammeCatchupButton(channel: channel) { replay in
                if let play { play(replay) } else { store.playing = replay }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 44, height: 44)
            Button { if drag?.active != true { store.toggleFavorite(channel) } } label: {
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.title3).foregroundStyle(favorite ? Brand.rose : .secondary)
                    .frame(width: 44, height: 44).contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favorite ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name))
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel()
    }

    private var compactCard: some View {
        let favorite = store.isFavorite(channel)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 4) {
            Button {
                guard drag?.active != true else { return }
                if let play { play(channel) } else { store.playing = channel }
            } label: {
                HStack(spacing: 8) {
                    ChannelLogo(channel: channel, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        HStack(spacing: 4) {
                            if showsStatus, LiveStatusProbe.probes(channel) { LiveStatusBadge(channel: channel) }
                            NowOnText(channel: channel, otherwise: channel.displayGroup).lineLimit(1)
                        }
                        .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .rowCardButton()
            ProgrammeCatchupButton(channel: channel) { replay in
                if let play { play(replay) } else { store.playing = replay }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 26, height: 32)
            Button { if drag?.active != true { store.toggleFavorite(channel) } } label: {
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.footnote)
                    .foregroundStyle(favorite ? Brand.rose : .secondary)
                    .frame(width: 26, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favorite ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A phone shows dozens of these at once. Match the playlist rows without a glass effect per card.
        .background(Color.primary.opacity(0.035), in: shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false) }
    }
}

/// Every live platform and playlist with a tick: ticked ones show in Live TV, Watch Now and live search (#601, #783, #837).
/// The built-in platforms and a subscription's playlists can't be deleted on their own, so they are hidden; a playlist
/// added as its own subscription can be removed, and another one added, from here.
struct LiveSourcesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// False when the page is pushed, as from the Sources tab: a NavigationStack of its own inside a pushed page drew
    /// only a yellow warning sign, and the tab's stack then pushed blank pages until the app was quit (#3689). Pushed,
    /// it leaves Done out too, as Back takes the viewer out. No default, so every caller says which it is.
    private let presented: Bool
    init(presented: Bool) { self.presented = presented }
    @State private var removing: SubscriptionEntry?
    /// Groups folded away in the Hide or Show Live TV list, by section id, like Hide or Show Sources (#5568).
    @State private var collapsed = Set<String>()
    #if os(iOS)
    @State private var adding = false
    #endif
    #if !os(tvOS)
    @State private var choosesFile = false
    #endif

    private var platforms: [LiveSource] { store.allLiveSources.filter(\.isBuiltIn) }
    private var groups: [LivePlaylistGroup] { store.livePlaylistGroups(store.allLiveSources) }
    private var sections: [(id: String, title: String, sources: [LiveSource])] {
        (platforms.isEmpty ? [] : [("platforms", L10n.text("Live Platforms"), platforms)])
            + groups.map { ($0.id.isEmpty ? "playlists" : $0.id, $0.title ?? L10n.text("Live Playlists"), $0.sources) }
    }
    private func shown(_ source: LiveSource) -> Bool { !store.hiddenLiveSources.contains(source) }
    private func setHidden(_ sources: [LiveSource], _ hidden: Bool) {
        withAnimation(.smooth) { store.hiddenLiveSources.setHidden(sources, hidden: hidden) }
    }
    private var removeTitle: String { removing.map { L10n.text("Remove the playlist %@?", $0.title) } ?? "" }
    private var removingShown: Binding<Bool> { Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }) }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "eye.slash", title: L10n.text("Hide or Show Live TV"),
                          subtitle: L10n.text("Ticked platforms and playlists show in Live TV and Watch Now.")) {
            ForEach(sections, id: \.id) { section in
                TVSettingsSection(title: section.title) {
                    ForEach(section.sources) { source in
                        let isShown = shown(source)
                        Button { setHidden([source], isShown) } label: {
                            TVSettingsRowLabel(title: source.name, value: isShown ? nil : L10n.text("Hidden")) {
                                Image(systemName: isShown ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
                            }
                        }
                        .glassRow()
                        .accessibilityAddTraits(isShown ? [.isSelected] : [])
                        .contextMenu {
                            if let entry = store.playlistSubscription(source) {
                                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), menuIcon: "trash") }
                            }
                        }
                    }
                }
            }
            TVSettingsSection(footer: L10n.text("An M3U or TXT address, or a subscription with live playlists.")) {
                TVSettingsLink(title: L10n.text("Add Live Playlist")) { TVAddSubscriptionPage() }
            }
        }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible) { removeActions } message: { removeMessage }
        #else
        if presented {
            NavigationStack { editor }
            #if os(macOS)
            .frame(width: 480, height: 600)
            #endif
        } else {
            editor
        }
        #endif
    }

    #if !os(tvOS)
    private var editor: some View {
        List {
            Section {
                Text(L10n.text("Ticked platforms and playlists show in Live TV and Watch Now."))
                    .font(.subheadline).foregroundStyle(.secondary)
                    #if os(iOS)
                    .listRowBackground(Surface())
                    #endif
            } footer: {
                Text(L10n.text("Built-in platforms and a subscription's playlists can't be deleted, only hidden. A playlist added as its own subscription can be removed here."))
            }
            ForEach(sections, id: \.id) { section in
                let hidden = section.sources.filter { !shown($0) }
                let folded = collapsed.contains(section.id)
                Section {
                    if !folded {
                        ForEach(section.sources) { source in row(source) }
                    }
                } header: {
                    HStack(spacing: 12) {
                        Button {
                            withAnimation(.smooth) {
                                if folded { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: folded ? "chevron.right" : "chevron.down")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(section.title).lineLimit(1)
                            }
                        }
                        .accessibilityLabel(section.title)
                        Spacer(minLength: 8)
                        Button(L10n.text("Show All")) { setHidden(section.sources, false) }.disabled(hidden.isEmpty)
                        Button(L10n.text("Hide All")) { setHidden(section.sources, true) }.disabled(hidden.count == section.sources.count)
                    }
                    .buttonStyle(.borderless)
                    .textCase(nil)
                }
            }
            addSection
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(L10n.text("Hide or Show Live TV"))
        .toolbar {
            if presented {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold).accessibilityIdentifier("live.edit.done")
                }
            }
        }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible) { removeActions } message: { removeMessage }
        .copyingFileImporter(isPresented: $choosesFile, allowedContentTypes: SubscriptionFile.types, allowsMultipleSelection: true) { result in
            Task { await store.importSubscriptionFiles(result) }
        }
        #if os(iOS)
        .sheet(isPresented: $adding) { AddSubscriptionSheet() }
        #endif
    }
    #endif

    @ViewBuilder private var removeActions: some View {
        Button(L10n.text("Remove Playlist"), role: .destructive) { if let removing { store.removeSubscription(removing) } }
        Button(L10n.text("Cancel"), role: .cancel) {}
    }
    private var removeMessage: some View { Text(L10n.text("It was added as a subscription of its own, so the subscription is removed too.")) }

    #if !os(tvOS)
    private func row(_ source: LiveSource) -> some View {
        let isShown = shown(source)
        let entry = store.playlistSubscription(source)
        return Button { setHidden([source], isShown) } label: {
            HStack(spacing: 12) {
                Image(systemName: isShown ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(isShown ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                Group {
                    if let platform = source.platform { LivePlatformMark(platform: platform, size: 32) }
                    else { MonogramIcon(seed: source.name, label: SourceLabel(source.name), size: 32) }
                }
                .opacity(isShown ? 1 : 0.45)
                Text(source.name).font(.body.weight(.medium)).lineLimit(1)
                    .foregroundStyle(isShown ? Color.primary : Color.secondary)
                Spacer(minLength: 8)
                if !isShown { Text(L10n.text("Hidden")).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isShown ? [.isSelected] : [])
        .swipeActions {
            if let entry {
                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), systemImage: "trash") }
            }
        }
        .contextMenu {
            if let entry {
                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), menuIcon: "trash") }
            }
        }
        #if os(iOS)
        .listRowBackground(Surface())
        #endif
    }

    @ViewBuilder private var addSection: some View {
        @Bindable var store = store
        Section {
            #if os(iOS)
            Button { adding = true } label: { Label(L10n.text("Add Live Playlist"), systemImage: "plus") }
                .listRowBackground(Surface())
            #else
            TextField(L10n.text("Subscription URL (TVBox JSON, M3U or TXT)"), text: $store.subscriptionAddress)
                .autocorrectionDisabled()
                .onSubmit(add)
            Button(L10n.text("Add Live Playlist"), action: add)
                .disabled(store.importing || store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #endif
            Button { choosesFile = true } label: { Label(L10n.text("Add from File…"), systemImage: "doc.badge.plus") }
                .disabled(store.importing)
                #if os(iOS)
                .listRowBackground(Surface())
                #endif
        } footer: {
            if let error = store.importError { Text(error).foregroundStyle(Brand.amber) }
            else { Text(L10n.text("An M3U or TXT address, or a subscription with live playlists.")) }
        }
    }

    private func add() {
        Task { await store.importSubscription() }
    }
    #endif
}
