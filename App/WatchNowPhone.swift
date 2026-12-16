import SwiftUI
import TVCore

#if !os(tvOS)
/// Watch Now on iPhone and Mac.
struct WatchNowPhonePage: View {
    @Environment(Store.self) private var store
    let config: Subscription
    let sections: Set<HomeSection>

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) { rows }
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .id(WatchNowScrollToTop.Anchor.top)
            }
            .modifier(WatchNowScrollToTop(reader: reader))
            .modifier(WatchNowRefresh(enabled: sections.contains(.recommendations)))
            .scrollIndicators(.hidden)
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Watch Now"))
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
        #if os(macOS)
        .bandlessToolbar()
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { WatchNowSearchButton() } }
    }

    @ViewBuilder private var rows: some View {
        if !sections.contains(.recommendations) {
            WatchNowHistoryButton().frame(maxWidth: .infinity, alignment: .trailing).pageContainer()
        }
        // In the viewer's order, with the sources they added (#3808).
        ForEach(store.watchNowRows(config, shown: sections)) { row in
            switch row {
            case .section:
                RecommendationsView(config: config, showsRecommendations: true)
                    .pageContainer().id("recommendations")
            case .source(let site):
                WatchNowPhoneSourceRail(site: site, config: config)
            }
        }
        WatchNowEditButton()
            .pageContainer()
            .padding(.top, 24)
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
    /// The Mac's rows are browsed at a desk, where a phone-sized cover reads as a thumbnail. iPhone and iPad keep
    /// Discover's own size.
    static var width: CGFloat {
        #if os(macOS)
        150
        #else
        DiscoverLayout.posterWidth
        #endif
    }
    static var landscapeWidth: CGFloat {
        #if os(macOS)
        225
        #else
        DiscoverLayout.landscapeWidth
        #endif
    }
    static var captionHeight: CGFloat {
        #if os(macOS)
        50
        #else
        DiscoverLayout.captionHeight
        #endif
    }
    let title: String
    let detail: String
    let poster: URL?
    var headers: [String: String] = [:]
    /// A source whose covers are wider than tall (`Site.landscapeCovers`): Discover's 16:9 card.
    var landscape = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(landscape ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: poster, headers: headers) }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            WatchNowPhoneCaption(title: title, detail: detail)
        }
        .frame(width: landscape ? Self.landscapeWidth : Self.width)
        .accessibilityElement(children: .combine)
    }
}

private struct WatchNowPhoneCaption: View {
    let title: String
    let detail: String
    private var titleSize: CGFloat {
        #if os(macOS)
        14
        #else
        DiscoverLayout.caption
        #endif
    }
    private var detailSize: CGFloat {
        #if os(macOS)
        12
        #else
        DiscoverLayout.secondary
        #endif
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: titleSize)).lineLimit(1)
            Text(detail.isEmpty ? " " : detail).font(.system(size: detailSize, design: .rounded))
                .foregroundStyle(.primary.opacity(0.56)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: WatchNowPhoneCover.captionHeight)
    }
}

/// Placeholders for a row still loading, as tall as the covers and captions that replace them.
struct WatchNowPhoneSkeletonRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: DiscoverLayout.spacing) {
            ForEach(0..<4, id: \.self) { _ in
                SkeletonBlock(cornerRadius: 12)
                    .frame(width: WatchNowPhoneCover.width, height: WatchNowPhoneCover.width * 1.5)
                    .frame(height: WatchNowPhoneCover.width * 1.5 + WatchNowPhoneCover.captionHeight, alignment: .top)
            }
        }
        .padding(.horizontal, DiscoverLayout.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Loading…"))
    }
}

/// A row of a source's category on Watch Now: its first page, kept in `WatchNowRows` as on Apple TV.
struct WatchNowPhoneCategoryRail: View {
    @Environment(Store.self) private var store
    let title: String
    let category: String
    let client: CatalogClient
    let seeAll: Route
    private var isIndex: Bool { (client.site.raw["indexs"]?.int ?? 0) == 1 }
    private var key: String { WatchNowRows.key(category: category, client: client) }

    var body: some View {
        let row = WatchNowRows.shared.rows[key]
        Group {
            if let row, row.videos.isEmpty {
                // An empty or failing category leaves no row behind.
                Color.clear.frame(height: 0)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowPhoneHeading(title: title, route: seeAll)
                    if let row {
                        WatchNowPhoneRow {
                            ForEach(row.videos.prefix(20)) { video in
                                let cover = WatchNowPhoneCover(title: video.displayName, detail: video.displayRemarks, poster: video.poster, headers: video.posterHeaders,
                                                              landscape: client.site.landscapeCovers)
                                if isIndex && video.namesTitle {
                                    Button { store.searchVideos(video.name) } label: { cover }.tmdbCardButton()
                                } else {
                                    RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.tmdbCardButton()
                                }
                            }
                        }
                    } else {
                        WatchNowPhoneSkeletonRow()
                    }
                }
            }
        }
        .task(id: key) { WatchNowRows.shared.load(category: category, client: client) }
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
