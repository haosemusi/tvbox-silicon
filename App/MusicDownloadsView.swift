import SwiftUI
import TVCore

/// Songs saved for listening without a connection, and those still on their way. Apple TV keeps them
/// in Caches, as it does episodes, and tvOS may clear them when it runs low on space.
struct MusicDownloadsView: View {
    @Environment(Store.self) private var store
    /// Inside the Downloads page, which has its own title.
    var embedded = false
    @State private var selectedPlatform: MusicPlatform?
    @State private var deletion: (platform: MusicPlatform?, ids: [String])?
    @State private var exportRequest: CachedExportRequest?
    /// Several saved songs at once (#2022): deleted, added to a playlist, queued or liked together.
    @State private var picker = MusicSongPicker(.downloads)
    private var library: MusicDownloadLibrary { .shared }

    private static let platformOrder: [MusicPlatform?] = [nil, .kugou] + MusicPlatform.accountPlatforms
        .filter { $0 != .kugou }.map(Optional.some)

    var body: some View {
        let groups = Dictionary(grouping: library.completed, by: \.cachePlatform)
        let platforms = Self.platformOrder.filter { groups[$0] != nil }
        let platform = groups[selectedPlatform] == nil ? (platforms.first ?? nil) : selectedPlatform
        let saved = (groups[platform] ?? []).sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) }
        let page = list(saved, platform: platform, platforms: platforms)
            .screenBackdrop()
            .musicPlayerInset()
            .onChange(of: platforms, initial: true) { selectedPlatform = platform }
            #if os(tvOS)
            .onPlayPauseCommand { store.music.toggle() }
            #endif
            .task { library.forgetMissing() }
            #if os(macOS)
            // Files may have been deleted or moved in Finder while the app was in the background.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in library.forgetMissing() }
            #endif
            .confirmationDialog(L10n.text("Delete all cached songs?"), isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), titleVisibility: .visible, presenting: deletion) { deletion in
                Button(L10n.text("Delete Cached Items"), role: .destructive) { library.remove(deletion.ids) }
            } message: { deletion in
                Text(Self.platformTitle(deletion.platform))
            }
            .cachedExport($exportRequest)
            .musicPickerBar(picker, tracks: saved.map(\.track))
            #if DEBUG
            // `-qaPlayDownloaded 1` plays the newest saved song as soon as there is one.
            .task(id: saved.first?.id) {
                if UserDefaults.standard.bool(forKey: "qaPlayDownloaded"), store.music.track == nil, !saved.isEmpty {
                    store.music.play(MusicQueue(tracks: saved.map(\.track), start: 0, source: Self.title))
                }
            }
            #endif
        if embedded {
            page
        } else {
            page.screenTitle(Self.title)
                #if os(macOS)
                .toolbar(removing: .title)
                #endif
        }
    }

    private func list(_ saved: [MusicDownload], platform: MusicPlatform?, platforms: [MusicPlatform?]) -> some View {
        let tracks = saved.map(\.track)
        let savedIDs = Set(saved.map(\.id))
        let collections = library.collections.filter { !savedIDs.isDisjoint(with: $0.trackIDs) }
        let pending = library.pending
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(macOS)
                if !embedded { Text(Self.title).font(.largeTitle.weight(.bold)) }
                #endif
                if !platforms.isEmpty {
                    platformChips(platforms, selection: platform)
                    #if os(tvOS)
                    if picker.active {
                        MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20)
                    } else {
                        header(tracks, size: saved.reduce(0) { $0 + $1.size }, platform: platform).padding(.bottom, 20)
                    }
                    #else
                    header(tracks, size: saved.reduce(0) { $0 + $1.size }, platform: platform).padding(.bottom, 20)
                    #endif
                }
                if tracks.isEmpty && pending.isEmpty {
                    EmptyResults(symbol: "arrow.down.circle", title: L10n.text("No Cached Songs"),
                                 message: L10n.text("Cache a song, album or playlist from its menu to listen without a connection."))
                }
                if !pending.isEmpty {
                    // Its own stack: a song that finishes moves to the list below under the same ID,
                    // and in one lazy stack its old row stayed on screen in place of the new one.
                    VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                        // The buttons go under the title when a phone has no room beside it.
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 8) {
                                SectionHeader(title: L10n.text("Caching"))
                                Spacer(minLength: 8)
                                MusicPendingActions(pending: pending)
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeader(title: L10n.text("Caching"))
                                MusicPendingActions(pending: pending)
                            }
                        }
                        .padding(.bottom, 8)
                        .tvFocusSection()
                        ForEach(pending) { MusicPendingRow(item: $0) }
                    }
                }
                shelf(L10n.text("Playlists"), collections.filter { $0.collection.kind == .playlist }, platform: platform)
                shelf(L10n.text("Albums"), collections.filter { $0.collection.kind == .album }, platform: platform)
                if !tracks.isEmpty {
                    if !pending.isEmpty || !collections.isEmpty {
                        SectionHeader(title: L10n.text(collections.isEmpty ? "Cached" : "Songs")).padding(.top, 24).padding(.bottom, 8)
                    }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, showsCachedDetails: true, picker: picker, pickable: tracks, export: exportAction(track)) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, source: Self.title))
                        }
                    }
                }
            }
            .pageContainer()
        }
    }

    private static func platformTitle(_ platform: MusicPlatform?) -> String {
        platform?.name ?? L10n.text("Default")
    }

    private func platformChips(_ platforms: [MusicPlatform?], selection: MusicPlatform?) -> some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(platforms, id: \.self) { platform in
                        Chip(title: Self.platformTitle(platform), selected: platform == selection) { selectedPlatform = platform }
                            .accessibilityIdentifier("music.downloads.platform." + (platform?.rawValue ?? "default"))
                    }
                }
            }.padding(.vertical, 4)
        }
        .tvFocusSection()
    }

    static var title: String { L10n.text("Cached Songs") }
    #if os(macOS)
    static let tile: CGFloat = 190, tileSpacing: CGFloat = 18
    #elseif os(tvOS)
    static let tile = MusicBrowseMetrics.cover, tileSpacing = MusicBrowseMetrics.tileSpacing
    #else
    static var tile: CGFloat { Layout.isPad ? 190 : 132 }
    static var tileSpacing: CGFloat { Layout.isPad ? 18 : 16 }
    #endif

    /// Albums or playlists downloaded from their pages, as covers in a row; each opens its saved songs.
    @ViewBuilder private func shelf(_ title: String, _ collections: [MusicDownloadedCollection], platform: MusicPlatform?) -> some View {
        if !collections.isEmpty {
            #if os(tvOS)
            // Watch Now's rail, out to the page's edge as on the Music page.
            WatchNowTVRail(title: title, gutter: Layout.gutter) {
                ForEach(collections) { MusicDownloadedTile(entry: $0, platform: platform, size: Self.tile) }
            }
            .padding(.horizontal, -Layout.gutter)
            .padding(.top, 24)
            #else
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Self.tileSpacing) {
                        ForEach(collections) { MusicDownloadedTile(entry: $0, platform: platform, size: Self.tile) }
                    }
                }
                .scrollClipDisabled()
            }
            .padding(.top, 24)
            #endif
        }
    }

    private func header(_ tracks: [MusicTrack], size: Int64, platform: MusicPlatform?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text([MusicCount.songs(tracks.count), DownloadFormat.size(size)].joined(separator: " · "))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            MusicHeaderButtonRow { playTitled, shuffleTitled in
                HStack(spacing: 10) {
                    Group {
                        Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: Self.title)) } label: {
                            Label(L10n.text("Play"), systemImage: "play.fill")
                        }
                        .labelStyle(TitledLabelStyle(titled: playTitled))
                        .controlButton(prominent: true)
                        Button { store.music.play(MusicQueue.shuffled(tracks, source: Self.title)) } label: {
                            Label(L10n.text("Shuffle"), systemImage: "shuffle")
                        }
                        .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                        .controlButton()
                    }
                    .disabled(tracks.isEmpty)
                    Button { deletion = (platform, tracks.map(\.id)) } label: {
                        Label(L10n.text("Delete Cached Items"), systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .controlButton()
                    .help(L10n.text("Delete Cached Items"))
                    if !tracks.isEmpty, !picker.active { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton().help(L10n.text("Select")) }
                }
            }
            .tvFocusSection()
        }
    }

    /// A saved song's menu exports its file; one still on its way, or gone from disk, has nothing to export. Apple TV
    /// has no share sheet or Files app, so its menu leaves the item out.
    private func exportAction(_ track: MusicTrack) -> (() -> Void)? {
        #if os(tvOS)
        return nil
        #else
        guard let item = library.item(for: track), item.status == .completed else { return nil }
        return {
            let items = CachedExport.songs([item], in: library)
            guard !items.isEmpty else { return }
            exportRequest = CachedExportRequest(items: items)
        }
        #endif
    }
}

/// An album or playlist downloaded from its page: its saved songs in its order with Play and Shuffle,
/// the songs still on their way, and Remove Download for all of it.
struct MusicDownloadedCollectionView: View {
    let id: String
    let platform: MusicPlatform?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemove = false
    @State private var exportRequest: CachedExportRequest?
    private var library: MusicDownloadLibrary { .shared }

    var body: some View {
        if let entry = library.collection(id: id) {
            let collection = entry.collection
            let items = library.items(in: entry).filter { $0.cachePlatform == platform }
            let tracks = items.filter { $0.status == .completed }.map(\.track)
            let pending = items.filter(\.isPending)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    #if os(macOS)
                    MusicCollectionHeader(collection: collection, tracks: tracks).padding(.bottom, 28)
                    #else
                    header(collection, tracks).padding(.bottom, 24)
                    #endif
                    if !pending.isEmpty {
                        VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                            ForEach(pending) { MusicPendingRow(item: $0) }
                        }
                        .padding(.bottom, 12)
                    }
                    #if os(macOS)
                    MusicSongTable(tracks: tracks, numbered: collection.kind == .album, export: { track in
                        exportAction(track)?()
                    }) {
                        store.music.play(MusicQueue(tracks: tracks, start: $0, collection: collection))
                    }
                    #else
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, number: collection.kind == .album ? index + 1 : nil,
                                      export: exportAction(track)) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, collection: collection))
                        }
                    }
                    #endif
                }
                .glassRowInsets()
                .pageContainer()
            }
            .screenBackdrop()
            .screenTitle(ContentText.display(collection.title))
            #if os(macOS)
            .toolbar(removing: .title)
            #endif
            .musicPlayerInset()
            .cachedExport($exportRequest)
            #if os(tvOS)
            .onPlayPauseCommand { store.music.toggle() }
            #else
            .toolbar {
                Button { confirmsRemove = true } label: { Image(systemName: "trash") }
                    .help(L10n.text("Remove from Cache")).accessibilityLabel(L10n.text("Remove from Cache"))
            }
            #endif
            .confirmationDialog(ContentText.display(collection.title), isPresented: $confirmsRemove, titleVisibility: .visible) {
                Button(L10n.text("Remove from Cache"), role: .destructive) {
                    library.remove(collection: id, trackIDs: Set(items.map(\.id)))
                    dismiss()
                }
            }
        } else {
            EmptyResults(symbol: "arrow.down.circle", title: L10n.text("No Cached Songs"), fills: true).screenBackdrop()
        }
    }

    private func header(_ collection: MusicCollection, _ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: MusicLayout.gap * 1.4) {
                MusicArtwork(url: collection.artwork, size: MusicLayout.header, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text(collection.kind == .album ? "Album" : "Playlist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    Text(ContentText.display(collection.title)).font(.title2.weight(.bold)).lineLimit(2)
                    Text([collection.subtitle, MusicCount.songs(tracks.count)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, collection: collection)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, collection: collection)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
                #if os(tvOS)
                // Apple TV hides the navigation bar, and the toolbar's trash with it.
                Button(role: .destructive) { confirmsRemove = true } label: {
                    Label(L10n.text("Remove from Cache"), systemImage: "trash")
                }
                .controlButton()
                #endif
            }
            .fixedSize()
            .tvFocusSection()
        }
    }

    /// A saved song's menu exports its file; one still on its way, or gone from disk, has nothing to export. Apple TV
    /// has no share sheet or Files app, so its menu leaves the item out.
    private func exportAction(_ track: MusicTrack) -> (() -> Void)? {
        #if os(tvOS)
        return nil
        #else
        guard let item = library.item(for: track), item.status == .completed else { return nil }
        return {
            let items = CachedExport.songs([item], in: library)
            guard !items.isEmpty else { return }
            exportRequest = CachedExportRequest(items: items)
        }
        #endif
    }
}

/// A saved album or playlist as its cover, title and song count; it opens the songs saved from it.
private struct MusicDownloadedTile: View {
    let entry: MusicDownloadedCollection
    let platform: MusicPlatform?
    let size: CGFloat
    @State private var hovering = false

    var body: some View {
        let collection = entry.collection
        let saved = MusicDownloadLibrary.shared.items(in: entry).filter { $0.status == .completed && $0.cachePlatform == platform }.count
        #if os(tvOS)
        RouteLink { MusicDownloadedCollectionView(id: entry.id, platform: platform) } label: {
            WatchNowTVCover(title: ContentText.display(collection.title), detail: MusicCount.songs(saved), poster: collection.artwork,
                            square: true, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
        }
        .cardButton()
        #else
        let link = RouteLink { MusicDownloadedCollectionView(id: entry.id, platform: platform) } label: {
            VStack(alignment: .leading, spacing: 7) {
                MusicArtwork(url: collection.artwork, size: size, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(hovering ? 0.12 : 0)) }
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ContentText.display(collection.title)).font(Self.titleFont).foregroundStyle(.primary).lineLimit(1)
                    Text(MusicCount.songs(saved)).font(Self.subtitleFont).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
            .contentShape(.rect)
        }
        link.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
        #endif
    }

    #if !os(tvOS)
    private static let titleFont = Font.subheadline.weight(.medium), subtitleFont = Font.caption
    #endif
}

/// One Pause All (Resume All once paused) for every song on its way, and Cancel All.
private struct MusicPendingActions: View {
    let pending: [MusicDownload]

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let paused = library.isPaused
        HStack(spacing: 8) {
            // Failed songs wait for Retry: with only those left there is nothing to pause.
            if pending.contains(where: { $0.status != .failed }) {
                Button { paused ? library.resumeAll() : library.pauseAll() } label: {
                    Label(L10n.text(paused ? "Resume All" : "Pause All"), systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
            // Busy channels fail a run of songs at once; one press tries them all again.
            if pending.filter({ $0.status == .failed }).count > 1 {
                Button { library.retryFailed() } label: { Label(L10n.text("Retry All"), systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { library.remove(pending.map(\.id)) } label: {
                Label(L10n.text("Cancel All"), systemImage: "xmark")
            }
        }
        .labelStyle(.titleAndIcon)
        #if os(tvOS)
        .controlButton()
        #else
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered).buttonBorderShape(.capsule).appControlSize(.small)
        #endif
        .fixedSize()
    }
}

/// A song on its way: how far it got, or why it stopped, with Retry and Cancel. On Apple TV the row
/// is one button that offers them: small buttons beside each other are hard to reach with a remote.
private struct MusicPendingRow: View {
    let item: MusicDownload
    @State private var choosing = false

    var body: some View {
        #if os(tvOS)
        Button { choosing = true } label: { row.contentShape(.rect) }
            .glassRow()
            .confirmationDialog(item.track.title, isPresented: $choosing, titleVisibility: .visible) {
                if item.status == .failed { Button(L10n.text("Retry")) { MusicDownloadLibrary.shared.retry(item.id) } }
                Button(L10n.text("Cancel Caching"), role: .destructive) { MusicDownloadLibrary.shared.remove([item.id]) }
            }
        #else
        row
        #endif
    }

    private var row: some View {
        HStack(spacing: MusicLayout.gap) {
            MusicArtwork(url: item.track.artwork, size: MusicLayout.art)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.track.title).font(.headline).lineLimit(1)
                Text(status).font(.subheadline).monospacedDigit().lineLimit(2)
                    .foregroundStyle(item.status == .failed ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            #if os(tvOS)
            DownloadState(status: item.status, fraction: item.fraction)
            #else
            if item.status == .failed {
                Button { MusicDownloadLibrary.shared.retry(item.id) } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.semibold)).frame(width: 30, height: 30).contentShape(.rect)
                }
                .buttonStyle(.borderless).help(L10n.text("Retry")).accessibilityLabel(L10n.text("Retry"))
            } else {
                DownloadState(status: item.status, fraction: item.fraction)
            }
            Button { MusicDownloadLibrary.shared.remove([item.id]) } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 30, height: 30).contentShape(.rect)
            }
            .buttonStyle(.borderless).help(L10n.text("Cancel Caching")).accessibilityLabel(L10n.text("Cancel Caching"))
            #endif
        }
        .padding(.vertical, 6)
    }

    private var status: String {
        switch item.status {
        case .queued: L10n.text("Waiting")
        case .paused: L10n.text("Paused")
        case .downloading:
            if let expected = item.expected, expected > 0 {
                L10n.text("%@ of %@", DownloadFormat.size(item.received), DownloadFormat.size(expected))
            } else {
                L10n.text("Caching")
            }
        case .finishing: L10n.text("Finishing…")
        case .failed: item.failure ?? L10n.text("Caching failed")
        case .completed: L10n.text("Cached")
        }
    }
}

/// Opens the device's shared music cache from the My Playlists header.
struct MusicDownloadsLink: View {
    var body: some View {
        RouteLink { MusicDownloadsView() } label: {
            Label(MusicDownloadsView.title, systemImage: "arrow.down")
                .labelStyle(.iconOnly)
        }
        #if !os(iOS)
        .controlButton()
        #endif
        .help(MusicDownloadsView.title)
        .accessibilityLabel(MusicDownloadsView.title)
        .accessibilityIdentifier("music.downloads")
    }
}

/// Download, or Remove Download once every song is saved or on its way, for songs' menus.
struct MusicDownloadMenuItems: View {
    let tracks: [MusicTrack]

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let saved = tracks.compactMap { library.item(for: $0) }
        if tracks.contains(where: { $0.source != nil || $0.ids[.local] != nil }) {
            // A source's episode (#289) downloads from its video page; a local song is a file here already.
            EmptyView()
        } else if !tracks.isEmpty, saved.count == tracks.count {
            Button(role: .destructive) { library.remove(saved.map(\.id)) } label: {
                Label(L10n.text(saved.allSatisfy { $0.status == .completed } ? "Remove from Cache" : "Cancel Caching"), menuIcon: "trash")
            }
        } else {
            Menu {
                MusicDownloadQualityChoices(tracks: tracks)
            } label: {
                Label(L10n.text("Cache"), menuIcon: "arrow.down.circle")
            }
        }
    }
}

private struct MusicDownloadQualityChoices: View {
    @Environment(Store.self) private var store
    let tracks: [MusicTrack]
    var collection: MusicCollection?

    var body: some View {
        let preferred = store.music.preferences.downloadQuality
        Button {
            MusicDownloadLibrary.shared.download(tracks, from: collection)
        } label: {
            Text(L10n.text("Default") + " · " + preferred.downloadName)
        }
        Divider()
        ForEach(MusicAudioQuality.allCases.filter { $0 != preferred }, id: \.self) { quality in
            Button(quality.downloadName) {
                MusicDownloadLibrary.shared.download(tracks, from: collection, quality: quality)
            }
        }
    }
}

/// Downloads an album's or playlist's songs; a check once they are all saved.
struct MusicDownloadButton: View {
    let tracks: [MusicTrack]
    /// The album or playlist they belong to, kept with them for Downloaded Songs.
    var collection: MusicCollection?
    /// The Mac header's buttons have a fixed size.
    var side: CGFloat?

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let items = tracks.compactMap { library.item(for: $0) }
        // Songs saved one by one before still leave the button on until the album or playlist is kept too.
        let kept = collection.map { library.collection(id: $0.id) != nil } ?? true
        let queued = kept && !tracks.isEmpty && items.count == tracks.count && !items.contains { $0.status == .failed }
        let done = queued && items.allSatisfy { $0.status == .completed }
        let label = L10n.text(done ? "Cached" : queued ? "Caching" : "Cache")
        Menu {
            MusicDownloadQualityChoices(tracks: tracks, collection: collection)
        } label: {
            Label(label, systemImage: done ? "checkmark.circle" : queued ? "arrow.down.circle.dotted" : "arrow.down.circle")
                #if !os(tvOS)
                .labelStyle(.iconOnly)
                #endif
                .frame(width: side, height: side)
        }
        #if os(macOS) || os(tvOS)
        .menuStyle(.button)
        #endif
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .disabled(tracks.isEmpty || queued)
        .help(label).accessibilityLabel(label)
    }
}
