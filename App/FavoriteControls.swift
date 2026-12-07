import SwiftUI
import TVCore

struct FavoriteHeartButton: View {
    @Environment(Store.self) private var store
    @Environment(\.favoriteKugouTrack) private var favoriteKugouTrack
    let item: FavoriteItem
    let name: String
    /// Draws a dark badge so the heart stays readable on poster artwork.
    var onArtwork = false
    /// An empty artwork heart stays hidden until this is true. A saved heart ignores it.
    var revealed = true
    var iconSize: CGFloat?
    var account: MusicAccount?
    var body: some View {
        let destination = kugouFavoriteDestination(for: item, account: account)
        let on = destination.map { store.musicAccounts.isKugouFavorite($0.track, account: $0.account) } ?? store.favorites.contains(item)
        let saving = destination.map { store.musicAccounts.isSavingKugouFavorite($0.track, account: $0.account) } ?? false
        let shown = on || !onArtwork || revealed
        Button {
            if let destination { favoriteKugouTrack?(destination.account, destination.track) }
            else { store.favorites.toggle(item) }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(onArtwork ? .system(size: 14, weight: .semibold) : iconSize.map { .system(size: $0, weight: .semibold) } ?? .title3)
                .foregroundStyle(on ? Brand.rose : (onArtwork ? Color.white : Color.secondary))
                .contentTransition(.symbolEffect(.replace))
                .artworkBadge(onArtwork)
        }
        .buttonStyle(.plain)
        .disabled(destination != nil && (favoriteKugouTrack == nil || saving || on))
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .accessibilityLabel(destination == nil && on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
        .accessibilityValue(destination != nil && on ? L10n.text("Added.") : "")
    }
}

extension View {
    /// The round badge of a control drawn on poster artwork (the heart, a card's details and remove buttons): one size
    /// and one dark plate for all of them, so a row of them reads as a set. Off, a 44-point plain hit area.
    @ViewBuilder func artworkBadge(_ on: Bool = true, fill: Color? = nil) -> some View {
        if on {
            #if os(tvOS)
            frame(width: 28, height: 28)
                .background(Circle().fill(fill ?? .black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                .contentShape(Circle())
            #else
            // Dark Liquid Glass where the system draws it, so the artwork shows through; a dark plate before it.
            frame(width: 30, height: 30)
                .glassOrFill(.regular.tint(fill ?? .black.opacity(0.25)), fill ?? .black.opacity(0.55), in: Circle())
                .environment(\.colorScheme, .dark)
                .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                .contentShape(Circle())
            #endif
        } else {
            frame(width: 44, height: 44)
        }
    }

    /// Apple TV: Unlike in the focused card's menu (press and hold). The remote cannot reach a heart drawn on a card, so
    /// favorites lists show none there. Elsewhere the heart stays and this does nothing.
    @ViewBuilder func favoriteMenu(_ item: FavoriteItem, name: String) -> some View {
        #if os(tvOS)
        contextMenu { FavoriteMenuButton(item: item, name: name) }
        #else
        self
        #endif
    }
}

struct FavoriteMenuButton: View {
    @Environment(Store.self) private var store
    @Environment(\.favoriteKugouTrack) private var favoriteKugouTrack
    let item: FavoriteItem
    let name: String
    var account: MusicAccount?
    var body: some View {
        let destination = kugouFavoriteDestination(for: item, account: account)
        let on = destination == nil && store.favorites.contains(item)
        let cloudBusy = destination.map {
            store.musicAccounts.isKugouFavorite($0.track, account: $0.account) || store.musicAccounts.isSavingKugouFavorite($0.track, account: $0.account)
        } ?? false
        // A menu row is short: the title is already on the card it was opened from.
        Button(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? "heart.slash" : "heart") {
            if let destination { favoriteKugouTrack?(destination.account, destination.track) }
            else { store.favorites.toggle(item) }
        }
        .disabled(destination != nil && (favoriteKugouTrack == nil || cloudBusy))
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
    }
}

func kugouFavoriteDestination(for item: FavoriteItem, account: MusicAccount?) -> (account: MusicAccount, track: MusicTrack)? {
    guard let account, account.platform == .kugou, case .music(let track) = item,
          track.ids[.kugou] != nil, !track.isKugouCloudFile else { return nil }
    return (account, track)
}

/// A control on poster artwork beside the heart: a white glyph on the same badge. A destructive one turns rose under
/// the pointer, so the warning color shows only when it is about to be pressed.
struct ArtworkBadgeButton: View {
    let symbol: String
    let label: String
    var destructive = false
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .artworkBadge(fill: destructive && hovering ? Brand.rose : nil)
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
        .animation(.smooth(duration: 0.12), value: hovering)
        .accessibilityLabel(label).help(label)
    }
}
