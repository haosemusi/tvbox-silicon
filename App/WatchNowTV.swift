import SwiftUI
import TVCore

#if os(tvOS)
/// How large Watch Now draws the covers in its rows. Medium follows the TV's shared poster width.
enum WatchNowTVSize: String {
    case small, medium, large
    static let key = "tv.watchNowPosterSize"
    var title: String {
        switch self {
        case .small: L10n.text("Small")
        case .medium: L10n.text("Medium")
        case .large: L10n.text("Large")
        }
    }
    var next: Self {
        switch self {
        case .small: .medium
        case .medium: .large
        case .large: .small
        }
    }
    var symbol: String {
        switch self {
        case .small: "square.grid.4x3.fill"
        case .medium: "square.grid.3x3"
        case .large: "square.grid.2x2"
        }
    }
    var posterWidth: CGFloat {
        switch self {
        case .small: 220
        case .medium: DiscoverLayout.posterWidth
        case .large: 320
        }
    }
    var posterHeight: CGFloat { posterWidth * 1.5 }
    var landscapeWidth: CGFloat {
        switch self {
        case .small: 360
        case .medium: DiscoverLayout.landscapeWidth
        case .large: 540
        }
    }
    var landscapeHeight: CGFloat { landscapeWidth * 9 / 16 }
    var rowSpacing: CGFloat {
        switch self {
        case .small: 32
        case .medium: DiscoverLayout.spacing
        case .large: 46
        }
    }
    /// The recommendation grid's minimum card width. Medium follows `Layout.posterMin`.
    var recommendationMin: CGFloat {
        switch self {
        case .small: 230
        case .medium: Layout.posterMin
        case .large: 360
        }
    }
}

/// Watch Now on Apple TV.
enum WatchNowTVControl: Hashable {
    case source, history, assistant, posterSize, search, retry
    case category(WatchNowState.Tab)
}

/// The scroll view owns this state. Poster tasks wait only when several remote moves arrive together.
@MainActor @Observable final class WatchNowTVActivity {
    struct Preview {
        let video: Video
        let onLeft: Bool
        var details: TMDBMatch.Details?
    }
    var preview: Preview?
    @ObservationIgnored var lastTile: String?
    @ObservationIgnored private var matches: [String: TMDBMatch.Details] = [:]
    @ObservationIgnored var returning = false
    var restoringRail: Bool { returning && lastTile?.hasPrefix("rail|") == true }
    @ObservationIgnored private var lastMove: ContinuousClock.Instant?
    @ObservationIgnored private var resumeImages: ContinuousClock.Instant?

    func moved(to key: String) {
        preview = nil
        returning = false
        lastTile = key
        let now = ContinuousClock.now
        if let lastMove, now - lastMove < .milliseconds(240) { resumeImages = now.advanced(by: .milliseconds(180)) }
        lastMove = now
    }

    /// Keep preview-only matches separate from detail matches, which can use episode data.
    func details(for video: Video, site: Site) async -> TMDBMatch.Details? {
        guard TMDBLookup.applies(to: site) else { return nil }
        let key = TMDBMatchStore.key(source: site.key, video: video.id)
        if let choice = await TMDBMatchStore.shared.choice(for: key) {
            guard case .work(let type, let id, let season) = choice, !Task.isCancelled else { return nil }
            return try? await TMDBMatch.details(type, id: id, season: season)
        }
        if let answer = await TMDBMatchStore.shared.answer(for: key) { return answer.details }
        if let details = matches[key] { return details }
        let request = TMDBMatch.Request(video: video, source: .init(key: site.key, name: site.name))
        guard !Task.isCancelled, !TMDBMatch.labeledNotOnTMDB(request),
              let answer = try? await TMDBMatch.lookup(request, progress: { _ in }),
              !Task.isCancelled, let details = answer.details else { return nil }
        if matches.count >= 20, let evicted = matches.keys.first { matches[evicted] = nil }
        matches[key] = details
        return details
    }

    func waitForScrolling() async throws {
        while let until = resumeImages, until > .now {
            try await Task.sleep(until: until, clock: .continuous)
        }
    }
}

extension EnvironmentValues {
    @Entry var watchNowActivity: WatchNowTVActivity? = nil
}

struct WatchNowTVTile: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.watchNowActivity) private var activity
    @Environment(\.openRoute) private var openRoute
    @AppStorage("watchNow.focusPreview") private var previews = true
    @FocusState private var focused: Bool
    @State private var rightHalf = false
    let id: String
    let video: Video?
    let client: CatalogClient
    var watchLater = false
    var location: WatchNowState.Location? = nil
    private var key: String { "\(location == nil ? "rail" : "grid")|\(client.origin)|\(client.site.key)|\(id)" }
    private var playable: Video? {
        guard let video, video.namesTitle, client.site.raw["indexs"]?.int != 1 else { return nil }
        return video
    }

    func body(content: Content) -> some View {
        Group {
            if let video = playable, let openRoute {
                content.remotePlay {
                    openRoute(Route { AnyView(VideoDetailView(video: video, client: client, listedInWatchLater: watchLater, playOnOpen: true)) })
                }
            } else {
                content
            }
        }
        .focused($focused)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .named("watchNowTV")).midX > (proxy.bounds(of: .named("watchNowTV"))?.width ?? 1920) / 2
        } action: { rightHalf = $0 }
        .onChange(of: focused) { _, active in
            if active {
                if let location { store.watchNow.remember(id, at: location) }
                activity?.moved(to: key)
            } else if activity?.lastTile == key {
                activity?.preview = nil
            }
        }
        .onAppear {
            guard !TVRemote.enabled(TVRemote.forget), let activity, activity.returning, activity.lastTile == key else { return }
            activity.returning = false
            Task { @MainActor in
                await Task.yield()
                if activity.lastTile == key { focused = true }
            }
        }
        .task(id: focused && previews) {
            guard focused, previews, let video = playable, let activity else { return }
            do { try await Task.sleep(for: .milliseconds(TVRemote.number(TVRemote.delay, 800))) } catch { return }
            guard focused, activity.lastTile == key else { return }
            activity.preview = .init(video: video, onLeft: rightHalf)
            guard let details = await activity.details(for: video, site: client.site),
                  !Task.isCancelled, focused, activity.lastTile == key else { return }
            activity.preview?.details = details
        }
    }
}

/// Draw over the opposite side of the grid without laying out the focused row again.
private struct WatchNowTVPreview: View {
    let activity: WatchNowTVActivity
    var settings = TMDBDisplaySettings()
    var body: some View {
        if let preview = activity.preview {
            let video = preview.video
            let display = settings.display
            let details = preview.details
            let backdrop = display.shows(.backdrop) ? details?.backdrop : nil
            let synopsis = display.shows(.overview) ? details?.story ?? video.synopsis : video.synopsis
            VStack(alignment: .leading, spacing: 12) {
                Text(video.displayName).font(.headline).lineLimit(2)
                HStack(spacing: 16) {
                    if let year = video.year { Text(year) }
                    if display.shows(.ratings), let rating = details?.rating, rating > 0 {
                        Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow)
                    }
                    if !video.displayRemarks.isEmpty { Text(video.displayRemarks).lineLimit(1) }
                }.font(.caption)
                if !synopsis.isEmpty { Text(synopsis).font(.caption).lineLimit(3) }
            }
            .padding(30).frame(width: 680, height: 360, alignment: .bottomLeading)
            .background {
                PosterImage(url: backdrop ?? video.poster, headers: backdrop == nil ? video.posterHeaders : [:], symbol: nil)
                    .overlay(LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
            }
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .shadow(radius: 20)
            .frame(maxWidth: .infinity, alignment: preview.onLeft ? .leading : .trailing)
            .padding(.horizontal, Layout.gutter)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Observe only the vertical Watch Now scroll view. A short Up still belongs to the focus engine.
private struct WatchNowHoldUp: UIViewRepresentable {
    let action: () -> Void
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.action = action }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var action: (() -> Void)?
        private lazy var press = UILongPressGestureRecognizer(target: self, action: #selector(held))
        func detach() { press.view?.removeGestureRecognizer(press) }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var ancestor = superview
            while let parent = ancestor, !(parent is UIScrollView) { ancestor = parent.superview }
            press.allowedPressTypes = [NSNumber(value: UIPress.PressType.upArrow.rawValue)]
            press.allowedTouchTypes = []
            press.minimumPressDuration = 0.55
            press.cancelsTouchesInView = false
            press.delegate = self
            ancestor?.addGestureRecognizer(press)
        }
        @objc private func held() { if press.state == .began, !TVRemote.enabled(TVRemote.disableTop) { action?() } }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

struct WatchNowTVPage<SourceControl: View, Recommendations: View>: View {
    @Environment(Store.self) private var store
    let config: Subscription
    let sections: Set<HomeSection>
    @Binding var posterSize: WatchNowTVSize
    let currentTab: WatchNowState.Tab?
    @State private var activity = WatchNowTVActivity()
    let controlFocus: FocusState<WatchNowTVControl?>.Binding
    @ViewBuilder let sourceControl: () -> SourceControl
    @ViewBuilder let recommendations: () -> Recommendations

    var body: some View {
        VStack(spacing: 0) {
            WatchNowTVHeader(size: $posterSize, controlFocus: controlFocus, sourceControl: sourceControl)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) { rows }
                        .padding(.bottom, 60)
                        .id("watchNowTop")
                        .background {
                            WatchNowHoldUp {
                                activity.preview = nil
                                activity.lastTile = nil
                                reader.scrollTo(sections.contains(.recommendations) ? "recommendations" : "watchNowTop", anchor: .top)
                                Task { @MainActor in
                                    await Task.yield()
                                    controlFocus.wrappedValue = currentTab.map(WatchNowTVControl.category) ?? .history
                                }
                            }
                        }
                }
                .environment(\.watchNowReader, reader)
                .environment(\.watchNowActivity, activity)
                .coordinateSpace(name: "watchNowTV")
                .overlay { WatchNowTVPreview(activity: activity) }
                .onChange(of: controlFocus.wrappedValue) { _, control in
                    if control != nil, !activity.returning { activity.lastTile = nil }
                }
                .onDisappear {
                    activity.preview = nil
                    activity.returning = !TVRemote.enabled(TVRemote.forget) && activity.lastTile != nil
                }
                .modifier(WatchNowRefresh(enabled: sections.contains(.recommendations)))
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                #if DEBUG
                // `-qaScroll recommendations` scrolls to the recommendations, for screenshots.
                .task { if let target = QALaunch.scrollTarget { try? await Task.sleep(for: .seconds(8)); reader.scrollTo(target, anchor: .top) } }
                #endif
            }
        }
        .screenBackdrop()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(edges: TVBack.usesFloatingSidebar ? .all : [.horizontal, .bottom])
        .remotePage(.home)
    }

    @ViewBuilder private var rows: some View {
        ForEach(store.watchNowRows(config, shown: sections)) { row in
            switch row {
            case .section:
                recommendations()
                    .pageContainer().id("recommendations")
            case .source(let site):
                WatchNowTVSourceRail(site: site, config: config, size: posterSize)
            }
        }
    }
}

struct WatchNowTVHeader<SourceControl: View>: View {
    @Binding var size: WatchNowTVSize
    var controlFocus: FocusState<WatchNowTVControl?>.Binding? = nil
    @ViewBuilder let sourceControl: () -> SourceControl
    @FocusState private var localFocus: WatchNowTVControl?

    var body: some View {
        let focus = controlFocus ?? $localFocus
        // Keep horizontal focus in this row until its leading edge, where Left opens the floating sidebar.
        ScrollView(.horizontal) {
            TVPageActionRow {
                if TVBack.usesFloatingSidebar { TVSidebarLabelSpace(section: .home) }
                sourceControl()
                Spacer(minLength: 0)
                AssistantTVButton()
                    .focused(focus, equals: .assistant)
                WatchNowTVSizeButton(size: $size)
                    .focused(focus, equals: .posterSize)
                WatchNowHistoryButton().glassPill()
                    .focused(focus, equals: .history)
                WatchNowSearchButton().glassPill()
                    .focused(focus, equals: .search)
            }
            .containerRelativeFrame(.horizontal)
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .padding(.horizontal, DiscoverLayout.gutter)
        .padding(.top, TVBack.usesFloatingSidebar ? Layout.topControlInset : 0)
        .padding(.bottom, 8)
    }
}

struct WatchNowTVSizeButton: View {
    @Binding var size: WatchNowTVSize

    var body: some View {
        Button { size = size.next } label: {
            Image(systemName: size.symbol)
                .frame(width: 34)
        }
        .glassPill()
        .accessibilityLabel(L10n.text("Poster Size"))
        .accessibilityValue(size.title)
        .accessibilityIdentifier("home.posterSize")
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
    var size = WatchNowTVSize.medium
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                WatchNowTVHeading(title: title, gutter: gutter)
                Spacer()
                if let seeAll { seeAll.padding(.trailing, gutter) }
            }
            WatchNowTVRow(gutter: gutter, spacing: size.rowSpacing, content: content)
        }
    }
}

/// See All lives in the heading so Left from the first cover can reach the sidebar.
struct WatchNowTVRow<Content: View>: View {
    var gutter = DiscoverLayout.gutter
    var spacing = DiscoverLayout.spacing
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing, content: content)
                .padding(.horizontal, gutter).padding(.vertical, 24)
        }
        .scrollClipDisabled().scrollIndicators(.hidden)
        .focusSection()
    }
}

/// A title as Discover shows one on the TV: the cover, lifted by the system under focus, over centred captions.
/// Landscape for videos whose covers are 16:9 (Bilibili's), at Discover's landscape width.
struct WatchNowTVCover: View {
    static let width = DiscoverLayout.posterWidth
    static let height = DiscoverLayout.posterWidth * 1.5
    static let landscapeWidth = DiscoverLayout.landscapeWidth
    static let landscapeHeight = DiscoverLayout.landscapeWidth * 9 / 16
    var size = WatchNowTVSize.medium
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
    private var width: CGFloat { landscape ? size.landscapeWidth : size.posterWidth }
    private var height: CGFloat { landscape ? size.landscapeHeight : square ? size.posterWidth : size.posterHeight }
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

struct WatchNowTVSeeAll: View {
    let destination: Route?
    let action: () -> Void
    @Environment(\.openRoute) private var openRoute
    init(height: CGFloat, action: @escaping () -> Void) { self.destination = nil; self.action = action }
    init(height: CGFloat, route: Route) { self.destination = route; self.action = {} }
    var body: some View {
        Button { if let destination { openRoute?(destination) } else { action() } } label: {
            HStack(spacing: 8) {
                Text(L10n.text("See All"))
                Image(systemName: "chevron.right")
            }.font(.system(size: 24, weight: .medium)).padding(.horizontal, 16).padding(.vertical, 8)
        }.buttonStyle(WatchNowTVPlateStyle()).accessibilityIdentifier("watchnow.more")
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

/// what they loaded is kept in `WatchNowRows`: scrolling back shows it at once instead of loading it again.
struct WatchNowTVCategoryRail: View {
    @Environment(Store.self) private var store
    let title: String
    let category: String
    let client: CatalogClient
    let seeAll: Route
    let size: WatchNowTVSize
    private var isIndex: Bool { (client.site.raw["indexs"]?.int ?? 0) == 1 }
    private var key: String { WatchNowRows.key(category: category, client: client) }

    var body: some View {
        let row = WatchNowRows.shared.rows[key]
        Group {
            if let row, row.videos.isEmpty {
                // An empty or failing category leaves no row behind.
                Color.clear.frame(height: 0)
            } else {
                WatchNowTVRail(title: title, seeAll: row == nil ? nil : WatchNowTVSeeAll(height: size.posterHeight, route: seeAll), size: size) {
                    if let row {
                        ForEach(row.videos.prefix(20)) { video in
                            let cover = WatchNowTVCover(size: size, title: video.displayName, detail: video.displayRemarks, poster: video.poster, headers: video.posterHeaders)
                            if isIndex && video.namesTitle {
                                Button { store.searchVideos(video.name) } label: { cover }.cardButton()
                            } else {
                                RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.cardButton()
                                    .modifier(WatchNowTVTile(id: video.id, video: video, client: client))
                            }
                        }
                    } else {
                        // As tall as the covers and captions that replace them, so nothing below moves when they come.
                        ForEach(0..<6, id: \.self) { _ in
                            SkeletonBlock(cornerRadius: 12).frame(width: size.posterWidth, height: size.posterHeight)
                                .frame(height: size.posterHeight + DiscoverLayout.captionHeight, alignment: .top)
                        }
                    }
                }
            }
        }
        .task(id: key) { WatchNowRows.shared.load(category: category, client: client) }
    }
}

#endif

/// Watch Now's category rows, kept for the app's life. A row older than ten minutes loads again when it comes on
/// screen, showing the old covers until the new ones arrive; a load runs to the end even if the row scrolls away. Apple TV and iPhone share it.
@MainActor @Observable final class WatchNowRows {
    static let shared = WatchNowRows()
    struct Row { var videos: [Video]; var date: Date }
    private(set) var rows: [String: Row] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var posterTasks: [String: Task<Void, Never>] = [:]

    static func key(category: String, client: CatalogClient) -> String { "\(client.origin)|\(client.site.key)|\(category)" }

    func load(category: String, client: CatalogClient, force: Bool = false) {
        let key = Self.key(category: category, client: client)
        if !force, let row = rows[key], Date().timeIntervalSince(row.date) < 600 { return }
        guard loading.insert(key).inserted else { return }
        Task {
            defer { loading.remove(key) }
            do {
                // Rows of one plugin source start together (Discover starts four at once), and its queue turns
                // away calls past the few it holds: wait and ask again, or the row would be gone for ten minutes.
                let page = try await PluginQueue.retrying { try await client.list(category: category, query: "", page: 1) }
                var seen = Set<String>()
                let fresh = page.videos.filter { seen.insert($0.id).inserted }
                let previous = Dictionary((rows[key]?.videos ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let videos = fresh.map { video in
                    guard video.poster == nil, let old = previous[video.id], old.poster != nil else { return video }
                    return video.keepingPoster(old.poster, headers: old.posterHeaders)
                }
                posterTasks.removeValue(forKey: key)?.cancel()
                if rows[key]?.videos != videos { rows[key] = Row(videos: videos, date: Date()) } else { rows[key]?.date = Date() }
                fillPosters(for: key, videos: videos, client: client)
            } catch {
                Diagnostics.shared.failure("catalog", "watch now row \(client.reportContext)", error)
                // Keep covers already shown; a row that never loaded goes away.
                if rows[key] == nil { rows[key] = Row(videos: [], date: Date()) }
            }
            if rows.count > 40, let oldest = rows.min(by: { $0.value.date < $1.value.date })?.key {
                posterTasks.removeValue(forKey: oldest)?.cancel()
                rows[oldest] = nil
            }
        }
    }

    /// A category row shows its names as soon as the list answers, then fills any CMS covers that were left out.
    private func fillPosters(for key: String, videos: [Video], client: CatalogClient) {
        guard client.site.type == 1, videos.contains(where: { $0.poster == nil }) else { return }
        posterTasks[key] = Task { [weak self] in
            let filled = await client.fillingPosters(in: videos)
            guard !Task.isCancelled, let self, let existing = self.rows[key], existing.videos == videos else { return }
            var current = existing
            current.videos = filled
            self.rows[key] = current
            self.posterTasks[key] = nil
        }
    }
}
