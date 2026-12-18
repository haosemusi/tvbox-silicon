import Foundation

/// Follow the source's ordering within the current line; never jump to another
/// line or wrap the final episode back to the beginning.
public struct EpisodePlaylist: Sendable {
    public let episodes: [Episode]
    public init(_ episodes: [Episode]) { self.episodes = episodes }
    public var flags: [String] {
        var seen = Set<String>()
        return episodes.map(\.flag).filter { seen.insert($0).inserted }
    }
    public func episodes(for flag: String) -> [Episode] { episodes.filter { $0.flag == flag } }
    /// YouTube exposes picture heights as lines. Resume the same clip at 1080p
    /// even when its last session ended on a manually selected or fallback VP9 line.
    public func youtubeStart(for sourceKey: String, videoID: String) -> Episode? {
        guard sourceKey.lowercased() == "youtube", videoID.wholeMatch(of: #/[A-Za-z0-9_-]{11}/#) != nil,
              episodes.allSatisfy({ $0.address == videoID }) else { return nil }
        return episodes.first { $0.flag == "1080p" } ?? episodes.first { $0.flag == "自动" }
    }

    /// The line is the one the episode is on now: a drive aggregator's line may have been renumbered since (#2994).
    public func next(after context: PlaybackHistoryContext) -> Episode? {
        guard let current = context.episode(in: episodes) else { return nil }
        let line = episodes(for: current.flag)
        guard let index = line.firstIndex(of: current), line.indices.contains(index + 1) else { return nil }
        return line[index + 1]
    }
    public func previous(before context: PlaybackHistoryContext) -> Episode? {
        guard let current = context.episode(in: episodes) else { return nil }
        let line = episodes(for: current.flag)
        guard let index = line.firstIndex(of: current), line.indices.contains(index - 1) else { return nil }
        return line[index - 1]
    }

    /// The same episode on the video's other lines, starting right after the current line and wrapping around.
    /// Matches by exact name, else by episode number, else a single-episode film on both lines — the same rules
    /// `PlaybackHistoryEntry.resumePosition(for:among:)` uses to carry progress across lines (#2560).
    public func alternates(for context: PlaybackHistoryContext) -> [Episode] {
        let lines = Lines(episodes)
        let allFlags = lines.flags
        guard allFlags.count > 1 else { return [] }
        let orderedFlags: [String]
        if let currentIndex = allFlags.firstIndex(of: context.episodeFlag) {
            orderedFlags = (1..<allFlags.count).map { allFlags[(currentIndex + $0) % allFlags.count] }
        } else {
            orderedFlags = allFlags.filter { $0 != context.episodeFlag }
        }
        let number = CatalogDanmakuMatcher.episodeNumber(context.episodeName)
        return orderedFlags.compactMap { lines.match(context, on: $0, number: number) }
    }

    /// Reused by the detail page for line counts, pagination and switching.
    public struct Lines: Sendable {
        public let flags: [String]
        private let groups: [String: [Episode]]

        public init(_ episodes: [Episode]) {
            var seen = Set<String>()
            flags = episodes.compactMap { seen.insert($0.flag).inserted ? $0.flag : nil }
            groups = Dictionary(grouping: episodes, by: \.flag)
        }

        public subscript(flag: String) -> [Episode] { groups[flag] ?? [] }

        /// Only an explicit season change starts at the beginning. A missing or
        /// ambiguous match leaves the player alone until the viewer picks an episode.
        public func manualSwitch(from context: PlaybackHistoryContext, to flag: String) -> Episode? {
            if SeasonTitles.isSeasonChange(from: context.episodeFlag, to: flag) { return self[flag].first }
            return match(context, on: flag, number: CatalogDanmakuMatcher.episodeNumber(context.episodeName))
        }

        fileprivate func match(_ context: PlaybackHistoryContext, on flag: String, number: Int?) -> Episode? {
            let line = self[flag]
            let exact = line.filter { $0.name == context.episodeName }
            if exact.count == 1 { return exact.first }
            if let number {
                let numbered = line.filter { CatalogDanmakuMatcher.episodeNumber($0.name) == number }
                if numbered.count == 1 { return numbered.first }
            }
            if self[context.episodeFlag].count <= 1, line.count == 1 { return line.first }
            return nil
        }
    }
}
