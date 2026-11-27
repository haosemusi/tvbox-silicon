import SwiftUI
import TVCore

#if !os(tvOS)
/// Watch Now on iPhone and Mac, with a row of covers under each section heading.
struct WatchNowPhonePage: View {
    @Environment(Store.self) private var store
    private var openSection = SectionOpener()
    let config: Subscription
    let sections: Set<HomeSection>

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) { rows }
                .padding(.top, 8)
                .padding(.bottom, 28)
        }
        .modifier(WatchNowRefresh(enabled: sections.contains(.recommendations)))
        .scrollIndicators(.hidden)
        .screenBackdrop()
        .screenTitle(L10n.text("Watch Now"))
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
    }

    @ViewBuilder private var rows: some View {
        if sections.contains(.recommendations) || sections.contains(.continueWatching) {
            RecommendationsView(config: config, showsContinueWatching: sections.contains(.continueWatching),
                                showsRecommendations: sections.contains(.recommendations))
                .pageContainer()
        }
        if sections.contains(.favorites), !store.favorites.items.isEmpty {
            WatchNowPhoneShelf(title: L10n.text("Favorites"), action: { openSection(.favorites) }) {
                ForEach(Array(store.favorites.items.prefix(20))) { WatchNowPhoneFavorite(item: $0) }
            }
        }
    }
}

/// A section's name, as Discover's on iPhone: the whole line opens all of it.
struct WatchNowPhoneHeading: View {
    @Environment(\.openRoute) private var openRoute
    let title: String
    var route: Route? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        Button {
            if let route { openRoute?(route) } else { action?() }
        } label: {
            HStack {
                Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                Spacer()
                if route != nil || action != nil {
                    Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
                }
            }
            .frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(route == nil && action == nil)
        .padding(.horizontal, DiscoverLayout.gutter)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A section as a row of covers under its name.
struct WatchNowPhoneShelf<Content: View>: View {
    let title: String
    var route: Route? = nil
    var action: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchNowPhoneHeading(title: title, route: route, action: action)
            WatchNowPhoneRow(content: content)
        }
    }
}

struct WatchNowPhoneRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        DiscoverRail {
            LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) { content() }
                .padding(.horizontal, DiscoverLayout.gutter)
        }
    }
}

/// A title as Discover shows one on iPhone: the cover over two lines of caption.
struct WatchNowPhoneCover: View {
    static let width = DiscoverLayout.posterWidth
    let title: String
    let detail: String
    let poster: URL?
    var headers: [String: String] = [:]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: poster, headers: headers) }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            WatchNowPhoneCaption(title: title, detail: detail)
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .combine)
    }
}

private struct WatchNowPhoneCaption: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
            Text(detail.isEmpty ? " " : detail).font(.system(size: DiscoverLayout.secondary, design: .rounded))
                .foregroundStyle(.primary.opacity(0.56)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
    }
}

/// A favorite in the Favorites row: videos and episodes by their cover; channels, songs and drive files on a plate the
/// same size, with their logo, artwork or symbol. Press and hold removes it.
private struct WatchNowPhoneFavorite: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem

    var body: some View {
        switch item {
        case .video(let video):
            let cover = WatchNowPhoneCover(title: video.videoName, detail: SourceLabel(video.sourceName).text, poster: video.poster, headers: video.posterHeaders)
            if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
                RouteLink { VideoDetailView(video: listing, client: client) } label: { cover }
                    .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            } else {
                Button { store.reportMissingFavoriteSource() } label: { cover }
                    .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            }
        case .episode(let episode):
            Button { store.play(episode) } label: {
                WatchNowPhoneCover(title: episode.video.videoName, detail: episode.episodeName, poster: episode.video.poster, headers: episode.video.posterHeaders)
            }
            .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: episode.video.videoName) }
        case .live(let channel):
            plate(title: channel.name, detail: channel.displayGroup, action: { store.watchFavorite(channel) }) {
                ChannelLogo(channel: channel, size: 64)
            }
        case .music(let track):
            plate(title: track.title, detail: track.artistLine, action: { store.music.play(track) }) {
                MusicArtwork(url: track.artwork, size: 88)
            }
        case .cloud(let file):
            let cloud = CloudFile(id: file.fileID, name: file.fileName, isFolder: false, size: file.size)
            plate(title: file.fileName, detail: CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey, action: { store.play(file) }) {
                Image(systemName: cloud.symbol).font(.system(size: 40, weight: .medium)).foregroundStyle(cloud.tint)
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
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.08))
                    .aspectRatio(2.0 / 3, contentMode: .fit)
                    .overlay { art() }
                WatchNowPhoneCaption(title: title, detail: detail)
            }
            .frame(width: WatchNowPhoneCover.width)
            .accessibilityElement(children: .combine)
        }
        .tmdbCardButton()
        .contextMenu { FavoriteMenuButton(item: item, name: name) }
    }
}

/// An action on a title's page as a round glass plate with a word or count under it, as the Apple TV page's plates:
/// one quiet row instead of buttons of every size. `on` fills the symbol in `tint` (liked, favorited, saved).
struct WatchPlateLabel: View {
    let symbol: String
    let caption: String
    var on = false
    var tint: Color = Brand.rose
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: on ? symbol + ".fill" : symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
                .frame(width: 48, height: 48)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
            Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: 62)
        .contentShape(Rectangle())
    }
}
#endif
