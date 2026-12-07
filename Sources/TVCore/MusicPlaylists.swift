import Foundation
import CoreGraphics
import Observation

/// The photo a playlist was given (#3552), kept in a file beside the playlists and drawn in place of the
/// first song's cover. The playlists themselves live in user defaults; a picture does not belong there.
public enum MusicPlaylistArtwork {
    static var root: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MusicPlaylists", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/MusicPlaylists", directoryHint: .isDirectory)
        #endif
    }
    public static func file(id: String) -> URL { root.appending(path: id + ".jpg") }

    /// The picked picture's data (JPEG, HEIC, PNG…) as a JPEG at most 512 pixels on its longer side;
    /// nil when it isn't an image.
    public static func prepare(_ data: Data) -> Data? { NovelBackgroundImage.prepare(data, maxPixels: 512) }

    public static func save(_ jpeg: Data, id: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try jpeg.write(to: file(id: id), options: .atomic)
    }

    /// The saved photo, decoded; nil when the playlist has none. Off the main thread by the caller.
    public static func load(id: String) -> CGImage? {
        guard let data = try? Data(contentsOf: file(id: id)) else { return nil }
        return NovelBackgroundImage.decode(data, maxPixels: 512)
    }

    public static func exists(id: String) -> Bool { FileManager.default.fileExists(atPath: file(id: id).path) }

    public static func remove(id: String) { try? FileManager.default.removeItem(at: file(id: id)) }
}

/// A playlist the listener made (#1568): a name and songs, in the order they were added.
public struct MusicPlaylist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var tracks: [MusicTrack]
    public var created: Date
    public var artwork: URL?

    public init(id: String = UUID().uuidString, name: String, tracks: [MusicTrack] = [], created: Date = Date(), artwork: URL? = nil) {
        self.id = id; self.name = name; self.tracks = tracks; self.created = created; self.artwork = artwork
    }
}

/// The listener's own playlists, newest first, kept in user defaults beside the favorites (and so per profile).
@MainActor @Observable public final class MusicPlaylists {
    public private(set) var playlists: [MusicPlaylist] = []
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private let defaults: UserDefaults
    private static let storageKey = "musicPlaylists"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey), let saved = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
            playlists = saved
        }
    }

    public func playlist(_ id: String) -> MusicPlaylist? { playlists.first { $0.id == id } }

    /// A new playlist at the top. A blank name becomes `fallback`, numbered when that name is taken.
    @discardableResult public func create(name: String, fallback: String, tracks: [MusicTrack] = [], artwork: URL? = nil) -> MusicPlaylist {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        let unique = tracks.filter { seen.insert($0.id).inserted }
        let playlist = MusicPlaylist(name: typed.isEmpty ? unused(fallback) : typed, tracks: unique, artwork: artwork)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    /// Adds the songs not already in the playlist, at its end. Returns how many were added.
    @discardableResult public func add(_ tracks: [MusicTrack], to id: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        var seen = Set(playlists[index].tracks.map(\.id))
        let additions = tracks.filter { seen.insert($0.id).inserted }
        guard !additions.isEmpty else { return 0 }
        playlists[index].tracks.append(contentsOf: additions)
        save()
        return additions.count
    }

    public func remove(_ track: MusicTrack, from id: String) {
        removeTracks([track.id], from: id)
    }

    public func removeTracks(_ trackIDs: Set<String>, from id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].tracks.removeAll { trackIDs.contains($0.id) }
        save()
    }

    /// A blank name keeps the old one.
    public func rename(_ id: String, to name: String) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = typed
        save()
    }

    public func delete(_ id: String) {
        deletePlaylists([id])
    }

    public func deletePlaylists(_ ids: Set<String>) {
        for playlist in playlists where ids.contains(playlist.id) {
            MusicPlaylistArtwork.remove(id: playlist.id)
        }
        playlists.removeAll { ids.contains($0.id) }
        save()
    }

    /// `name`, or `name 2`, `name 3`… when playlists already use it.
    private func unused(_ name: String) -> String {
        let taken = Set(playlists.map(\.name))
        guard taken.contains(name) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)") { number += 1 }
        return "\(name) \(number)"
    }

    /// The playlists a backup restored, in their order (#3049).
    public func restore(_ playlists: [MusicPlaylist]) {
        var seen = Set<String>()
        self.playlists = playlists.filter { seen.insert($0.id).inserted }
        save()
    }

    public var syncValues: [String: MusicPlaylist] {
        Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func adopt(_ synced: [CloudSyncItem<MusicPlaylist>]) {
        let next = synced.map(\.value).sorted { ($0.created, $0.id) > ($1.created, $1.id) }
        guard next != playlists else { return }
        let kept = Set(next.map(\.id))
        for playlist in playlists where !kept.contains(playlist.id) { MusicPlaylistArtwork.remove(id: playlist.id) }
        playlists = next
        save(notify: false)
    }

    private func save(notify: Bool = true) {
        if let data = try? JSONEncoder().encode(playlists) { defaults.set(data, forKey: Self.storageKey) }
        if notify { onChange?() }
    }
}
