import Foundation
import Testing
@testable import TVCore

@MainActor struct LiveNowTests {
    private let platform = LivePlatform(json: ["id": .string("douyin"), "scheme": .string("douyin-live"), "api": .string("/live.js")])!

    private func room(_ id: String, title: String) -> LiveRoom {
        LiveRoom(platform: platform, roomID: id, title: title, host: "Host", cover: nil, online: 1, area: "")
    }

    @Test func refreshRechecksSavedAddressesAndRenewsUnchangedPreviews() async throws {
        let first = room("1", title: "First"), second = room("2", title: "Second")
        let updated = room("1", title: "Updated")
        let channels = [first.channel, second.channel]
        let replies = Replies([first.channel.url: first])
        let live = LiveNow { await replies.lookup($0) }
        await live.refresh(channels)
        #expect(live.entries.count == 1)
        #expect(live.entries[first.channel.id]?.room == first)

        await replies.replace([first.channel.url: updated, second.channel.url: second])
        await live.refresh(channels)
        #expect(live.entries[first.channel.id]?.room == updated)
        let previous = try #require(live.entries[second.channel.id]?.revision)

        await replies.replace([second.channel.url: second])
        await live.refresh(channels)
        #expect(live.entries[first.channel.id] == nil)
        let current = try #require(live.entries[second.channel.id])
        #expect(current.room == second && current.revision != previous)
        await live.refresh([])
        #expect(live.entries.isEmpty && !live.checking)
    }

    private actor Replies {
        var rooms: [URL: LiveRoom]
        init(_ rooms: [URL: LiveRoom]) { self.rooms = rooms }
        func replace(_ rooms: [URL: LiveRoom]) { self.rooms = rooms }
        func lookup(_ channel: Channel) -> LiveRoom? { rooms[channel.url] }
    }

    @Test func lateResultCannotOverwriteANewerPull() async {
        let old = room("1", title: "Old"), new = room("1", title: "New")
        let (requests, sender) = AsyncStream<CheckedContinuation<LiveRoom?, Never>>.makeStream()
        let live = LiveNow { _ in await withCheckedContinuation { sender.yield($0) } }
        var iterator = requests.makeAsyncIterator()
        let first = Task { await live.refresh([old.channel]) }
        let slow = await iterator.next()
        let second = Task { await live.refresh([old.channel]) }
        let fast = await iterator.next()
        second.cancel() // The gesture can end while a request is still outstanding.
        fast?.resume(returning: new)
        await second.value
        slow?.resume(returning: old)
        await first.value
        #expect(live.entries[old.channel.id]?.room == new)
        #expect(!live.checking)
    }

    @Test func switcherSeparatesPlatformsAndKeepsSavedChannels() {
        let first = room("1", title: "First").channel, second = room("2", title: "Second").channel
        let other = Channel(name: "Other", url: URL(string: "other-live://room/1")!)
        let game = Channel(name: "Game", group: "游戏", url: URL(string: "douyin-live://room/3")!)
        let station = Channel(name: "TV", url: URL(string: "https://example.com/live.m3u8")!)
        let channels = [first, other, game, second, station]
        let lineup = LiveLineup(title: "Live", channels: channels) { url in
            url.scheme == "douyin-live" ? "抖音" : "Other"
        }
        #expect(lineup.groups == ["抖音", "Other", "游戏", ""])
        #expect(lineup.group(for: first) == "抖音")
        #expect(lineup.channels(in: "抖音") == [first, second])
        #expect(lineup.channels(in: "") == [station])
        #expect(lineup.channels(in: "游戏") == [game])
        #expect(lineup.position(of: first) == 0)
        #expect(lineup.channels == channels)
    }
}
