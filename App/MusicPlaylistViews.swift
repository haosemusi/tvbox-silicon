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

/// "Add to Playlist" in a song's menu: New Playlist, which makes one holding the songs, then the playlists.
struct MusicPlaylistMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.chooseKugouPlaylist) private var chooseKugouPlaylist
    let tracks: [MusicTrack]

    var body: some View {
        Menu {
            Button { store.playlists.create(name: "", fallback: L10n.text("Untitled Playlist"), tracks: tracks) } label: {
                Label(L10n.text("New Playlist"), systemImage: "plus")
            }
            ForEach(store.playlists.playlists) { playlist in
                Button { store.playlists.add(tracks, to: playlist.id) } label: { Label(playlist.name, systemImage: "music.note.list") }
            }
            if let chooseKugouPlaylist, let account = store.musicAccounts.accounts[.kugou],
               !tracks.isEmpty, tracks.allSatisfy({ $0.ids[.kugou] != nil && !$0.isKugouCloudFile }) {
                Divider()
                Button { chooseKugouPlaylist(account, tracks) } label: {
                    Label(L10n.text("Add to Kugou Playlist"), systemImage: "music.note.list")
                }
                .accessibilityIdentifier("music.kugou.playlists.add")
            }
        } label: {
            Label(L10n.text("Add to Playlist"), systemImage: "text.badge.plus")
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
                    Label(L10n.text("New Playlist"), systemImage: "plus")
                }
                Button { choose(.likedSongs) } label: {
                    Label(MusicLikedView.title, systemImage: "heart")
                }
                if !store.playlists.playlists.isEmpty {
                    Divider()
                    ForEach(store.playlists.playlists) { destination in
                        Button { choose(.playlist(destination.id)) } label: {
                            Label(destination.name, systemImage: "music.note.list")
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

extension View {
    /// Asks for a playlist's name: `confirm` is the button that takes it (Create or Rename).
    func musicPlaylistNamePrompt(_ title: String, isPresented: Binding<Bool>, name: Binding<String>, confirm: String, action: @escaping () -> Void) -> some View {
        alert(title, isPresented: isPresented) {
            TextField(L10n.text("Playlist Name"), text: name)
            Button(confirm, action: action)
            Button(L10n.text("Cancel"), role: .cancel) {}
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
                    Text(L10n.text("%lld playlists", count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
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
    @State private var creating = false
    @State private var renaming: MusicPlaylist?
    @State private var name = ""
    @State private var selection = MusicBatchSelection()

    static var title: String { L10n.text("My Playlists") }
    private static let platforms = [MusicPlatform.kugou, .qq] + MusicPlatform.accountPlatforms.filter { $0 != .kugou && $0 != .qq }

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
                if let platform {
                    if let account = store.musicAccounts.accounts[platform] {
                        MusicAccountPlaylistLibrary(account: account, openSettings: { accountSettings = platform })
                            .id(account.id)
                    } else {
                        EmptyResults(symbol: "person.crop.circle", title: platform.name,
                                     action: L10n.text("Sign In"), actionSymbol: "person.crop.circle") {
                            accountSettings = platform
                        }
                        .padding(.vertical, 24)
                        .tvFocusSection()
                    }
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
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        .fullScreenCover(item: $accountSettings) { MusicAccountSettingsPage(platform: $0) }
        #else
        .sheet(item: $accountSettings) { MusicAccountSettingsPage(platform: $0) }
        #endif
        .musicPlaylistNamePrompt(L10n.text("New Playlist"), isPresented: $creating, name: $name, confirm: L10n.text("Create")) {
            store.playlists.create(name: name, fallback: L10n.text("Untitled Playlist"))
        }
        .musicPlaylistNamePrompt(L10n.text("Rename"), isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } },
                                 name: $name, confirm: L10n.text("Rename")) {
            if let renaming { store.playlists.rename(renaming.id, to: name) }
        }
    }

    private var platformPicker: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    platformChip(nil)
                    ForEach(Self.platforms) { platformChip($0) }
                }
            }
            .padding(.vertical, 4)
        }
        .padding(.bottom, 12)
        .tvFocusSection()
    }

    private func platformChip(_ choice: MusicPlatform?) -> some View {
        Chip(title: choice?.name ?? L10n.text("Default"), selected: platform == choice) {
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
                MusicBatchActions(selection: $selection, available: ids, tracks: chosen.flatMap(\.tracks),
                                  deleteTitle: "Delete Selected Playlists") {
                    store.playlists.deletePlaylists(Set(chosen.map(\.id)))
                }
            } else {
                HStack {
                    Button { name = ""; creating = true } label: {
                        Label(L10n.text("New Playlist"), systemImage: "plus")
                    }
                    .controlButton()
                    Spacer(minLength: 8)
                    MusicSelectButton(selection: $selection).disabled(playlists.isEmpty)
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
                Button { store.music.play(MusicQueue(tracks: playlist.tracks, start: 0, source: playlist.name)) } label: {
                    Label(L10n.text("Play"), systemImage: "play.fill")
                }
                .disabled(playlist.tracks.isEmpty)
                Button { name = playlist.name; renaming = playlist } label: {
                    Label(L10n.text("Rename"), systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) { store.playlists.delete(playlist.id) } label: {
                    Label(L10n.text("Delete Playlist"), systemImage: "trash")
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

/// One playlist: its songs in the order they were added, played as one list. A song leaves from its menu.
struct MusicPlaylistView: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var deleting = false
    @State private var selection = MusicBatchSelection()
    @State private var name = ""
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
        let tracks = playlist?.tracks ?? []
        let title = playlist?.name ?? ""
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if !os(tvOS)
                // A photo the listener gave the playlist leads the page (#3552); without one the page stays as it was.
                if let playlist, artworkRevision >= 0, MusicPlaylistArtwork.exists(id: playlist.id) {
                    PlaylistArtwork(playlist: playlist, size: 72, revision: artworkRevision)
                }
                #endif
                if selection.active {
                    let ids = Set(tracks.map(\.id))
                    let chosen = tracks.filter { selection.ids.contains($0.id) }
                    MusicBatchActions(selection: $selection, available: ids, tracks: chosen,
                                      deleteTitle: "Remove Selected Songs", confirmTitle: "Remove") {
                        store.playlists.removeTracks(Set(chosen.map(\.id)), from: id)
                    }
                    .padding(.bottom, 20)
                } else {
                    header(tracks, title: title).padding(.bottom, 20)
                }
                if tracks.isEmpty {
                    EmptyResults(symbol: "music.note.list", title: L10n.text("No Songs Yet"),
                                 message: L10n.text("Add a song from its menu with Add to Playlist."))
                }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, removeFromPlaylist: { store.playlists.remove(track, from: id) },
                                  isSelected: selection.active ? selection.ids.contains(track.id) : nil) {
                        if selection.active { selection.toggle(track.id) }
                        else { store.music.play(MusicQueue(tracks: tracks, start: index, source: title)) }
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .musicPlaylistNamePrompt(L10n.text("Rename"), isPresented: $renaming, name: $name, confirm: L10n.text("Rename")) {
            store.playlists.rename(id, to: name)
        }
        .confirmationDialog(L10n.text("Delete the playlist “%@”?", title), isPresented: $deleting, titleVisibility: .visible) {
            Button(L10n.text("Delete Playlist"), role: .destructive) {
                store.playlists.delete(id)
                dismiss()
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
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
            Text(L10n.text("%lld songs", tracks.count))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: title)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, source: title)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
                Menu {
                    Button { store.music.addToUpNext(tracks) } label: {
                        Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                    }
                    .disabled(tracks.isEmpty)
                    Button { name = title; renaming = true } label: { Label(L10n.text("Rename"), systemImage: "pencil") }
                    #if !os(tvOS)
                    // The playlist's own photo (#3552): asked for as the reader asks for its background.
                    Divider()
                    Button { choosingPhoto = true } label: {
                        Label(L10n.text(MusicPlaylistArtwork.exists(id: id) ? "Change Image…" : "Choose Image…"), systemImage: "photo")
                    }
                    if MusicPlaylistArtwork.exists(id: id) {
                        Button(role: .destructive) {
                            MusicPlaylistArtwork.remove(id: id)
                            artworkRevision += 1
                        } label: { Label(L10n.text("Remove"), systemImage: "trash") }
                    }
                    #endif
                    Divider()
                    Button(role: .destructive) { deleting = true } label: { Label(L10n.text("Delete Playlist"), systemImage: "trash") }
                } label: {
                    Label(L10n.text("More"), systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .controlButton()
            }
            .fixedSize()
            .tvFocusSection()
            MusicSelectButton(selection: $selection).disabled(tracks.isEmpty)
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

struct MusicBatchSelection {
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

struct MusicSelectButton: View {
    @Binding var selection: MusicBatchSelection

    var body: some View {
        Button { selection.begin() } label: {
            Label(L10n.text("Select Items"), systemImage: "checkmark.circle")
        }
        .controlButton()
    }
}

struct MusicBatchActions: View {
    @Binding var selection: MusicBatchSelection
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
