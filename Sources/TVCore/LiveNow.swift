import Foundation
import Observation

/// Shared by the Live tab and its full list. A slow platform must not hold back other rooms.
@MainActor @Observable public final class LiveNow {
    public struct Entry: Sendable {
        public let room: LiveRoom
        /// Even a room whose title and cover URL haven't changed needs a new preview frame.
        public let revision: UUID
    }

    public private(set) var entries: [String: Entry] = [:]
    public private(set) var failures: Set<String> = []
    public private(set) var checking = false
    @ObservationIgnored private var current: Task<Void, Never>?
    private let lookup: @Sendable (Channel) async throws -> LiveRoom?

    public init(lookup: @escaping @Sendable (Channel) async throws -> LiveRoom? = LiveCatalog.liveFavorite) {
        self.lookup = lookup
    }

    /// Own the request independently of the pull gesture. A new check supersedes any earlier one.
    public func refresh(_ channels: [Channel]) async {
        current?.cancel()
        let ids = Set(channels.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        failures.removeAll()
        checking = !channels.isEmpty
        let task = Task { await check(channels) }
        current = task
        await task.value
        if !task.isCancelled {
            checking = false
            current = nil
        }
    }

    private func check(_ channels: [Channel]) async {
        let revision = UUID()
        let request: @Sendable (Channel) async -> (Channel, Result<LiveRoom?, Error>) = { [lookup] channel in
            do { return (channel, .success(try await lookup(channel))) }
            catch { return (channel, .failure(error)) }
        }
        await withTaskGroup(of: (Channel, Result<LiveRoom?, Error>).self) { group in
            var pending = channels.makeIterator()
            // Platform scripts often share one runtime. Keep at most three requests in flight.
            for _ in 0..<min(3, channels.count) {
                guard !Task.isCancelled, let channel = pending.next() else { return }
                group.addTask { await request(channel) }
            }
            for await (channel, result) in group {
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let room):
                    entries[channel.id] = room.map { Entry(room: $0, revision: revision) }
                case .failure(let error):
                    entries[channel.id] = nil
                    failures.insert(channel.id)
                    Diagnostics.shared.failure("live", "favorite room status \(channel.name)", error)
                }
                if let channel = pending.next() {
                    group.addTask { await request(channel) }
                }
            }
        }
    }
}
