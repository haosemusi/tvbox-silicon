import SwiftUI
import TVCore

#if os(tvOS)
/// Watch Now on Apple TV, with rows of covers that lift under focus.
struct WatchNowTVPage: View {
    @Environment(Store.self) private var store
    let config: Subscription
    let sections: Set<HomeSection>

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) { rows }
                    // The first row starts below the sidebar's Watch Now pill.
                    .padding(.top, 150)
                    .padding(.bottom, 60)
            }
            .modifier(WatchNowRefresh(enabled: sections.contains(.recommendations)))
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #if DEBUG
            // `-qaScroll <row>` (recommendations, favorites) scrolls there, for screenshots.
            .task { if let target = QALaunch.scrollTarget { try? await Task.sleep(for: .seconds(8)); reader.scrollTo(target, anchor: .top) } }
            #endif
        }
        .screenBackdrop()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }

    @ViewBuilder private var rows: some View {
        if sections.contains(.recommendations) || sections.contains(.continueWatching) {
            RecommendationsView(config: config, showsContinueWatching: sections.contains(.continueWatching),
                                showsRecommendations: sections.contains(.recommendations))
                .pageContainer().id("recommendations")
        }
        if sections.contains(.favorites), !store.favorites.items.isEmpty {
            WatchNowTVRail(title: L10n.text("Favorites"), seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = .favorites }) {
                ForEach(Array(store.favorites.items.prefix(20))) { WatchNowTVFavorite(item: $0) }
            }
            .id("favorites")
        }
    }
}

/// A section's name, as Discover's: plain, large, and not a button.
struct WatchNowTVHeading: View {
    let title: String
    /// The page's margin: Discover's by default; Manga's pages keep their own.
    var gutter = DiscoverLayout.gutter
    var body: some View {
        Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
            .frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .padding(.horizontal, gutter)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section as a row of covers under its name.
struct WatchNowTVRail<Content: View>: View {
    let title: String
    var seeAll: WatchNowTVSeeAll? = nil
    var gutter = DiscoverLayout.gutter
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchNowTVHeading(title: title, gutter: gutter)
            WatchNowTVRow(seeAll: seeAll, gutter: gutter, content: content)
        }
    }
}

/// A row of covers with room for the focus lift. See All waits at the start of the row, as on Discover: a sliver in the
/// margin, invisible, that Left from the first cover lands on and opens; it closes again when focus leaves it.
struct WatchNowTVRow<Content: View>: View {
    var seeAll: WatchNowTVSeeAll? = nil
    var gutter = DiscoverLayout.gutter
    @ViewBuilder let content: () -> Content
    @FocusState private var seeAllFocused: Bool
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                if let seeAll { seeAll.revealing(revealed).focused($seeAllFocused) }
                content()
            }
            .padding(.leading, seeAll != nil && !revealed ? gutter - DiscoverLayout.spacing - 1 : gutter)
            .padding(.trailing, gutter).padding(.vertical, 24)
        }
        .scrollClipDisabled().scrollIndicators(.hidden)
        .focusSection()
        .onChange(of: seeAllFocused) { _, focused in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { revealed = focused }
        }
    }
}

/// A title as Discover shows one on the TV: the cover, lifted by the system under focus, over centred captions.
/// Landscape for videos whose covers are 16:9 (Bilibili's), at Discover's landscape width.
struct WatchNowTVCover: View {
    static let width = DiscoverLayout.posterWidth
    static let height = DiscoverLayout.posterWidth * 1.5
    static let landscapeWidth = DiscoverLayout.landscapeWidth
    static let landscapeHeight = DiscoverLayout.landscapeWidth * 9 / 16
    let title: String
    let detail: String
    let poster: URL?
    var headers: [String: String] = [:]
    var landscape = false
    /// A word on the cover's corner (LIVE), painted into it so it lifts with the picture.
    var badge: (text: String, color: Color)? = nil
    /// Square, at the poster's width: an album's or a playlist's cover.
    var square = false
    /// Shown until the cover loads, and when there is none.
    var symbol = "film"
    private var width: CGFloat { landscape ? Self.landscapeWidth : Self.width }
    private var height: CGFloat { landscape ? Self.landscapeHeight : square ? Self.width : Self.height }
    var body: some View {
        VStack(spacing: 5) {
            PosterImage(url: poster, headers: headers, symbol: symbol).frame(width: width, height: height)
                .coverOverlay(alignment: .topLeading) {
                    if let badge {
                        Text(badge.text).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(badge.color, in: Capsule()).padding(12)
                    }
                }
            VStack(spacing: 0) {
                Text(title).font(.system(size: 26))
                Text(detail.isEmpty ? " " : detail).font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1).cardCaption(drop: square ? 0.09 : 0.06)
        }
        .frame(width: width)
    }
}

/// The end of a row: a dim plate as tall as the covers that turns light under focus, as Discover's See All.
struct WatchNowTVSeeAll: View {
    let height: CGFloat
    var destination: Route? = nil
    var action: () -> Void = {}
    /// Hidden to a one-point sliver until the row opens it (`WatchNowTVRow`).
    private var isRevealed = true
    init(height: CGFloat, action: @escaping () -> Void) { self.height = height; self.action = action }
    init(height: CGFloat, route: Route) { self.height = height; self.destination = route }
    func revealing(_ revealed: Bool) -> Self { var copy = self; copy.isRevealed = revealed; return copy }
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        Button { if let destination { openRoute?(destination) } else { action() } } label: {
            VStack(spacing: 12) {
                Text(L10n.text("See All")).font(.system(size: 26, weight: .medium)).multilineTextAlignment(.center)
                Image(systemName: "chevron.right.circle.fill").font(.system(size: 26, weight: .medium))
            }
            .fixedSize()
            .frame(width: isRevealed ? 120 : 1, height: height)
            .clipped()
        }
        .buttonStyle(WatchNowTVPlateStyle())
        // Not 0: the focus engine passes over a fully transparent view, and Left from the first cover then opened the
        // sidebar instead of See All. A one-point sliver this faint is still invisible.
        .opacity(isRevealed ? 1 : 0.02)
        // As tall as a cover with its captions: it opens the row, and a lazy row takes its height from its first item.
        .frame(height: height + DiscoverLayout.captionHeight, alignment: .top)
        .accessibilityHidden(!isRevealed)
        .accessibilityLabel(L10n.text("See All"))
        .accessibilityIdentifier("watchnow.more")
    }
}

/// A card that draws its own plate: dim at rest, light with dark text and lifted under focus.
struct WatchNowTVPlateStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background(Color(white: focused ? 0.88 : 1, opacity: focused ? 1 : 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .scaleEffect(configuration.isPressed ? 1.04 : focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focused)
        }
    }
}

/// A favorite in the Favorites row: videos and episodes by their cover; channels, songs and drive files on a plate
/// with their logo, artwork or symbol, the same size. Press and hold removes it.
private struct WatchNowTVFavorite: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem

    var body: some View {
        switch item {
        case .video(let video):
            let cover = WatchNowTVCover(title: video.videoName, detail: SourceLabel(video.sourceName).text, poster: video.poster, headers: video.posterHeaders)
            if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
                RouteLink { VideoDetailView(video: listing, client: client) } label: { cover }
                    .cardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            } else {
                Button { store.reportMissingFavoriteSource() } label: { cover }
                    .cardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            }
        case .episode(let episode):
            Button { store.play(episode) } label: {
                WatchNowTVCover(title: episode.video.videoName, detail: episode.episodeName, poster: episode.video.poster, headers: episode.video.posterHeaders)
            }
            .cardButton().contextMenu { FavoriteMenuButton(item: item, name: episode.video.videoName) }
        case .live(let channel):
            plate(title: channel.name, detail: channel.displayGroup, action: { store.watchFavorite(channel) }) {
                ChannelLogo(channel: channel).frame(width: 140, height: 140)
            }
        case .music(let track):
            plate(title: track.title, detail: track.artistLine, action: { store.music.play(track) }) {
                MusicArtwork(url: track.artwork, size: 170)
            }
        case .cloud(let file):
            let cloud = CloudFile(id: file.fileID, name: file.fileName, isFolder: false, size: file.size)
            plate(title: file.fileName, detail: CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey, action: { store.play(file) }) {
                Image(systemName: cloud.symbol).font(.system(size: 72, weight: .medium)).foregroundStyle(cloud.tint)
            }
        }
    }

    private var name: String {
        switch item {
        case .live(let channel): channel.name
        case .music(let track): track.title
        case .cloud(let file): file.fileName
        case .video(let video): video.videoName
        case .episode(let episode): episode.video.videoName
        }
    }

    private func plate<Art: View>(title: String, detail: String, action: @escaping () -> Void, @ViewBuilder art: () -> Art) -> some View {
        Button(action: action) {
            VStack(spacing: 14) {
                art().frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 2) {
                    Text(title).font(.system(size: 24, weight: .semibold))
                    Text(detail.isEmpty ? " " : detail).font(.system(size: 20)).opacity(0.6)
                }
                .lineLimit(1).padding(.horizontal, 12)
            }
            .padding(.vertical, 22)
            .frame(width: WatchNowTVCover.width, height: WatchNowTVCover.height)
        }
        .buttonStyle(WatchNowTVPlateStyle())
        .contextMenu { FavoriteMenuButton(item: item, name: name) }
    }
}

#endif
