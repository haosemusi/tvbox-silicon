import SwiftUI
import TVCore

struct HomeView: View {
    @Environment(Store.self) private var store
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    #if os(tvOS)
    @FocusState private var primaryFocused: Bool
    @StoredSetting(WatchNowTVSize.key) private var posterSize = WatchNowTVSize.medium
    #endif
    /// The first frame is only the section placeholders. The source row is built on the next turn, so the page can appear before that layout.
    private var settled: Bool { store.watchNow.settled }

    var body: some View {
        #if os(tvOS)
        if let config = store.subscription, settled {
            RecommendationsView(config: config, showsRecommendations: showsRecommendations,
                                posterSize: $posterSize, tvSections: shownSections)
                .historyDetailsDestination()
                // The tab sidebar already names this page; a second heading just repeats it.
                .toolbar(.hidden, for: .navigationBar)
                .overlay { if store.watchNowRows(config, shown: shownSections).isEmpty { allHidden } }
        } else {
            classic
        }
        #elseif os(iOS)
        // iPhone (and an iPad's narrow window) lays Watch Now out as Discover; a full iPad keeps its grid for now.
        if let config = store.subscription, settled, sizeClass == .compact {
            WatchNowPhonePage(config: config, sections: shownSections)
                .historyDetailsDestination()
                .overlay { if store.watchNowRows(config, shown: shownSections).isEmpty { allHidden } }
                // A liked song in Favorites plays from here (#1596): before iOS 26.1 there is no tab bar accessory, so
                // without the strip the tap showed nothing at all, not even a song that failed. Empty from 26.1.
                .musicPlayerInset()
        } else {
            classic
        }
        #else
        if let config = store.subscription, settled {
            WatchNowPhonePage(config: config, sections: shownSections)
                .historyDetailsDestination()
                .overlay { if store.watchNowRows(config, shown: shownSections).isEmpty { allHidden } }
        } else {
            classic
        }
        #endif
    }

    /// The sections the profile has switched on (#3904 follow-up: each profile's own, like the order).
    private var shownSections: Set<HomeSection> {
        let layout = store.watchNowLayout
        return Set(HomeSection.allCases.filter { layout.shows($0.rawValue) })
    }
    private var showsRecommendations: Bool { store.watchNowLayout.shows(HomeSection.recommendations.rawValue) }

    private var classic: some View {
        // The column width, not the placeholders' own width. A row of fixed cards is wider than the
        // detail column and NavigationSplitView then gives it that width, crushing the sidebar.
        GeometryReader { proxy in
            ScrollViewReader { reader in
                ScrollView {
                    Group {
                        if store.subscription != nil, !settled, !shownSections.isEmpty {
                            placeholders
                        } else {
                            sections
                        }
                    }
                    .pageContainer()
                    .frame(width: proxy.size.width, alignment: .top)
                    .id(WatchNowScrollToTop.Anchor.top)
                }
                .modifier(WatchNowScrollToTop(reader: reader))
                .modifier(WatchNowRefresh(enabled: settled && showsRecommendations && store.subscription != nil))
                #if DEBUG
                .task { if let target = QALaunch.scrollTarget { try? await Task.sleep(for: .seconds(8)); reader.scrollTo(target, anchor: .bottom) } }
                #endif
            }
        }
        .screenBackdrop()
        .historyDetailsDestination()
        .task {
            // Yield so this navigation paints the placeholders before the source row and posters are laid out.
            guard !settled else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            store.watchNow.settled = true
        }
        #if os(tvOS)
        // The tab sidebar already names this page; a second heading just repeats it.
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            WatchNowTVHeader(size: $posterSize) { EmptyView() }
                .ignoresSafeArea(edges: TVBack.usesFloatingSidebar ? .top : [])
        }
        #elseif os(macOS)
        // As Discover: no title and no toolbar band, so the toolbar's buttons float over the page.
        .navigationTitle("")
        .bandlessToolbar()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                WatchNowHistoryButton()
                WatchNowSearchButton()
            }
        }
        #else
        .screenTitle(L10n.text("Watch Now"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                WatchNowHistoryButton()
                WatchNowSearchButton()
            }
        }
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder private var sections: some View {
        let history = store.visibleHistory
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            if let config = store.subscription {
                let rows = store.watchNowRows(config, shown: shownSections)
                ForEach(rows) { row in
                    switch row {
                    case .section:
                        RecommendationsView(config: config, showsRecommendations: true)
                    case .source(let site):
                        WatchNowClassicSourceRow(site: site, config: config)
                    }
                }
                if rows.isEmpty { allHidden }
            } else {
                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        SectionHeader(title: L10n.text("Continue Watching"))
                        ContinueWatchingGrid(entries: Array(history.prefix(12)))
                    }
                }
                welcome
            }
        }
    }

    private var placeholders: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChipSkeletonRow()
            PosterSkeletonGrid()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Loading…"))
    }

    // MARK: Welcome

    /// First run: one clear action, a way to bring your own URL, and artwork so the empty
    /// screen reads as an invitation rather than a missing page.
    private var welcome: some View {
        HStack(alignment: .center, spacing: welcomeInset > 0 ? 40 : Layout.gutter) {
            welcomeCopy.frame(maxWidth: .infinity, alignment: .leading)
            if showsPosterWall {
                PosterWall().frame(maxWidth: .infinity).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, welcomeInset)
        .containerRelativeFrame(.vertical, alignment: .center) { height, _ in height * 0.82 }
        #if os(tvOS)
        // Moving right out of the sidebar lands on the primary action, not the secondary one.
        .defaultFocus($primaryFocused, true, priority: .userInitiated)
        #endif
    }

    /// The welcome's title size. On an iPad or iPhone Duo's inner display (regular width) a phone's 34 pt title and
    /// the page's 16 pt margin left the copy small and pressed against the edge of a large, empty screen.
    private var heroTitle: CGFloat {
        #if os(iOS)
        sizeClass == .regular ? 52 : Layout.heroTitle
        #else
        Layout.heroTitle
        #endif
    }

    private var welcomeInset: CGFloat {
        #if os(iOS)
        sizeClass == .regular ? 48 : 0
        #else
        0
        #endif
    }

    private var welcomeCopy: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                // The mark putting itself together, lined up with the text below (its blades sit inside its square).
                GatherMark().frame(width: heroTitle * 1.4, height: heroTitle * 1.4).padding(.leading, -heroTitle * 0.17)
                Text(L10n.text("JustSee")).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.bottom, 32)
            Text(L10n.text("Your cinema,\non every screen."))
                .font(.system(size: heroTitle, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 18)
            Text(L10n.text("Connect your subscription to watch on Mac, iPhone, iPad, and Apple TV."))
                .font(.title3).foregroundStyle(.secondary)
                .frame(maxWidth: heroTitle * 10, alignment: .leading)
                .padding(.bottom, 40)
            Group {
                #if os(tvOS)
                HStack(spacing: 16) { welcomeButtons }
                #else
                // Side by side when both fit on one line each, else stacked: on an iPad in portrait the copy
                // column is about 430 pt and "Sign In to Cloud Drive" wrapped onto two lines.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { welcomeButtons }
                    VStack(alignment: .leading, spacing: 12) { welcomeButtons }
                }
                #endif
            }
            .appControlSize(.large)
            if store.importing {
                LoadingCard { .server(URL(string: store.subscriptionAddress)?.host(), title: L10n.text("Importing…")) }
                    .frame(maxWidth: heroTitle * 9)
                    .padding(.top, 24)
            }
        }
    }

    @ViewBuilder private var welcomeButtons: some View {
        // There is no default subscription. A cloud drive works without one (Cloud Files), and a
        // subscription address is added in Settings.
        RouteLink { CloudDriveView() } label: {
            Label(L10n.text("Sign In to Cloud Drive"), systemImage: "externaldrive.fill.badge.person.crop").lineLimit(1)
        }
        .controlButton(prominent: true).tint(Brand.accent)
        #if os(tvOS)
        .focused($primaryFocused)
        #endif
        Button { store.section = .settings } label: {
            Label(L10n.text("Add Subscription"), systemImage: "plus.circle.fill").lineLimit(1)
        }
        .controlButton().disabled(store.importing)
    }

    private var showsPosterWall: Bool {
        #if os(iOS)
        sizeClass != .compact
        #else
        true
        #endif
    }

    // MARK: Sections

    /// Every section switched off in Settings: say so, rather than leave a blank page.
    private var allHidden: some View {
        EmptyResults(symbol: AppSection.home.icon, title: L10n.text("Watch Now"), message: L10n.text("Choose what Watch Now shows in Settings."),
                     action: L10n.text("Settings"), actionSymbol: AppSection.settings.icon) { store.section = .settings }
            .padding(.top, 20)
    }
}

enum WatchNowAnchor: Hashable {
    case categories, item(String)
}

extension EnvironmentValues {
    @Entry var watchNowScrollRequest = 0
    @Entry var watchNowReader: ScrollViewProxy? = nil
}

struct WatchNowScrollToTop: ViewModifier {
    enum Anchor { case top }

    @Environment(\.watchNowScrollRequest) private var request
    let reader: ScrollViewProxy

    func body(content: Content) -> some View {
        content.environment(\.watchNowReader, reader).onChange(of: request) {
            withAnimation(.smooth) { reader.scrollTo(Anchor.top, anchor: .top) }
        }
    }
}

struct WatchNowRefresh: ViewModifier {
    @Environment(Store.self) private var store
    let enabled: Bool
    #if os(macOS)
    @State private var pulledPastThreshold = false
    #endif

    func body(content: Content) -> some View {
        if enabled {
            #if os(macOS)
            content
                .scrollBounceBehavior(.always, axes: .vertical)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top < -64
                } action: { _, pulled in
                    if pulled { pulledPastThreshold = true }
                }
                .onScrollPhaseChange { previous, phase, context in
                    if phase == .interacting {
                        let geometry = context.geometry
                        pulledPastThreshold = geometry.contentOffset.y + geometry.contentInsets.top < -64
                    }
                    if previous == .interacting, pulledPastThreshold {
                        pulledPastThreshold = false
                        Task { await refresh() }
                    }
                }
            #else
            content
                #if os(iOS)
                .scrollBounceBehavior(.always, axes: .vertical)
                #endif
                .refreshable { await refresh() }
            #endif
        } else {
            content
        }
    }

    private func refresh() async {
        await store.watchNow.refresh(model: store.recommendationModel)
    }
}

struct ContinueWatchingGrid: View {
    let entries: [PlaybackHistoryEntry]
    #if os(tvOS)
    @StoredSetting(WatchNowTVSize.key) private var posterSize = WatchNowTVSize.medium
    #endif

    private var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: posterSize.recommendationMin), spacing: Layout.gridSpacing, alignment: .top)]
        #else
        Layout.posterColumns
        #endif
    }

    var body: some View {
        if entries.isEmpty {
            EmptyResults(symbol: AppSection.history.icon, title: L10n.text("No Playback History Yet"),
                         message: L10n.text("Videos you watch appear here, ready to pick up where you left off."))
        } else {
            LazyVGrid(columns: columns, spacing: Layout.gridRowSpacing) {
                ForEach(entries) { HistoryCard(entry: $0) }
            }
            .tvFocusSection()
        }
    }
}

/// The shortcut to every watched title, before Search in Watch Now's top toolbar.
struct WatchNowHistoryButton: View {
    private var openSection = SectionOpener()

    var body: some View {
        Button { openSection(.history) } label: {
            WatchNowTopActionLabel(systemImage: AppSection.history.icon)
        }
        .help(AppSection.history.title)
        .accessibilityLabel(AppSection.history.title)
        .accessibilityIdentifier("watchnow.history")
    }
}

/// The shortcut to video search. It sits in Watch Now's top trailing corner now that Search is not a tab.
struct WatchNowSearchButton: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Button {
            if let openRoute {
                openRoute(Route { AnyView(GlobalSearchView()) })
            } else {
                store.presentGlobalSearch()
            }
        } label: {
            WatchNowTopActionLabel(systemImage: "magnifyingglass")
        }
        .help(L10n.text("Global Search"))
        .accessibilityLabel(L10n.text("Global Search"))
        .accessibilityIdentifier("watchnow.search")
    }
}

/// The icon shared by Watch Now's history and search buttons, so both take the same toolbar or TV glass style.
private struct WatchNowTopActionLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            #if os(tvOS)
            .frame(width: 34)
            #endif
    }
}

/// The app icon artwork, masked like a home-screen icon: the one picked in Settings › App Icon.
struct AppMark: View {
    var size: CGFloat
    var body: some View {
        AppIcons.shared.artwork.resizable().interpolation(.high).scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .shadow(color: Color(red: 0.1, green: 0.55, blue: 1).opacity(0.35), radius: size * 0.22, y: size * 0.06)
    }
}

/// Poster tiles in staggered columns, fading into the canvas: this week's trending covers from Discover, each fading in
/// over its placeholder as it arrives. A tile with no cover (offline, or before the list answers) keeps its placeholder.
private struct PosterWall: View {
    /// The covers, kept for the session so coming back to the page draws them without asking again.
    @MainActor private static var loaded: [URL]?
    @State private var posters = PosterWall.loaded ?? []

    var body: some View {
        GeometryReader { proxy in
            let spacing = proxy.size.width * 0.045
            let width = (proxy.size.width - spacing * 2) / 3
            HStack(alignment: .top, spacing: spacing) {
                ForEach(0..<3, id: \.self) { column in
                    VStack(spacing: spacing) {
                        ForEach(0..<4, id: \.self) { row in
                            let index = column * 4 + row
                            PosterWallTile(index: index, width: width, poster: index < posters.count ? posters[index] : nil)
                        }
                    }
                    .offset(y: column == 1 ? -width * 0.55 : column == 2 ? -width * 0.15 : 0)
                }
            }
            .rotationEffect(.degrees(-6))
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            .background { EllipticalGradient(colors: [Brand.cyan.opacity(0.3), .clear], endRadiusFraction: 0.5) }
            // An ellipse that reaches clear at the frame's edges, so no tile meets a hard clip.
            .mask { EllipticalGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.45), .init(color: .clear, location: 1)], endRadiusFraction: 0.5) }
        }
        .task {
            guard Self.loaded == nil, let page = try? await TMDBCatalog.page(.trending), !Task.isCancelled else { return }
            let covers = Array(page.items.compactMap(\.poster).prefix(12))
            Self.loaded = covers
            posters = covers
        }
    }
}

/// One tile of the wall: the placeholder, and the cover fading in over it once loaded.
private struct PosterWallTile: View {
    private static let hues: [Color] = [Brand.cyan, Brand.indigo, Brand.teal, Brand.cyan.opacity(0.6)]
    private static let symbols = ["film", "sparkles.tv", "theatermasks", "music.note.tv", "popcorn", "star"]
    let index: Int
    let width: CGFloat
    let poster: URL?
    @State private var cover: CGImage?

    var body: some View {
        ZStack {
            placeholder
            if let cover {
                Image(decorative: cover, scale: 1).resizable().scaledToFill()
                    .frame(width: width, height: width * 1.5)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: width * 0.08, style: .continuous))
        .task(id: poster) {
            guard let poster else { cover = nil; return }
            if let image = PosterPalette.cachedImage(poster) { cover = image; return }
            guard let image = await PosterPalette.image(poster), !Task.isCancelled else { return }
            // Down each column and across, rather than all at once.
            withAnimation(.easeOut(duration: 0.6).delay(Double(index / 4) * 0.12 + Double(index % 4) * 0.08)) { cover = image }
        }
    }

    private var placeholder: some View {
        let hue = Self.hues[index % Self.hues.count]
        let lit = index % 3 != 1
        return RoundedRectangle(cornerRadius: width * 0.08, style: .continuous)
            .fill(LinearGradient(colors: lit ? [hue.opacity(0.7), hue.opacity(0.28)] : [PosterSurface.raised, PosterSurface.base],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Image(systemName: Self.symbols[index % Self.symbols.count])
                    .font(.system(size: width * 0.26, weight: .semibold))
                    .foregroundStyle(.white.opacity(lit ? 0.55 : 0.18))
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: width * 0.04) {
                    Capsule().frame(width: width * 0.55, height: width * 0.05)
                    Capsule().frame(width: width * 0.32, height: width * 0.05)
                }
                .foregroundStyle(.white.opacity(lit ? 0.35 : 0.12))
                .padding(width * 0.09)
            }
    }
}

/// Neutral tile fills that track the canvas on every platform.
private enum PosterSurface {
    static let base = Color(light: Color(red: 0.88, green: 0.905, blue: 0.94), dark: Color(red: 0.065, green: 0.09, blue: 0.165))
    static let raised = Color(light: Color(red: 0.83, green: 0.86, blue: 0.91), dark: Color(red: 0.11, green: 0.15, blue: 0.25))
}

/// A section of Watch Now that Settings can hide. Each one shows until it is switched off, in each profile on its own
/// (`WatchNowLayout.shows`).
enum HomeSection: String, CaseIterable, Identifiable {
    case recommendations
    var id: String { rawValue }
    /// The sections Watch Now has.
    static var available: [HomeSection] { allCases }
    /// The sections that are rows, in their default order: Up Next is the page's top, not a row.
    static var rowIDs: [String] { allCases.map(\.rawValue) }
    var title: String {
        AppSection.sites.title
    }
    var symbol: String {
        "sparkles"
    }
    var tint: Color {
        .orange
    }
}

/// Settings → Watch Now: which sections the page shows, and whether history names a file's size and quality.
struct WatchNowSettingsView: View {
    #if os(tvOS)
    @AppStorage("watchNow.focusPreview") private var focusPreview = true
    #endif
    @AppStorage(HistoryFileDetails.key) private var showsFileDetails = false
    var body: some View {
        SettingsPage(title: L10n.text("Watch Now"), symbol: AppSection.home.icon, glassCards: true) {
            // The rows in order, and the sources whose homes are rows of their own (#3808).
            WatchNowLayoutGroups()
            #if os(tvOS)
            SettingsGroup {
                TVSettingsToggle(title: L10n.text("Preview Focused Titles"), isOn: $focusPreview)
            }
            #endif
            SettingsGroup(title: L10n.text("Playback History"),
                          footer: L10n.text("Playback History and Continue Watching show the file's size and picture quality beside the episode number, read from the file's name. A name without them shows the episode alone.")) {
                #if os(tvOS)
                TVSettingsToggle(title: L10n.text("Show File Size and Quality"), isOn: $showsFileDetails)
                #else
                Toggle(isOn: $showsFileDetails) {
                    FormLabel(symbol: "doc.text.fill", tint: .blue, title: L10n.text("Show File Size and Quality"))
                }
                .settingsSwitch()
                #endif
            }
            #if !os(tvOS)
            FollowAlertsSettingsGroup()
            #endif
        }
        .watchNowEditing()
    }
}

/// One section's switch, kept with the open profile's Watch Now layout.
struct HomeSectionToggle: View {
    @Environment(Store.self) private var store
    let section: HomeSection
    private var shown: Binding<Bool> {
        let layout = store.watchNowLayout, id = section.rawValue
        return Binding(get: { layout.shows(id) }, set: { layout.setShows(id, $0) })
    }
    var body: some View {
        Group {
            #if os(tvOS)
            TVSettingsToggle(title: section.title, isOn: shown)
            #else
            Toggle(isOn: shown) { FormLabel(symbol: section.symbol, tint: section.tint, title: section.title) }
                .settingsSwitch()
            #endif
        }
        .accessibilityIdentifier("settings.home." + section.rawValue)
    }
}
