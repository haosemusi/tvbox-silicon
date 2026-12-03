import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

// The listener's own playlists (#1568). A song's menu adds it to one, or to a new one; My Playlists on the Music
// page lists them. Names are asked for on these pages only, so no song row carries an alert.

/// "Add to Playlist" in a song's menu: New Playlist, which makes one holding the songs, then the playlists.
struct MusicPlaylistMenu: View {
    @Environment(Store.self) private var store
    let tracks: [MusicTrack]

    var body: some View {
        Menu {
            Button { store.playlists.create(name: "", fallback: L10n.text("Untitled Playlist"), tracks: tracks) } label: {
                Label(L10n.text("New Playlist"), systemImage: "plus")
            }
            ForEach(store.playlists.playlists) { playlist in
                Button { store.playlists.add(tracks, to: playlist.id) } label: { Label(playlist.name, systemImage: "music.note.list") }
            }
        } label: {
            Label(L10n.text("Add to Playlist"), systemImage: "text.badge.plus")
        }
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
    @State private var creating = false
    @State private var renaming: MusicPlaylist?
    @State private var name = ""
    @State private var selection = MusicBatchSelection()

    static var title: String { L10n.text("My Playlists") }

    var body: some View {
        let playlists = store.playlists.playlists
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                MusicDownloadsLink()
                VStack(alignment: .leading, spacing: 14) {
                    #if os(macOS)
                    Text(Self.title).font(.largeTitle.weight(.bold))
                    #endif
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
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .musicPlaylistNamePrompt(L10n.text("New Playlist"), isPresented: $creating, name: $name, confirm: L10n.text("Create")) {
            store.playlists.create(name: name, fallback: L10n.text("Untitled Playlist"))
        }
        .musicPlaylistNamePrompt(L10n.text("Rename"), isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } },
                                 name: $name, confirm: L10n.text("Rename")) {
            if let renaming { store.playlists.rename(renaming.id, to: name) }
        }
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
        let artwork = playlist.tracks.first(where: { $0.artwork != nil })?.artwork
        if asTile {
            MusicPlaylistCover(title: playlist.name, artwork: artwork, count: playlist.tracks.count)
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        MusicSelectionMark(selected: selected)
                            .padding(6).background(.regularMaterial, in: Circle()).padding(6)
                    }
                }
        } else {
            HStack(spacing: MusicLayout.gap) {
                if let selected { MusicSelectionMark(selected: selected) }
                MusicArtwork(url: artwork, size: MusicLayout.art, symbol: "music.note.list")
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

    var body: some View {
        let playlist = store.playlists.playlist(id)
        let tracks = playlist?.tracks ?? []
        let title = playlist?.name ?? ""
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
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
