import Foundation

/// Live channels in the order they were listed (a playlist, or the favorites), to switch between them in the player
/// (#1010).
public struct LiveLineup: Sendable {
    public let title: String
    public let channels: [Channel]
    public let groups: [String]
    private let positions: [String: Int]
    private let roomGroups: [URL: String]

    public init(title: String, channels: [Channel],
                roomGroup: (URL) -> String? = { LiveCatalog.room($0)?.platform.name }) {
        self.title = title
        self.channels = channels
        var positions: [String: Int] = [:]
        var roomGroups: [URL: String] = [:], groups: [String] = []
        var seen = Set<String>()
        for (index, channel) in channels.enumerated() {
            let id = channel.id
            if positions[id] == nil { positions[id] = index }
            var group = channel.group
            if group.isEmpty, LiveCatalog.isRoomAddress(channel.url), let name = roomGroup(channel.url) {
                roomGroups[channel.url] = name
                group = name
            }
            if seen.insert(group).inserted { groups.append(group) }
        }
        self.positions = positions
        self.groups = groups
        self.roomGroups = roomGroups
    }

    /// An uncategorized room belongs under its platform. The saved group is part of the channel's ID.
    public func group(for channel: Channel) -> String {
        channel.group.isEmpty ? roomGroups[channel.url] ?? "" : channel.group
    }

    public func channels(in group: String) -> [Channel] {
        groups.count > 1 ? channels.filter { self.group(for: $0) == group } : channels
    }

    public func position(of channel: Channel) -> Int? { positions[channel.id] }
    /// The first of `lists` (a title and its channels) that holds the channel: the playlist a channel found by search
    /// came from, to switch through in the player (#1172).
    public static func first(holding channel: Channel, in lists: [(title: String, channels: [Channel])]) -> LiveLineup? {
        lists.first { $0.channels.contains { $0.id == channel.id } }.map { LiveLineup(title: $0.title, channels: $0.channels) }
    }
    /// The channel before or after, round from the end to the start as a TV's channel buttons go.
    public func neighbor(of channel: Channel, back: Bool) -> Channel? {
        guard channels.count > 1, let at = position(of: channel) else { return nil }
        return channels[(at + (back ? channels.count - 1 : 1)) % channels.count]
    }
}

/// The live channel watched last and the playlist it was picked from (#3985): with Play Last Channel on, opening Live TV
/// plays it again at once instead of asking for a playlist and a channel first.
public struct LastLiveChannel: Codable, Equatable, Sendable {
    /// The playlist's `LiveSource.id`.
    public let source: String
    public let channel: Channel
    public init(source: String, channel: Channel) { self.source = source; self.channel = channel }

    /// Where it is kept: with the open profile's other viewing (`Profiles.currentDefaults`).
    public static let key = "live.lastChannel"
    /// The switch (Settings › Playback), off unless chosen.
    public static let resumeKey = "live.playLastChannel"

    public static func load(from defaults: UserDefaults) -> LastLiveChannel? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LastLiveChannel.self, from: $0) }
    }
    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The channel in the playlist as loaded now: the same address first, else the same name in the same group, else the
    /// same name (a playlist that renews its addresses). Nil when the playlist no longer lists it.
    public func match(in channels: [Channel]) -> Channel? {
        channels.first { $0.id == channel.id }
            ?? channels.first { $0.group == channel.group && $0.name == channel.name }
            ?? channels.first { $0.name == channel.name }
    }
}
