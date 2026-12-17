import Foundation
import Testing
@testable import TVCore

@MainActor private final class MemoryCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    var synchronizations = 0
    var acceptsSynchronization = true
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { synchronizations += 1; return acceptsSynchronization }
}

/// One device holding names by id, with its own ledger folder and defaults.
@MainActor private final class Device {
    var names: [String: String]
    var others: [String: String]
    let defaults: UserDefaults
    let directory: URL
    let sync: CloudSync
    init(_ cloud: MemoryCloud, names: [String: String] = [:], directory: URL? = nil, defaults: UserDefaults? = nil) {
        self.names = names
        others = [:]
        self.defaults = defaults ?? UserDefaults(suiteName: "cloudsync." + UUID().uuidString)!
        self.directory = directory ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        sync = CloudSync(cloud: cloud, directory: self.directory, defaults: self.defaults)
        sync.register("names", content: .favorites, current: { [unowned self] in self.names },
                      apply: { [unowned self] in self.names = Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.value) }) })
        sync.register("others", content: .following, current: { [unowned self] in self.others },
                      apply: { [unowned self] in self.others = Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.value) }) })
    }
}

@Test @MainActor func additionsAndRemovalsReachTheOtherDevice() {
    let cloud = MemoryCloud()
    let phone = Device(cloud), tv = Device(cloud)
    phone.names["a"] = "Alpha"
    phone.sync.flush()
    tv.sync.flush()
    #expect(tv.names == ["a": "Alpha"])
    tv.names["a"] = nil
    tv.sync.flush()
    phone.sync.flush()
    #expect(phone.names.isEmpty)
    // The removal is remembered, so the phone's next pass doesn't bring it back.
    tv.sync.flush()
    #expect(tv.names.isEmpty)
}

@Test @MainActor func twoDevicesAddingAtOnceKeepBoth() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), mac = Device(cloud, names: ["b": "Beta"])
    phone.sync.flush()
    mac.sync.flush()
    phone.sync.flush()
    #expect(phone.names == ["a": "Alpha", "b": "Beta"])
    #expect(mac.names == phone.names)
}

@Test @MainActor func retiredPreferenceStaysOnThisDevice() throws {
    let cloud = MemoryCloud()
    let device = Device(cloud)
    defer { try? FileManager.default.removeItem(at: device.directory) }
    let key = "catalogPreferences"
    let cloudKey = "sync." + key
    let now = Date()
    var local = [TMDBMatch.key: "0", TMDBMatch.introKey: "1"]
    var ledger = CloudSyncLedger<String>()
    ledger.note(local, now: now)
    try FileManager.default.createDirectory(at: device.directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(ledger).write(to: device.directory.appending(path: key + ".json"))
    ledger.note([TMDBMatch.key: "1", TMDBMatch.introKey: "0"], now: now.addingTimeInterval(1))
    let legacyCloudData = try #require(CloudSync.encode(ledger))
    cloud.values[cloudKey] = legacyCloudData
    device.sync.register(key, excluding: [TMDBMatch.key], current: { local }, apply: { items in
        for item in items { local[item.id] = item.value }
    })

    device.sync.flush(now: now.addingTimeInterval(2))
    #expect(local == [TMDBMatch.key: "0", TMDBMatch.introKey: "0"])
    #expect(cloud.values[cloudKey] == legacyCloudData)

    local[TMDBMatch.key] = "1"
    local[TMDBMatch.introKey] = "1"
    device.sync.flush(now: now.addingTimeInterval(3))
    let stored = try #require(CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values[cloudKey] ?? Data()))
    #expect(Set(stored.records.keys) == [TMDBMatch.introKey])
    #expect(stored.values == [TMDBMatch.introKey: "1"])

    local[TMDBMatch.key] = "0"
    cloud.values[cloudKey] = legacyCloudData
    device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil, now: now.addingTimeInterval(4))
    #expect(local == [TMDBMatch.key: "0", TMDBMatch.introKey: "0"])
}

@Test @MainActor func musicPlaylistSyncCarriesEditsAndDeletions() {
    let cloud = MemoryCloud()
    let phone = Device(cloud), mac = Device(cloud)
    let playlists = MusicPlaylists(defaults: phone.defaults)
    let remote = MusicPlaylists(defaults: mac.defaults)
    for (device, library) in [(phone, playlists), (mac, remote)] {
        let sync = device.sync
        sync.register("musicPlaylists", current: { library.syncValues() }, apply: { library.adopt($0) })
        library.onChange = { [weak sync] in sync?.changed("musicPlaylists") }
    }
    let song = MusicTrack(platform: .netease, songID: "42", title: "Song", artists: ["Artist"])
    let list = playlists.create(name: "Listening", fallback: "Playlist", tracks: [song])
    let other = remote.create(name: "Commute", fallback: "Playlist")
    phone.sync.flushPending()
    mac.sync.flushPending()
    phone.sync.flush()
    #expect(remote.playlist(list.id)?.tracks == [song])
    #expect(playlists.playlist(other.id) != nil)

    remote.rename(list.id, to: "Road Trip")
    mac.sync.flushPending()
    phone.sync.flush()
    #expect(playlists.playlist(list.id)?.name == "Road Trip")
    playlists.delete(list.id)
    phone.sync.flushPending()
    mac.sync.flush()
    #expect(remote.playlist(list.id) == nil)
    #expect(MusicPlaylists(defaults: mac.defaults).playlists.map(\.id) == [other.id])
}

@Test @MainActor func theNewerEditOfOneItemWins() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), mac = Device(cloud)
    let start = Date(timeIntervalSince1970: 1_000_000)
    phone.sync.flush(now: start)
    mac.sync.flush(now: start.addingTimeInterval(1))
    mac.names["a"] = "Renamed"
    mac.sync.flush(now: start.addingTimeInterval(10))
    // The phone's edit is earlier, so the Mac's stays on both.
    phone.names["a"] = "Older"
    phone.sync.flush(now: start.addingTimeInterval(5))
    #expect(phone.names == ["a": "Renamed"])
    mac.sync.flush(now: start.addingTimeInterval(11))
    #expect(mac.names == ["a": "Renamed"])
}

/// A player's history and sync ledger are separate: going offline can delay a saved position's upload.
@MainActor private final class HistoryDevice {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let history: PlaybackHistory
    let sync: CloudSync
    private let suite = "history-sync." + UUID().uuidString

    init(_ cloud: MemoryCloud) {
        history = PlaybackHistory(file: directory.appending(path: "history.json"))
        sync = CloudSync(cloud: cloud, directory: directory.appending(path: "sync"), defaults: UserDefaults(suiteName: suite)!)
        let history = history
        sync.register("history", modifiedAt: { $0.updatedAt }, current: { Dictionary(uniqueKeysWithValues: history.entries.map { ($0.id, $0) }) },
                      apply: { history.adopt($0.map(\.value)) })
    }

    func record(_ episode: String, position: Double = 60, at date: Date) {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Source",
                                             videoID: "series", videoName: "Series", episodeID: episode, episodeName: "Episode " + episode, episodeFlag: "line")
        history.record(context, position: position, duration: 1800, now: date)
    }

    func clean() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@Test @MainActor func aDelayedHistoryUploadDoesNotReplaceMoreRecentViewing() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    mac.record("17", at: start)
    // The Mac's upload is delayed until after the phone has watched and uploaded episode 18.
    phone.record("18", at: start.addingTimeInterval(60))
    phone.sync.flush(now: start.addingTimeInterval(90))
    mac.sync.flush(now: start.addingTimeInterval(120))
    phone.sync.flush(now: start.addingTimeInterval(150))
    #expect(mac.history.entries.first?.context.episodeID == "18")
    #expect(phone.history.entries.first?.context.episodeID == "18")
    #expect(PlaybackHistory(file: phone.directory.appending(path: "history.json")).entries.first?.context.episodeID == "18")
}

@Test @MainActor func deliberatelyRewatchingAnEarlierEpisodeStillSyncsWithAClockBehind() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    phone.record("18", at: start)
    phone.sync.flush(now: start)
    mac.sync.flush(now: start)
    // Having seen episode 18, the viewer deliberately goes back on a device whose clock is behind.
    mac.record("17", at: start.addingTimeInterval(-60))
    mac.sync.flush(now: start.addingTimeInterval(30))
    phone.sync.flush(now: start.addingTimeInterval(60))
    #expect(phone.history.entries.first?.context.episodeID == "17")
    #expect((phone.history.entries.first?.updatedAt ?? .distantPast) > start)
    // Rewinding within the same episode is also a new viewing event, not a maximum-position merge.
    phone.record("17", position: 20, at: start.addingTimeInterval(90))
    phone.sync.flush(now: start.addingTimeInterval(120))
    mac.sync.flush(now: start.addingTimeInterval(150))
    #expect(mac.history.entries.first?.position == 20)
}

@Test @MainActor func oldUploadTimeStampsDoNotMakeStaleHistoryNewer() throws {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    mac.record("17", at: start)
    phone.record("18", at: start.addingTimeInterval(60))
    phone.sync.flush(now: start.addingTimeInterval(90))
    // An old app version stamped its delayed upload at upload time rather than viewing time.
    let old = mac.history.entries[0]
    var legacy = CloudSyncLedger<PlaybackHistoryEntry>()
    legacy.note([old.id: old], now: start.addingTimeInterval(120))
    cloud.values["sync.history"] = try #require(CloudSync.encode(legacy))
    phone.sync.flush(now: start.addingTimeInterval(150))
    mac.sync.flush(now: start.addingTimeInterval(180))
    #expect(phone.history.entries.first?.context.episodeID == "18")
    #expect(mac.history.entries.first?.context.episodeID == "18")
}

@Test @MainActor func delayedHistoryDoesNotResurrectARemovedShow() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 4_000_000)
    let mac = HistoryDevice(cloud), phone = HistoryDevice(cloud)
    defer { mac.clean(); phone.clean() }
    mac.record("17", at: start)
    phone.record("18", at: start.addingTimeInterval(60))
    phone.sync.flush(now: start.addingTimeInterval(90))
    phone.history.clear()
    phone.sync.flush(now: start.addingTimeInterval(120))
    mac.sync.flush(now: start.addingTimeInterval(150))
    phone.sync.flush(now: start.addingTimeInterval(180))
    #expect(mac.history.entries.isEmpty)
    #expect(phone.history.entries.isEmpty)
    // Deliberate playback after the deletion is still allowed to add the show again.
    mac.record("17", at: start.addingTimeInterval(200))
    mac.sync.flush(now: start.addingTimeInterval(230))
    phone.sync.flush(now: start.addingTimeInterval(260))
    #expect(phone.history.entries.first?.context.episodeID == "17")
}

@Test func aLocalEditIsStampedAfterWhatItReplacesEvenWithAClockBehind() {
    let ahead = Date(timeIntervalSince1970: 2_000_000)
    var ledger = CloudSyncLedger<String>()
    ledger.merge({ var other = CloudSyncLedger<String>(); other.note(["a": "Remote"], now: ahead); return other }())
    ledger.note(["a": "Local"], now: ahead.addingTimeInterval(-60))
    #expect(ledger.records["a"]!.stamp > ahead)
    ledger.note([:], now: ahead.addingTimeInterval(-60))
    #expect(ledger.records["a"]!.value == nil)
}

@Test func oldRemovalsArePrunedButRecentOnesStay() {
    let now = Date(timeIntervalSince1970: 3_000_000)
    var ledger = CloudSyncLedger<String>()
    ledger.note(["old": "x", "new": "y", "kept": "z"], now: now.addingTimeInterval(-200 * 86400))
    ledger.note(["new": "y", "kept": "z"], now: now.addingTimeInterval(-100 * 86400))
    ledger.note(["kept": "z"], now: now.addingTimeInterval(-1))
    ledger.prune(before: now.addingTimeInterval(-CloudSync.removalLifetime))
    #expect(Set(ledger.records.keys) == ["new", "kept"])
}

@Test @MainActor func cloudSyncContentChoicesAreLocalAndBlockBothDirections() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), tv = Device(cloud)
    phone.sync.start()
    tv.sync.start()
    #expect(CloudSync.Content.allCases.allSatisfy { phone.sync.isEnabled(for: $0) })
    let before = cloud.values
    phone.names["local"] = "Local"
    phone.sync.changed("names")
    phone.sync.setEnabled(false, for: .favorites)
    phone.sync.flushPending()
    #expect(cloud.values == before)
    #expect(tv.sync.isEnabled(for: .favorites))

    tv.names["remote"] = "Remote"
    tv.sync.flush()
    phone.others["shared"] = "Shared"
    phone.sync.changed("others")
    phone.sync.flushPending()
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.names"])
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreInitialSyncChange, keys: nil)
    tv.sync.flush()
    #expect(phone.names["remote"] == nil)
    #expect(tv.names["local"] == nil)
    #expect(tv.others == phone.others)
    #expect(Set(cloud.values.keys) == ["sync.names", "sync.others"])
}

@Test @MainActor func cloudSyncContentRejoinsAfterRestartWithoutDeletingCloudItems() {
    let cloud = MemoryCloud()
    let first = Device(cloud, names: ["a": "Alpha"])
    first.sync.start()
    first.sync.setEnabled(false, for: .favorites)
    let reopened = Device(cloud, names: ["b": "Beta"], directory: first.directory, defaults: first.defaults)
    reopened.sync.start()
    reopened.sync.setEnabled(false)
    reopened.sync.setEnabled(true)
    #expect(!reopened.sync.isEnabled(for: .favorites))
    #expect(reopened.names == ["b": "Beta"])
    reopened.others["pending"] = "Wait"
    reopened.sync.changed("others")
    reopened.sync.setEnabled(true, for: .favorites)
    #expect(reopened.names == ["a": "Alpha", "b": "Beta"])
    #expect(cloud.values["sync.others"] == nil)
    reopened.sync.flushPending()
    #expect(cloud.values["sync.others"] != nil)
}

@Test @MainActor func cloudSyncContentDefersAccountChangeForEveryDisabledChannel() {
    let cloud = MemoryCloud(), device = Device(cloud, names: ["old": "Old account"])
    var extra = ["first": "Local"]
    device.sync.register("extra", content: .favorites, current: { extra },
                         apply: { extra = Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.value) }) })
    device.sync.start()
    device.sync.setEnabled(false, for: .favorites)
    cloud.values.removeAll()
    let other = Device(cloud, names: ["new": "New account"])
    other.sync.register("extra", content: .favorites, current: { ["second": "Remote"] }, apply: { _ in })
    other.sync.flush()
    let saved = cloud.values
    device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(device.names == ["old": "Old account"])
    #expect(extra == ["first": "Local"])
    device.sync.setEnabled(true, for: .favorites)
    #expect(device.names == ["new": "New account"])
    #expect(extra == ["second": "Remote"])
    #expect(cloud.values == saved)
}

@Test @MainActor func turnedOffNothingIsSentOrTaken() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.defaults.set(false, forKey: CloudSync.enabledKey)
    phone.sync.flush()
    #expect(cloud.values.isEmpty)
    phone.sync.setEnabled(true)
    #expect(cloud.values["sync.names"] != nil)
}

/// Removing items while iCloud sync is off must not delete the cloud copy when sync is turned back on (#2446).
@Test @MainActor func turningOffAndBackOnRestoresCloudItemsInsteadOfDeletingThem() {
    let cloud = MemoryCloud(), start = Date().addingTimeInterval(-60)
    let mac = Device(cloud, names: ["a": "Alpha", "b": "Beta"]), phone = Device(cloud)
    mac.sync.flush(now: start)
    phone.sync.flush(now: start.addingTimeInterval(1))
    mac.sync.setEnabled(false)
    // Local removal and addition while sync is off; another device edits a synced item meanwhile.
    mac.names["a"] = nil
    mac.names["c"] = "Charlie"
    phone.names["b"] = "Beta 2"
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.setEnabled(true)
    phone.sync.flush(now: start.addingTimeInterval(20))
    #expect(mac.names == ["a": "Alpha", "b": "Beta 2", "c": "Charlie"])
    #expect(phone.names == mac.names)
}

/// Turning sync off, clearing local data, restarting the app, and turning sync back on still restores iCloud (#2446).
@Test @MainActor func turningOffClearingRestartingAndTurningBackOnRestoresCloudBackup() {
    let cloud = MemoryCloud()
    let first = Device(cloud, names: ["a": "Alpha", "b": "Beta"])
    first.sync.flush()
    first.sync.setEnabled(false)
    // App restarts with sync still off and an empty local store, then the viewer turns sync back on.
    let reopened = Device(cloud, names: [:], directory: first.directory, defaults: first.defaults)
    reopened.sync.start()
    #expect(reopened.names.isEmpty)
    reopened.sync.setEnabled(true)
    #expect(reopened.names == ["a": "Alpha", "b": "Beta"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.values == ["a": "Alpha", "b": "Beta"])
}

/// If iCloud has not delivered its copy yet when sync turns back on with an empty local store, nothing is pushed
/// and the later initial sync restores the cloud backup instead of deleting it (#2446).
@Test @MainActor func turningBackOnBeforeInitialSyncDoesNotDeleteCloudBackup() {
    let cloud = MemoryCloud()
    let mac = Device(cloud, names: ["a": "Alpha"])
    mac.sync.flush()
    let backup = cloud.values
    mac.sync.setEnabled(false)
    mac.names = [:]
    cloud.values = [:]
    mac.sync.setEnabled(true)
    #expect(cloud.values.isEmpty)
    cloud.values = backup
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreInitialSyncChange, keys: nil)
    #expect(mac.names == ["a": "Alpha"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.values == ["a": "Alpha"])
}

/// A deletion made on another device while this device had sync off still applies when sync turns back on (#2446).
@Test @MainActor func remoteDeletionsWhileTurnedOffStillApplyWhenTurnedBackOn() {
    let cloud = MemoryCloud(), start = Date().addingTimeInterval(-60)
    let mac = Device(cloud, names: ["a": "Alpha", "b": "Beta"]), phone = Device(cloud)
    mac.sync.flush(now: start)
    phone.sync.flush(now: start.addingTimeInterval(1))
    mac.sync.setEnabled(false)
    phone.names["b"] = nil
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.setEnabled(true)
    #expect(mac.names == ["a": "Alpha"])
    phone.sync.flush(now: start.addingTimeInterval(20))
    #expect(phone.names == ["a": "Alpha"])
}

/// An unreadable cloud copy is left alone on a normal flush instead of being treated as empty and overwritten.
@Test @MainActor func unreadableCloudCopyIsNotOverwrittenOnFlush() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    let unreadable = Data("future format".utf8)
    cloud.values["sync.names"] = unreadable
    phone.names["a"] = "Changed"
    phone.sync.flush()
    #expect(cloud.values["sync.names"] == unreadable)
    #expect(phone.sync.status == .invalidData)
    phone.sync.flush(["sync.others"])
    #expect(phone.sync.status == .invalidData)
    cloud.values["sync.names"] = nil
    phone.sync.flush(["sync.names"])
    #expect(phone.sync.status == .starting)
}

@Test @MainActor func cloudSyncStatusTracksAvailabilityQuotaAndProfile() {
    let cloud = MemoryCloud(), device = Device(cloud)
    #expect(device.sync.status == .starting)
    cloud.acceptsSynchronization = false
    device.sync.start()
    #expect(device.sync.status == .unavailable)
    cloud.acceptsSynchronization = true
    device.sync.refresh()
    #expect(device.sync.status == .enabled)

    device.sync.receive(reason: NSUbiquitousKeyValueStoreQuotaViolationChange, keys: nil)
    device.sync.refresh()
    #expect(device.sync.status == .quotaWarning)
    device.sync.isSuspended = true
    #expect(device.sync.status == .paused)
    device.sync.isSuspended = false
    #expect(device.sync.status == .quotaWarning)

    device.sync.setEnabled(false)
    #expect(device.sync.status == .off)
    device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    device.sync.setEnabled(true)
    #expect(device.sync.status == .enabled)
}

@Test @MainActor func cloudSyncSelectionWhileOffAndEmptySelection() async {
    let cloud = MemoryCloud(), device = Device(cloud, names: ["a": "Alpha"])
    device.sync.setEnabled(false)
    for kind in CloudSync.Content.allCases { device.sync.setEnabled(false, for: kind) }
    #expect(device.sync.enabledContent.isEmpty)
    #expect(device.sync.status == .off)
    #expect(cloud.synchronizations == 0)
    device.sync.setEnabled(true)
    #expect(device.sync.status == .noContent)
    let before = cloud.synchronizations
    await device.sync.syncNow(answerWait: .zero)
    #expect(cloud.synchronizations == before)
    #expect(cloud.values.isEmpty)

    device.sync.setEnabled(true, for: .favorites)
    #expect(device.sync.enabledContent == [.favorites])
    #expect(device.sync.status == .enabled)
    #expect(cloud.values["sync.names"] != nil)
}

@Test @MainActor func cloudSyncRequestAndDeliveryRemainDistinctAfterFailure() async {
    let cloud = MemoryCloud(), device = Device(cloud)
    cloud.acceptsSynchronization = false
    device.sync.start()
    await device.sync.syncNow(answerWait: .zero)
    #expect(device.sync.activity.lastRequest != nil)
    #expect(device.sync.lastCloudUpdate == nil)
    #expect(device.sync.activity.unavailable)

    let delivery = Date()
    device.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.names"], now: delivery)
    #expect(device.sync.lastCloudUpdate == delivery)
    #expect(device.sync.status == .enabled)
    #expect(!device.sync.activity.unavailable)
    device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(device.sync.activity.lastRequest == nil)
    #expect(device.sync.lastCloudUpdate == nil)
}

@Test @MainActor func cloudSyncValueLimitWarningClearsAfterTheDataShrinks() {
    let cloud = MemoryCloud(), phone = Device(cloud)
    let bytes = Data((0..<CloudSync.valueLimit * 2).map { _ in UInt8.random(in: .min ... .max) })
    phone.names["a"] = bytes.base64EncodedString()
    phone.sync.flush()
    #expect(phone.sync.status == .valueLimit)
    #expect(cloud.values["sync.names"] == nil)

    phone.names["a"] = "Alpha"
    phone.sync.flush()
    #expect(phone.sync.status == .starting)
    #expect(cloud.values["sync.names"] != nil)
}

@Test @MainActor func cloudSyncDatesDistinguishCloudUpdatesFromAppliedContent() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), mac = Device(cloud)
    let first = Date(timeIntervalSince1970: 6_000_000)
    let second = first.addingTimeInterval(1)
    phone.sync.flush(now: first)
    #expect(phone.sync.lastMerge.isEmpty)
    mac.sync.flush(now: first)
    #expect(mac.sync.lastMerge == [.favorites: first])
    #expect(mac.sync.lastCloudUpdate == nil)

    mac.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["unrelated"], now: second)
    #expect(mac.sync.lastCloudUpdate == nil)
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.names"], now: second)
    #expect(mac.sync.lastCloudUpdate == second)
    #expect(mac.sync.lastMerge == [.favorites: first])

    phone.others["b"] = "Beta"
    phone.sync.flush(now: second)
    mac.sync.isSuspended = true
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.others"], now: second)
    #expect(mac.sync.lastMerge == [.favorites: first])
    mac.sync.isSuspended = false
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.others"], now: second)
    #expect(mac.sync.lastMerge == [.favorites: first, .following: second])

    cloud.values.removeAll()
    mac.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(mac.sync.lastCloudUpdate == nil)
    #expect(mac.sync.lastMerge.isEmpty)
}

/// Clearing a ledger on an account change with an empty store persists to disk, so restarting never pushes old removals.
@Test @MainActor func accountChangeToEmptyStoreSavesClearedLedgerAcrossRestarts() {
    let cloud = MemoryCloud(), start = Date(timeIntervalSince1970: 5_200_000)
    let first = Device(cloud, names: ["a": "Alpha"])
    first.sync.flush(now: start)
    first.names = [:]
    cloud.values = [:]
    first.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    // Another device later writes to iCloud, and this device restarts from its saved ledger directory.
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush(now: start.addingTimeInterval(10))
    let reopened = Device(cloud, names: [:], directory: first.directory, defaults: first.defaults)
    reopened.sync.flush(now: start.addingTimeInterval(20))
    #expect(reopened.names == ["a": "Alpha"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.values == ["a": "Alpha"])
}

/// Another profile than the main one is open (#1456): its library neither goes up nor takes the cloud's, and the main
/// library merges once it is back.
@Test @MainActor func suspendedNothingIsSentOrTakenUntilResumed() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"]), tv = Device(cloud, names: ["b": "Beta"])
    tv.sync.flush()
    phone.sync.isSuspended = true
    phone.sync.start()
    phone.sync.flush()
    phone.sync.changed("names")
    phone.sync.receive(reason: nil, keys: ["sync.names"])
    #expect(phone.names == ["a": "Alpha"] && cloud.values["sync.names"].flatMap { CloudSync.decode(CloudSyncLedger<String>.self, from: $0) }?.values == ["b": "Beta"])
    phone.sync.isSuspended = false
    #expect(phone.names == ["a": "Alpha", "b": "Beta"])
}

@Test @MainActor func anotherICloudAccountGetsThisDevicesItemsInsteadOfRemovals() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    phone.names = [:]
    cloud.values = [:]
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records.isEmpty ?? true)
}

/// A TV that signs out of one account and into another shows what that account has, never what the first one
/// left on the device (#584).
@Test @MainActor func anotherICloudAccountShowsItsOwnItemsAndKeepsTheOldOnesOut() {
    let cloud = MemoryCloud()
    let tv = Device(cloud, names: ["a": "Alpha"])
    tv.sync.flush(now: Date(timeIntervalSince1970: 1_000_000))
    // The second account already synced a show from another device.
    cloud.values = [:]
    let phone = Device(cloud, names: ["b": "Beta"])
    phone.sync.flush(now: Date(timeIntervalSince1970: 1_000_100))
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(tv.names == ["b": "Beta"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records["a"] == nil)
}

/// An account that never synced starts from what the device holds, so switching to it keeps the subscriptions
/// and favorites instead of emptying them.
@Test @MainActor func anICloudAccountThatNeverSyncedStartsWithWhatTheDeviceHolds() {
    let cloud = MemoryCloud()
    let tv = Device(cloud, names: ["a": "Alpha"])
    tv.sync.flush()
    cloud.values = [:]
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(tv.names == ["a": "Alpha"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records["a"]?.value == "Alpha")
}

/// The second account's copy is left as it is while this build cannot read it: the old account's items stay on
/// the device instead of being pushed over it, and are replaced once its own copy can be read (#2347).
@Test @MainActor func anotherICloudAccountWithAnUnreadableCopyIsNotOverwritten() {
    let cloud = MemoryCloud()
    let tv = Device(cloud, names: ["a": "Alpha"])
    tv.sync.flush(now: Date(timeIntervalSince1970: 1_000_000))
    let unreadable = Data("not a ledger".utf8)
    cloud.values["sync.names"] = unreadable
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(cloud.values["sync.names"] == unreadable)
    #expect(tv.names == ["a": "Alpha"])
    // Another device of the second account writes a copy this build can read.
    cloud.values = [:]
    let phone = Device(cloud, names: ["b": "Beta"])
    phone.sync.flush(now: Date(timeIntervalSince1970: 1_000_100))
    tv.sync.flush(now: Date(timeIntervalSince1970: 1_000_200))
    #expect(tv.names == ["b": "Beta"])
    let ledger = CloudSync.decode(CloudSyncLedger<String>.self, from: cloud.values["sync.names"] ?? Data())
    #expect(ledger?.records["a"] == nil)
}

/// Coming back to the front asks iCloud for what changed while the app was away; what it brings, another
/// account's copy included, merges when the store's notification arrives (#584). Before `start()` nothing
/// happens, so the first merge still waits for the saved subscriptions.
@Test @MainActor func aForegroundRefreshAsksICloudAndTheNotificationMerges() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.sync.flush()
    let tv = Device(cloud)
    tv.sync.refresh()
    #expect(cloud.synchronizations == 0 && tv.names.isEmpty)
    tv.sync.start()
    #expect(cloud.synchronizations == 1 && tv.names == ["a": "Alpha"])
    phone.names["b"] = "Beta"
    phone.sync.flush()
    tv.sync.refresh()
    #expect(cloud.synchronizations == 2 && tv.names == ["a": "Alpha"])
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreServerChange, keys: ["sync.names"])
    #expect(tv.names == ["a": "Alpha", "b": "Beta"])
}

/// An initial sync carries the whole store, not just the keys the notification happened to name.
@Test @MainActor func anInitialSyncMergesEveryKindNotJustTheKeysItNames() {
    let cloud = MemoryCloud()
    let phone = Device(cloud, names: ["a": "Alpha"])
    phone.others = ["c": "Charlie"]
    phone.sync.flush()
    let tv = Device(cloud)
    tv.sync.receive(reason: NSUbiquitousKeyValueStoreInitialSyncChange, keys: ["sync.names"])
    #expect(tv.names == ["a": "Alpha"])
    #expect(tv.others == ["c": "Charlie"])
}

@Test func orderedListsMergeByPlaceWithTheNewerItemFirstOnATie() {
    let early = Date(timeIntervalSince1970: 10), late = Date(timeIntervalSince1970: 20)
    #expect(CloudSync.ranks(["x", "y", "x"]) == ["x": 0, "y": 1])
    let items = [CloudSyncItem(id: "b", value: 0, stamp: early), CloudSyncItem(id: "a", value: 1, stamp: early),
                 CloudSyncItem(id: "c", value: 0, stamp: late)]
    #expect(CloudSync.ordered(items) == ["c", "b", "a"])
}

@Test func ledgersRoundTripCompressed() throws {
    var ledger = CloudSyncLedger<[String]>()
    ledger.note(["a": Array(repeating: "same text", count: 200)], now: Date())
    let data = try #require(CloudSync.encode(ledger))
    #expect(data.count < 400)
    #expect(CloudSync.decode(CloudSyncLedger<[String]>.self, from: data) == ledger)
}

@Test @MainActor func adoptedFavoritesPutTheNewestChangeFirst() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    let song = { (id: String) in FavoriteItem.music(MusicTrack(platform: .qq, songID: id, title: id, artists: ["A"])) }
    favorites.toggle(song("1"))
    favorites.toggle(song("2"))
    let base = Date(timeIntervalSince1970: 100)
    favorites.adopt([CloudSyncItem(id: song("1").key, value: song("1"), stamp: base),
                     CloudSyncItem(id: song("3").key, value: song("3"), stamp: base.addingTimeInterval(5)),
                     CloudSyncItem(id: song("2").key, value: song("2"), stamp: base)])
    #expect(favorites.items.map(\.key) == [song("3").key, song("2").key, song("1").key])
}

@Test @MainActor func adoptedHistoryKeepsTheNewestEntriesAndDropsRemovedOnes() {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    let context = { (video: String) in
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "s", sourceName: "S",
                               videoID: video, videoName: video, episodeID: "1", episodeName: "1", episodeFlag: "line")
    }
    history.record(context("gone"), position: 10, duration: 100)
    let newer = PlaybackHistoryEntry(context: context("new"), position: 20, duration: 100, updatedAt: Date())
    let older = PlaybackHistoryEntry(context: context("old"), position: 30, duration: 100, updatedAt: Date().addingTimeInterval(-60))
    history.adopt([older, newer])
    #expect(history.entries.map(\.context.videoID) == ["new", "old"])
    #expect(PlaybackHistory(file: file).entries.count == 2)
}

/// Sync Now in Settings: what waits goes up at once, iCloud is asked twice (send, then fetch what it brought), and the
/// status says when it ran; it does nothing while sync is off.
@Test @MainActor func syncNowSendsWhatWaitsAndSaysWhen() async {
    let cloud = MemoryCloud()
    let phone = Device(cloud)
    phone.sync.start()
    #expect(phone.sync.activity.lastSync != nil)
    phone.names["a"] = "Alpha"
    phone.sync.changed("names")
    #expect(cloud.values["sync.names"].flatMap { CloudSync.decode(CloudSyncLedger<String>.self, from: $0) }?.values["a"] == nil)
    let before = cloud.synchronizations
    await phone.sync.syncNow(answerWait: .zero)
    #expect(cloud.synchronizations == before + 2)
    #expect(cloud.values["sync.names"].flatMap { CloudSync.decode(CloudSyncLedger<String>.self, from: $0) }?.values == ["a": "Alpha"])
    #expect(!phone.sync.activity.syncing && !phone.sync.activity.unavailable)

    cloud.acceptsSynchronization = false
    await phone.sync.syncNow(answerWait: .zero)
    #expect(phone.sync.activity.unavailable)
    cloud.acceptsSynchronization = true
    phone.sync.setEnabled(false)
    let off = cloud.synchronizations
    await phone.sync.syncNow(answerWait: .zero)
    #expect(cloud.synchronizations == off)
}

/// A kind may take what the others leave of iCloud's 1 MB, less headroom; once iCloud says it is full, nothing more
/// until Sync Now.
@Test @MainActor func roomIsWhatTheOtherKindsLeave() {
    let cloud = MemoryCloud()
    let phone = Device(cloud)
    cloud.values["sync.names"] = Data(count: 100_000)
    cloud.values["sync.files"] = Data(count: 300_000)
    let others = 100_000 + "sync.names".utf8.count
    #expect(phone.sync.room(for: "files") == CloudSync.storeLimit - CloudSync.headroom - others)
    #expect(phone.sync.usedBytes == others + 300_000 + "sync.files".utf8.count)
    phone.sync.receive(reason: NSUbiquitousKeyValueStoreQuotaViolationChange, keys: nil)
    #expect(phone.sync.activity.full && phone.sync.room(for: "files") == nil)
}

/// A kind registered with a larger limit (imported files) goes up past the usual 256 KB; others still stop there.
@Test @MainActor func aKindsOwnLimitLetsALargerLedgerGoUp() {
    let cloud = MemoryCloud()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sync = CloudSync(cloud: cloud, directory: directory, defaults: UserDefaults(suiteName: "cloudsync." + UUID().uuidString)!)
    // Random text barely compresses: about 300 KB in iCloud.
    let text = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    sync.register("small", current: { ["a": text] }, apply: { _ in })
    sync.register("large", limit: 512 * 1024, current: { ["a": text] }, apply: { _ in })
    sync.flush()
    #expect(cloud.values["sync.small"] == nil)
    #expect((cloud.values["sync.large"]?.count ?? 0) > CloudSync.valueLimit)
}
