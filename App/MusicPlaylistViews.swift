import SwiftUI
import TVCore
#if os(iOS)
import UIKit
import PhotosUI
#endif

// The listener's own playlists (#1568). A song's menu adds it to one, or to a new one; My Playlists on the Music
// page lists them. Names are asked for on these pages only, so no song row carries an alert.

/// A playlist's cover: its photo, imported cover, or first song's cover.
/// `revision` redraws it after a photo is saved or removed.
struct PlaylistArtwork: View {
    let playlist: MusicPlaylist
    var size: CGFloat?
    var revision = 0
    @State private var custom: CGImage?

    var body: some View {
        Group {
            if let custom {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { Image(decorative: custom, scale: 1).resizable().scaledToFill() }
                    .frame(width: size, height: size)
                    .posterClip(RoundedRectangle(cornerRadius: max(4, (size ?? 100) * 0.12), style: .continuous))
            } else {
                MusicArtwork(url: playlist.artwork ?? playlist.tracks.first(where: { $0.artwork != nil })?.artwork,
                             size: size, symbol: "music.note.list")
            }
        }
        .task(id: "\(playlist.id)#\(revision)") {
            let id = playlist.id
            custom = await Task.detached(priority: .userInitiated) { MusicPlaylistArtwork.load(id: id) }.value
        }
    }
}

/// "Add to Playlist" in a song's menu: New Playlist…, which asks for a name (#3551) and makes one holding the songs, then
/// the playlists. With `moving`, "Move to Playlist" for songs picked in that playlist (#2022): they leave it for the one chosen.
struct MusicPlaylistMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.chooseKugouPlaylist) private var chooseKugouPlaylist
    let tracks: [MusicTrack]
    /// The playlist on screen, left out of the choices.
    var excluding: String?
    var moving: String?
    /// After a choice is made, as edit mode ends.
    var done: (() -> Void)?

    var body: some View {
        Menu {
            Button {
                store.playlistPrompt = MusicPlaylistPrompt(.create(tracks, moveFrom: moving))
                done?()
            } label: {
                Label(L10n.text("New Playlist…"), menuIcon: "plus")
            }
            ForEach(store.playlists.playlists.filter { $0.id != excluding && $0.id != moving }) { playlist in
                Button {
                    if let moving {
                        store.playlists.move(tracks, from: moving, to: playlist.id)
                        if !tracks.isEmpty { MusicPlaylistToast.shared.show(L10n.text("Moved to “%@”", playlist.name)) }
                    } else if !tracks.isEmpty {
                        if store.playlists.add(tracks, to: playlist.id) > 0 {
                            MusicPlaylistToast.shared.show(L10n.text("Added to “%@”", playlist.name))
                        } else {
                            MusicPlaylistToast.shared.show(L10n.text("Already in “%@”", playlist.name), symbol: "info.circle.fill")
                        }
                    }
                    done?()
                } label: { Label(playlist.name, menuIcon: "music.note.list") }
            }
            if let chooseKugouPlaylist, let account = store.musicAccounts.accounts[.kugou],
               !tracks.isEmpty, tracks.allSatisfy({ $0.ids[.kugou] != nil && !$0.isKugouCloudFile }) {
                Divider()
                Button { chooseKugouPlaylist(account, tracks) } label: {
                    Label(L10n.text("Add to Kugou Playlist"), menuIcon: "music.note.list")
                }
                .accessibilityIdentifier("music.kugou.playlists.add")
            }
        } label: {
            if moving != nil {
                Label(L10n.text("Move to Playlist"), menuIcon: "arrowshape.turn.up.right")
            } else {
                Label(L10n.text("Add to Playlist"), menuIcon: "text.badge.plus")
            }
        }
    }
}

/// Copies the songs already loaded for a platform playlist into the current profile's library.
struct MusicPlaylistImportMenu: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    let playlist: MusicAccountPlaylist
    let tracks: [MusicTrack]
    @State private var pending: Destination?
    @State private var feedback: String?

    private enum Destination {
        case newPlaylist, likedSongs, playlist(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu {
                Button { choose(.newPlaylist) } label: {
                    Label(L10n.text("New Playlist"), menuIcon: "plus")
                }
                Button { choose(.likedSongs) } label: {
                    Label(MusicLikedView.title, menuIcon: "heart")
                }
                if !store.playlists.playlists.isEmpty {
                    Divider()
                    ForEach(store.playlists.playlists) { destination in
                        Button { choose(.playlist(destination.id)) } label: {
                            Label(destination.name, menuIcon: "music.note.list")
                        }
                    }
                }
            } label: {
                Label(L10n.text("Import to Default Playlists"), systemImage: "tray.and.arrow.down")
            }
            #if os(tvOS)
            .menuStyle(.button)
            #endif
            .controlButton()
            .accessibilityIdentifier("music.playlists.import")
            if let feedback {
                Text(feedback).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(L10n.text("Import Available Songs?"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { destination in
            Button(L10n.text("Import Available Songs")) { copy(to: destination) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.text("The platform lists %lld songs. JustSee loaded %lld that can be imported.",
                           playlist.count ?? tracks.count, tracks.count))
        }
    }

    private func choose(_ destination: Destination) {
        if let expected = playlist.count, expected > tracks.count {
            pending = destination
        } else {
            copy(to: destination)
        }
    }

    private func copy(to destination: Destination) {
        guard store.musicAccounts.accounts[account.platform] == account else {
            feedback = L10n.text("Sign in to this music platform again.")
            return
        }
        let name: String
        let added: Int
        switch destination {
        case .newPlaylist:
            let created = store.playlists.create(name: "", fallback: playlist.name, tracks: tracks, artwork: playlist.artwork)
            name = created.name
            added = created.tracks.count
        case .likedSongs:
            name = MusicLikedView.title
            added = store.favorites.likeMusicTracks(tracks)
        case .playlist(let id):
            guard let existing = store.playlists.playlist(id) else {
                feedback = L10n.text("The destination playlist is no longer available.")
                return
            }
            name = existing.name
            added = store.playlists.add(tracks, to: id)
        }
        feedback = added == 0 ? L10n.text("All these songs are already in “%@”.", name)
            : L10n.text("Imported %lld songs into “%@”.", added, name)
    }
}

extension EnvironmentValues {
    @Entry var chooseKugouPlaylist: (@MainActor (MusicAccount, [MusicTrack]) -> Void)? = nil
    @Entry var favoriteKugouTrack: (@MainActor (MusicAccount, MusicTrack) -> Void)? = nil
}

struct KugouPlaylistButton: View {
    @Environment(\.chooseKugouPlaylist) private var chooseKugouPlaylist
    let account: MusicAccount
    let track: MusicTrack

    var body: some View {
        Button { chooseKugouPlaylist?(account, [track]) } label: {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chooseKugouPlaylist == nil)
        .accessibilityLabel(L10n.text("Add to Kugou Playlist"))
        .help(L10n.text("Add to Kugou Playlist"))
        .accessibilityIdentifier("music.kugou.playlists.choose")
    }
}

private struct KugouPlaylistAddition: Identifiable {
    let id = UUID()
    let account: MusicAccount
    let tracks: [MusicTrack]
}

struct KugouPlaylistPresentation: ViewModifier {
    @Environment(Store.self) private var store
    @State private var addition: KugouPlaylistAddition?
    @State private var favoriteError: String?

    func body(content: Content) -> some View {
        content
            .environment(\.chooseKugouPlaylist, { account, tracks in
                addition = KugouPlaylistAddition(account: account, tracks: tracks)
            })
            .environment(\.favoriteKugouTrack, addFavorite)
            .sheet(item: $addition) { KugouPlaylistPicker(addition: $0) }
            .alert(L10n.text("Unable to Complete"), isPresented: Binding(get: { favoriteError != nil }, set: { if !$0 { favoriteError = nil } })) {
                Button(L10n.text("OK"), role: .cancel) { favoriteError = nil }
            } message: {
                Text(favoriteError ?? "")
            }
    }

    private func addFavorite(_ account: MusicAccount, _ track: MusicTrack) {
        Task {
            do { try await store.musicAccounts.addKugouFavorite(track, account: account) }
            catch is CancellationError { }
            catch let error as KugouFavoriteError { favoriteError = error.localizedDescription }
            catch {
                let failure = MusicProviderError(error)
                favoriteError = failure == .authRequired ? L10n.text("Sign in to this music platform again.")
                    : L10n.text("Unable to Add to Playlist: %@", failure.localizedDescription)
            }
        }
    }
}

private struct KugouPlaylistPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let addition: KugouPlaylistAddition
    @State private var playlists: [MusicAccountPlaylist]?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var addedTo: String?
    @State private var pending: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    if let addedTo {
                        Label(L10n.text("Added to “%@”", addedTo), systemImage: "checkmark.circle.fill")
                            .accessibilityIdentifier("music.kugou.playlists.added")
                    } else if let loadError {
                        ErrorState(title: L10n.text("Unable to Load Playlists"), message: loadError, details: "",
                                   retry: { retry += 1 }, busy: false)
                    } else if let playlists {
                        if let saveError { Text(saveError).foregroundStyle(Brand.rose) }
                        if playlists.isEmpty { EmptyResults(symbol: "music.note.list", title: L10n.text("No Playlists")) }
                        ForEach(playlists) { playlist in
                            Button { add(to: playlist) } label: {
                                HStack(spacing: MusicLayout.gap) {
                                    MusicArtwork(url: playlist.artwork, size: MusicLayout.art, symbol: "music.note.list")
                                    Text(playlist.name).lineLimit(1)
                                    Spacer()
                                    if pending == playlist.id { ProgressView().appControlSize(.small) }
                                    else { Image(systemName: "plus").foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .glassRow()
                            .disabled(pending != nil)
                            .accessibilityIdentifier("music.kugou.playlists.destination." + playlist.id)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(24)
                    }
                }
                .padding(24)
            }
            .screenTitle(L10n.text("Add to Kugou Playlist"))
            .screenBackdrop()
            #if os(tvOS)
            .safeAreaInset(edge: .bottom) { done.controlButton().padding() }
            .onExitCommand { if pending == nil { dismiss() } }
            #else
            .toolbar { ToolbarItem(placement: .confirmationAction) { done } }
            #endif
        }
        #if os(iOS)
        .interactiveDismissDisabled(pending != nil)
        #elseif os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #else
        .frame(width: 960, height: 700)
        #endif
        .task(id: retry) {
            loadError = nil
            do { playlists = try await MusicAccountClient.shared.writableKugouPlaylists(for: addition.account) }
            catch {
                guard !Task.isCancelled else { return }
                loadError = message(for: error)
            }
        }
    }

    private var done: some View {
        Button(L10n.text("Done")) { dismiss() }.disabled(pending != nil)
    }

    private func add(to playlist: MusicAccountPlaylist) {
        guard pending == nil else { return }
        pending = playlist.id
        saveError = nil
        Task {
            defer { pending = nil }
            do {
                try await MusicAccountClient.shared.addToKugouPlaylist(addition.tracks, playlist: playlist, account: addition.account)
                store.musicAccounts.kugouPlaylistRevision += 1
                addedTo = playlist.name
            } catch {
                saveError = L10n.text("Unable to Add to Playlist: %@", message(for: error))
            }
        }
    }

    private func message(for error: Error) -> String {
        let failure = MusicProviderError(error)
        return failure == .authRequired ? L10n.text("Sign in to this music platform again.") : failure.localizedDescription
    }
}

/// A playlist's name to ask for: a new one's, holding these songs (moved out of `moveFrom` when given), or a new name for
/// one. Asked once, at the root of the window (`musicPlaylistPrompts`): a song's menu can't hold an alert, and on Apple TV
/// an alert on a pushed page never finishes showing (#272).
struct MusicPlaylistPrompt: Identifiable {
    enum Kind {
        case create([MusicTrack], moveFrom: String?)
        case rename(String)
    }
    let id = UUID()
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
}

extension View {
    /// Shows `Store.playlistPrompt` here while `active`. The root view has it, and Now Playing too on iPhone and iPad, whose
    /// screen covers the root's.
    func musicPlaylistPrompts(active: Bool = true) -> some View { modifier(MusicPlaylistPromptHost(active: active)) }
}

private struct MusicPlaylistPromptHost: ViewModifier {
    @Environment(Store.self) private var store
    let active: Bool
    @State private var name = ""

    func body(content: Content) -> some View {
        let prompt = active ? store.playlistPrompt : nil
        let renaming: Bool = if case .rename = prompt?.kind { true } else { false }
        content
            .alert(L10n.text(renaming ? "Rename" : "New Playlist"), isPresented: Binding(get: { prompt != nil }, set: { if !$0 { store.playlistPrompt = nil } })) {
                TextField(L10n.text("Playlist Name"), text: $name)
                Button(L10n.text(renaming ? "Rename" : "Create")) { commit() }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
            .onChange(of: prompt?.id, initial: true) {
                guard let prompt else { return }
                if case .rename(let id) = prompt.kind { name = store.playlists.playlist(id)?.name ?? "" } else { name = "" }
            }
    }

    private func commit() {
        guard let prompt = store.playlistPrompt else { return }
        switch prompt.kind {
        case .create(let tracks, let source):
            let created = store.playlists.create(name: name, fallback: L10n.text("Untitled Playlist"), tracks: tracks)
            if let source { store.playlists.remove(Set(tracks.map(\.id)), from: source) }
            if !tracks.isEmpty {
                if source == nil {
                    MusicPlaylistToast.shared.show(L10n.text("Added to “%@”", created.name))
                } else {
                    MusicPlaylistToast.shared.show(L10n.text("Moved to “%@”", created.name))
                }
            }
        case .rename(let id):
            store.playlists.rename(id, to: name)
        }
    }
}

/// Opens the listener's playlists and local library shortcuts.
struct MusicPlaylistsLink: View {
    let count: Int

    var body: some View {
        RouteLink { MusicPlaylistsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                Image(systemName: "music.note.list")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicPlaylistsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(MusicCount.playlists(count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityIdentifier("music.playlists")
    }
}

/// The listener's playlists, newest first. Rename or delete one from its menu, or on its page.
struct MusicPlaylistsView: View {
    @Environment(Store.self) private var store
    @State private var platform: MusicPlatform?
    @State private var accountSettings: MusicPlatform?
    @State private var selection = MusicPlaylistBatchSelection()

    static var title: String { L10n.text("My Playlists") }
    private static let platforms = [MusicPlatform.kugou, .qq] + MusicPlatform.accountPlatforms.filter { $0 != .kugou && $0 != .qq }

    private var selectedAccount: MusicAccount? {
        platform.flatMap { store.musicAccounts.accounts[$0] }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if !os(iOS)
                HStack {
                    Text(Self.title).font(.largeTitle.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    MusicDownloadsLink()
                }
                .tvFocusSection()
                #endif
                platformPicker
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                if let account = selectedAccount {
                    MusicAccountPlaylistLibrary(account: account, openSettings: { accountSettings = account.platform })
                        .id(account.id)
                } else {
                    localPlaylists
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        #if os(iOS)
        .screenTitle(Self.title)
        .toolbar { ToolbarItem(placement: .primaryAction) { MusicDownloadsLink() } }
        #elseif os(macOS)
        .navigationTitle(Self.title)
        .toolbar(removing: .title)
        #else
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task { store.musicAccounts.reload() }
        .onChange(of: selectedAccount?.id) { _, id in
            if id == nil { platform = nil }
        }
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        .fullScreenCover(item: $accountSettings) { MusicAccountSettingsPage(platform: $0) }
        #else
        .sheet(item: $accountSettings) { MusicAccountSettingsPage(platform: $0) }
        #endif
    }

    private var platformPicker: some View {
        let signedInPlatforms = Self.platforms.filter { store.musicAccounts.accounts[$0] != nil }
        return ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    platformChip(nil)
                    ForEach(signedInPlatforms) { platformChip($0) }
                }
            }
            .padding(.vertical, 4)
        }
        .padding(.bottom, 12)
        .tvFocusSection()
    }

    private func platformChip(_ choice: MusicPlatform?) -> some View {
        Chip(title: choice?.name ?? L10n.text("Default"), selected: selectedAccount?.platform == choice) {
            if platform != choice { selection.end(); platform = choice }
        }
        .accessibilityIdentifier("music.playlists.platform." + (choice?.rawValue ?? "default"))
    }

    @ViewBuilder private var localPlaylists: some View {
        let playlists = store.playlists.playlists
        Group {
            if selection.active {
                let ids = Set(playlists.map(\.id))
                let chosen = playlists.filter { selection.ids.contains($0.id) }
                MusicPlaylistBatchActions(selection: $selection, available: ids, tracks: chosen.flatMap(\.tracks),
                                          deleteTitle: "Delete Selected Playlists") {
                    store.playlists.deletePlaylists(Set(chosen.map(\.id)))
                }
            } else {
                HStack(spacing: 12) {
                    Button { store.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil)) } label: {
                        Label(L10n.text("New Playlist…"), systemImage: "plus")
                    }
                    .controlButton()
                    MusicImportPlaylistLink()
                    Spacer(minLength: 8)
                    MusicPlaylistSelectButton(selection: $selection).disabled(playlists.isEmpty)
                }
                .tvFocusSection()
            }
        }
        .padding(.vertical, 12)
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3),
                      alignment: .leading, spacing: 18) {
                RouteLink { MusicLikedView() } label: {
                    MusicPlaylistCover(title: MusicLikedView.title, artwork: nil,
                                       count: store.favorites.musicTracks.count, symbol: "heart.fill", tint: Brand.rose)
                }
                .cardButton()
                .disabled(selection.active)
                ForEach(playlists) { playlist in playlistLink(playlist, asTile: true) }
            }
        } else {
            playlistRows(playlists)
        }
        #else
        playlistRows(playlists)
        #endif
    }

    private func playlistRows(_ playlists: [MusicPlaylist]) -> some View {
        Group {
            MusicLikedLink(count: store.favorites.musicTracks.count).disabled(selection.active)
            ForEach(playlists) { playlist in playlistLink(playlist, asTile: false) }
        }
    }

    @ViewBuilder private func playlistLink(_ playlist: MusicPlaylist, asTile: Bool) -> some View {
        if selection.active {
            let selected = selection.ids.contains(playlist.id)
            Button { selection.toggle(playlist.id) } label: {
                playlistLabel(playlist, asTile: asTile, selected: selected)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .musicPlaylistLinkStyle(asTile: asTile)
        } else {
            RouteLink { MusicPlaylistView(id: playlist.id) } label: {
                playlistLabel(playlist, asTile: asTile, selected: nil)
            }
            .musicPlaylistLinkStyle(asTile: asTile)
            .contextMenu {
                Button { store.music.play(MusicQueue(tracks: playlist.tracks(in: store.playlists.order(for: playlist.id)), start: 0, source: playlist.name)) } label: {
                    Label(L10n.text("Play"), menuIcon: "play.fill")
                }
                .disabled(playlist.tracks.isEmpty)
                Button { store.playlistPrompt = MusicPlaylistPrompt(.rename(playlist.id)) } label: {
                    Label(L10n.text("Rename"), menuIcon: "pencil")
                }
                Divider()
                Button(role: .destructive) { store.playlists.delete(playlist.id) } label: {
                    Label(L10n.text("Delete Playlist"), menuIcon: "trash")
                }
            }
        }
    }

    @ViewBuilder private func playlistLabel(_ playlist: MusicPlaylist, asTile: Bool, selected: Bool?) -> some View {
        if asTile {
            MusicPlaylistCover(title: playlist.name, artwork: nil, count: playlist.tracks.count, playlist: playlist)
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        MusicSelectionMark(selected: selected)
                            .padding(6).background(.regularMaterial, in: Circle()).padding(6)
                    }
                }
        } else {
            HStack(spacing: MusicLayout.gap) {
                if let selected { MusicSelectionMark(selected: selected) }
                PlaylistArtwork(playlist: playlist, size: MusicLayout.art)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(L10n.text("%lld songs", playlist.tracks.count))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if selected == nil {
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
    }

}

/// One playlist: its songs in the order they were added (or newest first, #6236), played as one list. A song leaves
/// from its menu.
struct MusicPlaylistView: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    /// Several songs at once (#2022): removed, moved to another playlist, queued or liked together.
    @State private var picker: MusicSongPicker
    #if !os(tvOS)
    /// Narrows a long playlist by title, artist or album (#5795), as Liked Songs does (#1854).
    @State private var filter = ""
    #endif

    init(id: String) {
        self.id = id
        _picker = State(initialValue: MusicSongPicker(.playlist(id)))
    }
    #if !os(tvOS)
    /// The playlist's own photo (#3552): asked for here, redrawn by bumping `artworkRevision`.
    @State private var choosingPhoto = false
    @State private var artworkRevision = 0
    #if os(iOS)
    @State private var pickedPhoto: PhotosPickerItem?
    #endif
    #endif

    var body: some View {
        let playlist = store.playlists.playlist(id)
        // As the page lists them, which is also the order Play, Shuffle's queue and the rest take (#6236).
        let tracks = playlist?.tracks(in: store.playlists.order(for: id)) ?? []
        let title = playlist?.name ?? ""
        #if os(tvOS)
        let shown = tracks
        #else
        let shown = filter.isEmpty ? tracks : tracks.filter { $0.matches(filter) }
        #endif
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if !os(tvOS)
                // A photo the listener gave the playlist leads the page (#3552); without one the page stays as it was.
                if let playlist, artworkRevision >= 0, MusicPlaylistArtwork.exists(id: playlist.id) {
                    PlaylistArtwork(playlist: playlist, size: 72, revision: artworkRevision)
                }
                #endif
                #if os(tvOS)
                if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20) } else { header(tracks, title: title).padding(.bottom, 20) }
                #else
                header(tracks, title: title).padding(.bottom, 20)
                #endif
                if playlist?.songsElsewhere == true {
                    StatusNotice(text: L10n.text("This playlist was made on another device with more songs than iCloud can carry, so only its name came here. Songs added here stay on this device."), symbol: "icloud", tint: .secondary)
                        .padding(.bottom, 12)
                }
                if tracks.isEmpty {
                    EmptyResults(symbol: "music.note.list", title: L10n.text("No Songs Yet"),
                                 message: L10n.text("Add a song from its menu with Add to Playlist."))
                } else if shown.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
                }
                ForEach(shown) { track in
                    MusicTrackRow(track: track, picker: picker, pickable: shown, removeFromPlaylist: { store.playlists.remove(track, from: id) }) {
                        // The whole playlist stays the queue, even when the field narrows what shows: playing a song
                        // found by searching goes on to its neighbours in the playlist.
                        store.music.play(MusicQueue(tracks: tracks, start: tracks.firstIndex(of: track) ?? 0, source: title))
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        #if !os(tvOS)
        // The same field the library pages use: pinned glass on iPhone and iPad, the toolbar's on the Mac.
        .musicOwnSearch(text: $filter, prompt: L10n.text("Search Songs"))
        #endif
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .musicPickerBar(picker, tracks: shown)
        #if DEBUG
        // `-qaSelect <n>` picks the first n songs, for screenshots.
        .task {
            let count = UserDefaults.standard.integer(forKey: "qaSelect")
            if count > 0 { picker.begin(); for track in tracks.prefix(count) { picker.toggle(track) } }
        }
        #endif
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Delete the playlist “%@”?", title), isPresented: $deleting, titleVisibility: .visible) {
            Button(L10n.text("Delete Playlist"), role: .destructive) {
                store.playlists.delete(id)
                dismiss()
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #endif
        #if os(iOS)
        .photosPicker(isPresented: $choosingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = MusicPlaylistArtwork.prepare(data) {
                    try? MusicPlaylistArtwork.save(jpeg, id: id)
                    artworkRevision += 1
                }
                pickedPhoto = nil
            }
        }
        #elseif os(macOS)
        .fileImporter(isPresented: $choosingPhoto, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let data, let jpeg = MusicPlaylistArtwork.prepare(data) {
                try? MusicPlaylistArtwork.save(jpeg, id: id)
                artworkRevision += 1
            }
        }
        #endif
    }

    private func header(_ tracks: [MusicTrack], title: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(tvOS)
            MusicNowPlayingButton()
            #endif
            #if os(macOS)
            Text(title).font(.largeTitle.weight(.bold))
            #endif
            Text(MusicCount.songs(tracks.count))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            MusicHeaderButtonRow { playTitled, shuffleTitled in
                HStack(spacing: 10) {
                    Group {
                        Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: title)) } label: {
                            Label(L10n.text("Play"), systemImage: "play.fill")
                        }
                        .labelStyle(TitledLabelStyle(titled: playTitled))
                        .controlButton(prominent: true)
                        Button { store.music.play(MusicQueue.shuffled(tracks, source: title)) } label: {
                            Label(L10n.text("Shuffle"), systemImage: "shuffle")
                        }
                        .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                        .controlButton()
                    }
                    .disabled(tracks.isEmpty)
                    // Caches the whole playlist, as an album's page does (#5800).
                    MusicDownloadButton(tracks: tracks).controlButton()
                    Menu {
                        // The page's order (#6236): the playlist's own, or the songs added last first. Adding still puts
                        // songs at the end; this only changes how the page lists and plays them.
                        Picker(selection: Binding(get: { store.playlists.order(for: id) }, set: { store.playlists.setOrder($0, for: id) })) {
                            ForEach(MusicPlaylistOrder.allCases, id: \.self) { Label($0.name, menuIcon: $0.symbol).tag($0) }
                        } label: {
                            Label(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down")
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("music.playlist.order")
                        Divider()
                        Button { store.music.addToUpNext(tracks) } label: {
                            Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        .disabled(tracks.isEmpty)
                        Button { store.playlistPrompt = MusicPlaylistPrompt(.rename(id)) } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
                        #if !os(tvOS)
                        // The playlist's own photo (#3552): asked for as the reader asks for its background.
                        Divider()
                        Button { choosingPhoto = true } label: {
                            Label(L10n.text(MusicPlaylistArtwork.exists(id: id) ? "Change Image…" : "Choose Image…"), menuIcon: "photo")
                        }
                        if MusicPlaylistArtwork.exists(id: id) {
                            Button(role: .destructive) {
                                MusicPlaylistArtwork.remove(id: id)
                                artworkRevision += 1
                            } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                        }
                        #endif
                        Divider()
                        #if os(tvOS)
                        // Asked again in a menu, not a dialog: one on a pushed page hangs tvOS 27 (#272).
                        Menu {
                            Button(role: .destructive) { store.playlists.delete(id); dismiss() } label: {
                                Label(L10n.text("Delete Playlist"), menuIcon: "trash")
                            }
                        } label: { Label(L10n.text("Delete Playlist"), menuIcon: "trash") }
                        #else
                        Button(role: .destructive) { deleting = true } label: { Label(L10n.text("Delete Playlist"), menuIcon: "trash") }
                        #endif
                    } label: {
                        Label(L10n.text("More"), systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .controlButton()
                    if !tracks.isEmpty, !picker.active {
                        MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton()
                    }
                }
            }
            .tvFocusSection()
        }
    }
}

struct MusicPlaylistCover: View {
    let title: String
    let artwork: URL?
    var count: Int?
    var symbol = "music.note.list"
    var tint: Color?
    var size: CGFloat?
    var playlist: MusicPlaylist?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let tint {
                RoundedRectangle(cornerRadius: 12).fill(tint.gradient)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: symbol).font(.largeTitle.weight(.semibold)).foregroundStyle(.white)
                    }
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            } else if let playlist {
                PlaylistArtwork(playlist: playlist, size: size).accessibilityHidden(true)
            } else {
                MusicArtwork(url: artwork, size: size, symbol: symbol)
                    .accessibilityHidden(true)
            }
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
            if let count {
                Text(L10n.text("%lld songs", count)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: size ?? .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

private extension View {
    @ViewBuilder func musicPlaylistLinkStyle(asTile: Bool) -> some View {
        if asTile { cardButton() }
        else { glassRow() }
    }
}

struct MusicPlaylistBatchSelection {
    private(set) var active = false
    var ids: Set<String> = []

    mutating func begin() { active = true }
    mutating func end() { active = false; ids.removeAll() }
    mutating func toggle(_ id: String) {
        if ids.remove(id) == nil { ids.insert(id) }
    }
}

struct MusicSelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            .accessibilityHidden(true)
    }
}

struct MusicPlaylistSelectButton: View {
    @Binding var selection: MusicPlaylistBatchSelection

    var body: some View {
        Button { selection.begin() } label: {
            Label(L10n.text("Select Items"), systemImage: "checkmark.circle")
        }
        .controlButton()
    }
}

struct MusicPlaylistBatchActions: View {
    @Binding var selection: MusicPlaylistBatchSelection
    let available: Set<String>
    let tracks: [MusicTrack]
    let deleteTitle: String
    var confirmTitle = "Delete"
    let delete: () -> Void
    @State private var confirmsDelete = false

    var body: some View {
        let count = selection.ids.intersection(available).count
        let all = count > 0 && count == available.count
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { choose(all: all); actions(count: count) }.fixedSize()
            VStack(alignment: .leading, spacing: 10) { choose(all: all); actions(count: count) }
        }
        .tvFocusSection()
    }

    private func choose(all: Bool) -> some View {
        HStack(spacing: 10) {
            Button(L10n.text(all ? "Deselect All" : "Select All")) {
                selection.ids = all ? [] : available
            }
            .controlButton()
            .disabled(available.isEmpty)
            Button(L10n.text("Done")) { selection.end() }.controlButton()
        }
    }

    private func actions(count: Int) -> some View {
        HStack(spacing: 10) {
            Button {
                MusicDownloadLibrary.shared.download(tracks)
                selection.end()
            } label: {
                Label(L10n.text("Download Selected"), systemImage: "arrow.down.circle")
            }
            .controlButton(prominent: true)
            .disabled(tracks.isEmpty)
            Button(role: .destructive) { confirmsDelete = true } label: {
                Label(L10n.text(deleteTitle), systemImage: "trash").labelStyle(.iconOnly)
            }
            .controlButton()
            .accessibilityLabel(L10n.text(deleteTitle))
            .help(L10n.text(deleteTitle))
            .disabled(count == 0)
            .confirmationDialog(L10n.text(deleteTitle), isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button(L10n.text(confirmTitle), role: .destructive) {
                    delete()
                    selection.end()
                }
            }
            Text(L10n.text("%lld selected", count)).font(.footnote).foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// Transient confirmation for adding/moving songs to a playlist (#5891).
@MainActor
@Observable
final class MusicPlaylistToast {
    static let shared = MusicPlaylistToast()
    private(set) var message: String?
    private(set) var symbol = "checkmark.circle.fill"
    @ObservationIgnored private var task: Task<Void, Never>?

    func show(_ message: String, symbol: String = "checkmark.circle.fill") {
        self.message = message
        self.symbol = symbol
        AccessibilityNotification.Announcement(message).post()
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self.message = nil
        }
    }
}

struct MusicPlaylistToastHost: ViewModifier {
    var active = true
    var bottomPadding: CGFloat = 24
    private var toast: MusicPlaylistToast { .shared }
    private var font: Font {
        #if os(tvOS)
        .callout.weight(.semibold)
        #else
        .subheadline.weight(.semibold)
        #endif
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if active, let message = toast.message {
                    Label(message, systemImage: toast.symbol)
                        .font(font)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.85), in: Capsule())
                        .padding(.horizontal, 24)
                        .padding(.bottom, bottomPadding)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.35), value: toast.message)
        }
    }
}
