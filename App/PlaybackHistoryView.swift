import SwiftUI
import TVCore

/// Watched titles, newest first: resume where you left off, or select titles to remove.
struct PlaybackHistoryView: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    /// All, only videos, or only music (#6933).
    @State private var kind = HistoryKind.all
    @State private var managing = false
    @State private var selected = Set<String>()
    @State private var confirmsDelete = false
    @State private var deletionIDs = Set<String>()
    private var history: PlaybackHistory { store.playbackHistory }
    private var visibleEntries: [PlaybackHistoryEntry] { store.visibleHistory }
    private var entries: [PlaybackHistoryEntry] {
        visibleEntries.filter { kind.keeps($0, store: store) }
    }
    /// Whether the history holds both music and videos, so splitting them helps (#6933).
    private var showsKindFilter: Bool {
        let music = visibleEntries.filter { HistoryKind.music.keeps($0, store: store) }.count
        return music > 0 && music < visibleEntries.count
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                EmptyPage(symbol: AppSection.history.icon, title: L10n.text("No Playback History Yet"),
                          message: L10n.text("Videos you watch appear here, ready to pick up where you left off."),
                          action: L10n.text("Browse Sources"), actionSymbol: AppSection.sites.icon, perform: { store.section = .sites })
            } else {
                content
            }
        }
        .screenBackdrop()
        .historyDetailsDestination()
        .tabTitle(L10n.text("Playback History"))
        #if os(tvOS)
        .remotePage(.history)
        #endif
        #if !os(tvOS)
        // The page's actions live in the bar and, while managing, on a floating bar: both are the system's Liquid Glass.
        .toolbar {
            if !entries.isEmpty { barActions }
            if !managing {
                ToolbarItem(placement: .primaryAction) {
                    filmFavoritesButton
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if managing { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .animation(.smooth(duration: 0.25), value: managing)
        #endif
        .onChange(of: visibleEntries.isEmpty) { _, empty in if empty { managing = false; selected.removeAll() } }
        // Once only music or only videos is left, the chips go and everything shows again (#6933).
        .onChange(of: showsKindFilter) { _, shown in if !shown { kind = .all } }
        #if DEBUG
        // `-qaManageHistory 1` opens the page already managing, with the first two titles selected.
        .onAppear {
            if UserDefaults.standard.bool(forKey: "qaManageHistory") { managing = true; selected = Set(entries.prefix(2).map(\.id)) }
        }
        #endif
        // Leaving the page gives up a title still being prepared.
        .onDisappear { if store.playing == nil { store.cancelResume() } }
        #if os(tvOS)
        .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
        .safeAreaInset(edge: .top) {
            if entries.isEmpty {
                TVPageActionRow { Spacer(); filmFavoritesButton }.padding(.horizontal, Layout.gutter)
            }
        }
        #endif
    }

    private var filmFavoritesButton: some View {
        Button(L10n.text("Film Favorites"), systemImage: AppSection.favorites.icon) {
            openRoute?(Route { AnyView(FavoritesView(openedFromHistory: true)) })
        }
        .labelStyle(.iconOnly)
        .help(L10n.text("Film Favorites"))
        #if os(tvOS)
        .controlButton()
        #endif
        .accessibilityIdentifier("history.favorites")
    }

    private func deleteChosen() {
        history.remove(deletionIDs); selected.subtract(deletionIDs); deletionIDs.removeAll()
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let error = history.persistenceError {
                    StatusNotice(text: L10n.text("Unable to save playback history: %@", error))
                }
                if showsKindFilter { kindFilter }
                header
                LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                    ForEach(entries) { entry in
                        HistoryCard(entry: entry, selection: managing ? selected.contains(entry.id) : nil, details: true,
                                    action: managing ? { tap(entry) } : nil)
                    }
                }
                .tvFocusSection()
            }
            .pageContainer()
        }
    }

    /// All, Videos and Music, so music played from a listening source doesn't bury the videos watched (#6933).
    private var kindFilter: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(HistoryKind.allCases) { choice in
                        Chip(title: choice.title, selected: kind == choice) { kind = choice }
                            .accessibilityIdentifier("history.kind." + choice.rawValue)
                    }
                }
            }.padding(.vertical, 4)
        }
        .tvFocusSection()
    }

    private var posterColumns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 230), spacing: Layout.gridSpacing, alignment: .top)]
        #else
        Layout.posterColumns
        #endif
    }

    /// On Apple TV the count shares a row with the current management actions.
    private var header: some View {
        #if os(tvOS)
        TVPageActionRow {
            SectionHeader(title: L10n.text("%lld titles", entries.count)).lineLimit(1)
            Spacer(minLength: 0)
            actions
        }
        #else
        // A quiet count: the actions are in the bar.
        Text(L10n.text("%lld titles", entries.count)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .monospacedDigit().contentTransition(.numericText())
        #endif
    }

    #if !os(tvOS)
    @ToolbarContentBuilder private var barActions: some ToolbarContent {
        if managing {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Done")) { managing = false; selected.removeAll() }.accessibilityIdentifier("history.manage")
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    recentClearButtons
                    Button(L10n.text("Clear history"), role: .destructive) { deletionIDs = Set(visibleEntries.map(\.id)); confirmsDelete = true }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel(L10n.text("Clear history"))
                .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(L10n.text("Manage history"), systemImage: "checklist") { managing = true }.accessibilityIdentifier("history.manage")
            }
        }
    }

    /// Select all and delete, floating over the grid while managing.
    private var selectionBar: some View {
        let all = !entries.isEmpty && selected.isSuperset(of: entries.map(\.id))
        return GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button(L10n.text(all ? "Deselect All" : "Select all")) { selected = all ? [] : Set(entries.map(\.id)) }
                    .controlButton().accessibilityIdentifier("history.selectAll")
                Button { deletionIDs = selected; confirmsDelete = true } label: {
                    Label(L10n.text("Delete selected (%lld)", selected.count), systemImage: "trash").lineLimit(1).fixedSize()
                }
                .controlButton(prominent: true).disabled(selected.isEmpty).accessibilityIdentifier("history.deleteSelected")
                .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: deleteChosen)
            }
        }
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .controlBackdrop()
    }
    #endif

    #if os(tvOS)
    @ViewBuilder private var actions: some View {
            let all = !entries.isEmpty && selected.isSuperset(of: entries.map(\.id))
            if managing {
                Button(L10n.text(all ? "Deselect All" : "Select all")) { selected = all ? [] : Set(entries.map(\.id)) }
                    .controlButton().accessibilityIdentifier("history.selectAll")
                Button { deletionIDs = selected; confirmsDelete = true } label: {
                    Label(L10n.text("Delete selected (%lld)", selected.count), systemImage: "trash").lineLimit(1).fixedSize()
                }
                .controlButton().disabled(selected.isEmpty).accessibilityIdentifier("history.deleteSelected")
                Button(L10n.text("Done")) { managing = false; selected.removeAll() }
                    .controlButton(prominent: true).accessibilityIdentifier("history.manage")
            } else {
                Menu {
                    recentClearButtons
                    Button(L10n.text("Clear history"), role: .destructive) { deletionIDs = Set(visibleEntries.map(\.id)); confirmsDelete = true }
                } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                Button { managing = true } label: {
                    Label(L10n.text("Manage history"), systemImage: "checklist").lineLimit(1).fixedSize()
                }
                .controlButton().accessibilityIdentifier("history.manage")
                filmFavoritesButton
            }
    }
    #endif

    /// Clear the titles watched in the last hour, three hours, half a day or a day (#5653), each only while
    /// something was watched in it. They go through the same confirmation as Clear history.
    @ViewBuilder private var recentClearButtons: some View {
        ForEach(HistoryClearSpan.allCases) { span in
            let ids = Set(recentEntries(within: span.seconds).map(\.id))
            Button(role: .destructive) { deletionIDs = ids; confirmsDelete = true } label: {
                Label(L10n.text(span.title), menuIcon: "clock.arrow.circlepath")
            }
            .disabled(ids.isEmpty)
        }
    }

    /// The visible titles whose newest record is within the last given number of seconds.
    private func recentEntries(within seconds: TimeInterval) -> [PlaybackHistoryEntry] {
        let since = Date().addingTimeInterval(-seconds)
        return visibleEntries.filter { $0.updatedAt >= since }
    }

    /// Selects or deselects while managing; otherwise the card resumes the title itself.
    private func tap(_ entry: PlaybackHistoryEntry) {
        if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
    }
}

enum HistoryFormat {
    static func status(_ entry: PlaybackHistoryEntry) -> String {
        entry.isWatched ? L10n.text("Watched")
            : entry.completed ? L10n.text("Finished · Watch again") : L10n.text("Continue from %@", EpisodeSkipSettings.formatTime(entry.position))
    }
}

/// A watched title as a poster card, with progress on the poster. The History page (`details`)
/// adds the source and a status for finished or watched titles.
struct HistoryCard: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    @Environment(\.openHistoryDetails) private var openDetails
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    let entry: PlaybackHistoryEntry
    /// Whether the card is selected while managing history; nil outside managing.
    var selection: Bool? = nil
    var details = false
    /// Replaces resuming, for managing.
    var action: (() -> Void)? = nil
    @State private var hovering = false
    /// The TMDB work a Cloud Files folder's history entry found (#2894): its context carries no poster and the raw
    /// folder name, while the file list and poster wall look the title up through CloudPosters.
    @State private var cloudWork: CloudPosters.Work?
    @AppStorage(HistoryFileDetails.key) private var showsFileDetails = false
    /// Touch has no hover, so the empty heart stays available there. The remote cannot press a heart on a card (the
    /// card's menu has Like), so Apple TV shows only a saved one.
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #elseif os(tvOS)
        false
        #else
        true
        #endif
    }
    var body: some View {
        // The heart is a sibling of the poster button, so a click does not resume or change the selection.
        ZStack(alignment: .topLeading) {
            posterButton
            // The History page leaves the poster's corner free; its menu still offers the heart.
            if !details {
                FavoriteHeartButton(item: entry.favoriteItem(), name: entry.context.videoName, onArtwork: true, revealed: heartRevealed)
                    .fixedSize()
                    .padding(8)
                    .allowsHitTesting(drag?.active != true)
            }
        }
        #if !os(tvOS)
        // The menu lifts the whole card. Lifted from the poster alone, it left the heart drawn above
        // the poster behind: alone over the hole for a moment, then gone under the blur, a flicker.
        .contextMenu { menu }
        #endif
        .overlay(alignment: .topTrailing) {
            if selection == nil, hovering {
                HStack(spacing: 6) {
                    if let details = detailsRoute { detailsButton(details) }
                    historyRemove
                }
                    .padding(8)
                    .transition(.opacity)
            }
        }
        #if !os(tvOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
        // Only cards on screen ask; one scrolled away before its turn gives the turn up.
        .task(id: entry.id) { await lookUpCloudPoster() }
    }

    /// A Cloud Files folder's history entry carries no poster and the raw folder name (#2894), so its card looks the
    /// title up the same way the file list and poster wall do. Other entries already carry a poster and skip this.
    private func lookUpCloudPoster() async {
        guard entry.context.poster == nil, entry.context.sourceKey == CloudFiles.sourceKey else { return }
        let name = MediaName(entry.context.videoName, isFile: false)
        guard name.isTitle else { return }
        if let found = await CloudPosters.shared.work(for: name), !Task.isCancelled { cloudWork = found }
    }

    /// Remove control, rose under the pointer. A pointer shows it; the context menu stays for touch and the remote.
    private var historyRemove: some View {
        ArtworkBadgeButton(symbol: "xmark", label: L10n.text("Remove from history"), destructive: true) {
            guard drag?.active != true else { return }
            store.playbackHistory.remove(entry.id)
        }
        .allowsHitTesting(drag?.active != true)
    }

    /// Opens the title's page, with its episodes, instead of resuming it. A pointer shows it; the context menu has it too.
    private func detailsButton(_ route: Route) -> some View {
        ArtworkBadgeButton(symbol: "info", label: L10n.text("Show Details")) {
            guard drag?.active != true else { return }
            openDetails?(route)
        }
        .allowsHitTesting(drag?.active != true)
    }

    /// The title's page, where a tap on the card only resumes it. None on an iPhone, where the tap opens that page.
    private var detailsRoute: Route? {
        guard action == nil, openDetails != nil, let client = store.historyClient(entry) else { return nil }
        #if os(iOS)
        if WatchPage.applies(horizontalSizeClass, verticalSizeClass), !store.resumesInMusicPlayer(entry, client: client) { return nil }
        #endif
        let video = entry.listVideo
        return Route { AnyView(VideoDetailView(video: video, client: client)) }
    }

    private var posterButton: some View {
        Group {
            #if os(iOS)
            // On an iPhone the title's watch page opens and resumes it at the top (`VideoDetailView`).
            // A listening source's episode resumes in the music player instead, with no page under it (#3407).
            if action == nil, WatchPage.applies(horizontalSizeClass, verticalSizeClass), let client = store.historyClient(entry),
               !store.resumesInMusicPlayer(entry, client: client) {
                NavigationLink(value: Route { AnyView(VideoDetailView(video: entry.listVideo, client: client, resume: entry)) }) { cardLabel }
                    .cardButton()
            } else {
                resumeButton
            }
            #else
            resumeButton
            #endif
        }
        .accessibilityAddTraits(selection == true ? [.isSelected] : [])
        .accessibilityIdentifier((selection != nil ? "history.select." : "history.resume.") + entry.context.videoID)
        #if os(tvOS)
        // The remote opens a menu on the focused button, so it stays here.
        .contextMenu { menu }
        #endif
    }

    private var resumeButton: some View {
        Button {
            guard drag?.active != true else { return }
            #if os(tvOS)
            if let detailsRoute, !TVRemote.enabled(TVRemote.nativePlay) { openDetails?(detailsRoute); return }
            #endif
            if let action { action() } else { store.resume(entry) }
        } label: { cardLabel }
        .cardButton()
        #if os(tvOS)
        .remotePlay { if action == nil { store.resume(entry) } else { action?() } }
        #endif
    }

    /// The short episode label when history kept a netdisk file's name (#521, #522): the card cut a long name off after
    /// the show's, so every episode of a series looked the same. With file details on, its size and quality follow
    /// the number (#595).
    private var episodeLabel: String {
        EpisodeLabels.historyLabel(entry.context.episodeName, showsDetails: showsFileDetails)
    }

    private var cardLabel: some View {
        VStack(alignment: centredCaptions ? .center : .leading, spacing: 8) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { PosterImage(url: entry.context.poster ?? cloudWork?.poster, headers: entry.context.posterHeaders ?? [:]) }
                #if os(tvOS)
                .coverOverlay(alignment: .bottom) {
                    if entry.duration > 0 {
                        // White on the artwork, as in the TV app: the accent is near-black in light mode.
                        GeometryReader { proxy in
                            Capsule().fill(.white.opacity(0.25))
                                .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: proxy.size.width * entry.progress) }
                        }
                        .frame(height: 5).padding(10)
                    }
                }
                #else
                // A ring and the percentage in the corner, smaller than a bar across the cover's foot.
                .coverOverlay(alignment: .bottomTrailing) {
                    if entry.duration > 0 {
                        HistoryProgressBadge(progress: entry.progress, finished: entry.completed).padding(8)
                    }
                }
                #endif
                .coverOverlay(alignment: .topTrailing) {
                    if let selection {
                        Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                            .font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(selection ? Brand.onAccent : .white, selection ? Brand.accent : .black.opacity(0.35))
                            .contentTransition(.symbolEffect(.replace))
                            .padding(8)
                    }
                }
                .coverOverlay(animated: true) {
                    // Preparing this title; choosing another card switches to that one.
                    if store.resumingHistoryID == entry.id {
                        ZStack {
                            Color.black.opacity(0.5)
                            ProgressView().appControlSize(.large).tint(.white)
                        }
                    }
                }
                #if os(macOS)
                // A play button in the middle under the pointer (#3688): a click on the card already resumes, but
                // nothing on it said so. Drawn in the card's own button, so a click on it resumes as the card does;
                // not while managing, nor over the spinner of a title being prepared.
                .overlay {
                    if hovering, selection == nil, action == nil, store.resumingHistoryID != entry.id {
                        Image(systemName: "play.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .offset(x: 1.5)
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                #endif
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(selection == false ? 0.6 : 1)
            Text(cloudWork?.name ?? entry.context.videoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                .cardCaption()
            if details {
                Text("\(episodeLabel) · \(SourceLabel(entry.context.sourceName).text)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                if entry.isWatched || entry.completed {
                    Text(HistoryFormat.status(entry)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        .cardCaption()
                }
            } else {
                // The poster already says how far; the line names the episode.
                Text(episodeLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// On Apple TV's Watch Now the captions are centred under the cover, as Discover's.
    private var centredCaptions: Bool {
        #if os(tvOS)
        !details
        #else
        false
        #endif
    }

    @ViewBuilder private var menu: some View {
        if let details = detailsRoute {
            Button(L10n.text("Show Details"), systemImage: "info.circle") { openDetails?(details) }
        }
        FavoriteMenuButton(item: entry.favoriteItem(), name: entry.context.videoName)
        WatchedMenuButtons(context: entry.context, wholeTitle: true)
        Button(L10n.text("Remove from history"), systemImage: "trash", role: .destructive) { store.playbackHistory.remove(entry.id) }
    }
}

/// Mark as Watched and Mark as Unwatched in a title's or an episode's menu (#3833), as Infuse has them. History keeps
/// one entry per title: the episode watched last and where it stopped. A title marked watched leaves Continue Watching
/// until it is played again; an episode marked watched is finished, so the title's page and Continue Watching go on
/// with the next one, as after playing it through, and its line's last episode marks the whole title. Unwatched
/// forgets where the title stopped. Both change the history as playing does, so they sync as it does. Incognito
/// remembers nothing, so it has neither.
struct WatchedMenuButtons: View {
    @Environment(Store.self) private var store
    let context: PlaybackHistoryContext
    /// The whole title (a Continue Watching or History card) rather than one of its episodes.
    var wholeTitle = false
    /// For an episode: it is the last on its line, so watching it finishes the title.
    var lastEpisode = false
    var body: some View {
        if Incognito.shared.remembers {
            let entry = store.playbackHistory.entries.first { $0.id == context.id }
            let here = entry.map { $0.context.episodeID == context.episodeID && $0.context.episodeFlag == context.episodeFlag } ?? false
            let watched = wholeTitle ? entry?.isWatched == true : here && entry?.completed == true
            if !watched {
                Button(L10n.text("Mark as Watched"), systemImage: "checkmark.circle") {
                    store.playbackHistory.markWatched(context, title: wholeTitle || lastEpisode)
                }
            }
            if let entry, wholeTitle || here {
                Button(L10n.text("Mark as Unwatched"), systemImage: "circle") { store.playbackHistory.markUnwatched(entry.id) }
            }
        }
    }
}

private extension View {
    /// Asks before removing history. On iPad the popover points at the selection bar's Delete button (#3446).
    func historyDeleteConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(L10n.text("Remove selected history and its cached content?"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.text("Remove from history"), role: .destructive, action: perform)
                .accessibilityIdentifier("history.confirmDelete")
        } message: {
            Text(L10n.text("Removing a title also clears its cached content and skip times."))
        }
    }
}

extension EnvironmentValues { @Entry var openHistoryDetails: ((Route) -> Void)? = nil }

extension View {
    /// Lets the history cards under it open a title's page (`HistoryCard.detailsRoute`). Outside the cards' lazy grids:
    /// a navigation destination inside a lazy container is not supported.
    func historyDetailsDestination() -> some View { modifier(HistoryDetailsDestination()) }
}

private struct HistoryDetailsDestination: ViewModifier {
    @Environment(\.openRoute) private var openRoute
    @State private var route: Route?
    func body(content: Content) -> some View {
        content
            .environment(\.openHistoryDetails) { if let openRoute { openRoute($0) } else { route = $0 } }
            .navigationDestination(item: $route) { route in
                #if os(macOS)
                route.build().musicBar()
                #else
                route.build()
                #endif
            }
    }
}

#if !os(tvOS)
/// How far a title got, in its cover's corner: a ring and the percentage on a dark plate; to the end, a checkmark.
struct HistoryProgressBadge: View {
    let progress: Double
    var finished = false
    var body: some View {
        let value = min(max(progress, 0), 1)
        HStack(spacing: 4) {
            if finished {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
            } else {
                ZStack {
                    Circle().stroke(.white.opacity(0.3), lineWidth: 2)
                    Circle().trim(from: 0, to: max(value, 0.03))
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                Text(value.formatted(.percent.precision(.fractionLength(0))))
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, finished ? 5 : 6).frame(minWidth: 20, minHeight: 20)
        .background(Capsule().fill(.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(finished ? L10n.text("Watched") : value.formatted(.percent.precision(.fractionLength(0))))
    }
}
#endif

/// The spans of history that can be cleared at once: what was watched in the last hour, three hours,
/// half a day or a day (#5653).
enum HistoryClearSpan: CaseIterable, Identifiable {
    case hour, threeHours, halfDay, day
    var id: Self { self }
    var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .threeHours: 3 * 3600
        case .halfDay: 12 * 3600
        case .day: 24 * 3600
        }
    }
    var title: String {
        switch self {
        case .hour: "Clear the Last Hour"
        case .threeHours: "Clear the Last 3 Hours"
        case .halfDay: "Clear the Last 12 Hours"
        case .day: "Clear the Last Day"
        }
    }
}

/// Which playback history entries the page shows: all, videos, or music (#6933).
private enum HistoryKind: String, CaseIterable, Identifiable {
    case all, videos, music
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .videos: L10n.text("Videos")
        case .music: L10n.text("Music")
        }
    }

    /// Music is what resumes in the music player, as the history card decides it (#3407). An entry whose source is
    /// gone is judged by the source's name.
    @MainActor func keeps(_ entry: PlaybackHistoryEntry, store: Store) -> Bool {
        switch self {
        case .all: return true
        case .videos: return !Self.isMusic(entry, store: store)
        case .music: return Self.isMusic(entry, store: store)
        }
    }

    @MainActor private static func isMusic(_ entry: PlaybackHistoryEntry, store: Store) -> Bool {
        if let client = store.historyClient(entry) { return store.resumesInMusicPlayer(entry, client: client) }
        return AudioSources.isCandidate(name: entry.context.sourceName, api: "")
    }
}
