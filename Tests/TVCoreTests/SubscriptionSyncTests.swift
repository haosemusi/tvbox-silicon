import Foundation
import Testing
@testable import TVCore

private func entry(_ host: String, local: Bool = false) -> SubscriptionEntry {
    SubscriptionEntry(address: "https://\(host).example/sub.json", name: host, syncsWithICloud: !local)
}

@Test func entriesSavedBeforeTheSettingStillSync() throws {
    let old = Data(#"{"address":"https://one.example/sub.json","name":"One","enabled":true}"#.utf8)
    let decoded = try JSONDecoder().decode(SubscriptionEntry.self, from: old)
    #expect(decoded.syncsWithICloud)

    let local = SubscriptionEntry(address: "https://two.example/sub.json", syncsWithICloud: false)
    let roundTrip = try JSONDecoder().decode(SubscriptionEntry.self, from: JSONEncoder().encode(local))
    #expect(!roundTrip.syncsWithICloud)
}

@Test func localOnlyEntriesKeepTheirSlotsWhileCloudEntriesReorder() {
    let one = entry("one"), two = entry("two", local: true), three = entry("three"), four = entry("four", local: true)
    // The cloud removed "two", reordered the synced ones, and added "five".
    let merged = SubscriptionEntry.merging(local: [one, two, three, four],
                                           cloud: [entry("three"), entry("one"), entry("five")])
    #expect(merged.map(\.name) == ["three", "two", "one", "four", "five"])
    #expect(merged.filter { !$0.syncsWithICloud }.map(\.name) == ["two", "four"])
}

@Test func aStaleCloudCopyDoesNotOverrideALocalOnlyEntry() {
    let local = entry("one", local: true)
    let merged = SubscriptionEntry.merging(local: [local], cloud: [entry("one")])
    #expect(merged == [local])
}

@Test func aSyncedEntryRemovedInTheCloudGoesAway() {
    let local = entry("one", local: true)
    let merged = SubscriptionEntry.merging(local: [entry("two"), local, entry("three")], cloud: [entry("three")])
    #expect(merged.map(\.name) == ["three", "one"])
}

@MainActor private final class SubscriptionCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    @discardableResult func synchronize() -> Bool { true }
}

/// One device keeping subscriptions the way Store does: local-only entries leave the channel, and cloud entries
/// merge around them.
@MainActor private final class SubscriptionSyncDevice {
    var entries: [SubscriptionEntry]
    let suite = "subscription-sync." + UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sync: CloudSync

    init(_ cloud: SubscriptionCloud, entries: [SubscriptionEntry]) {
        self.entries = entries
        sync = CloudSync(cloud: cloud, directory: directory, defaults: UserDefaults(suiteName: suite)!)
        sync.register("subscriptions", content: .subscriptions, current: { [unowned self] in
            var values: [String: SubscriptionEntry] = [:]
            for entry in self.entries where entry.syncsWithICloud {
                values[entry.address] = entry.cloudEntry
            }
            return values
        }, apply: { [unowned self] items in
            let cloud = items.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.value)
            self.entries = SubscriptionEntry.merging(local: self.entries, cloud: cloud)
        })
    }

    func clean() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@Test @MainActor func aSubscriptionKeptOffICloudStaysHereAndLeavesTheCloud() {
    let cloud = SubscriptionCloud(), start = Date(timeIntervalSince1970: 5_000_000)
    let phone = SubscriptionSyncDevice(cloud, entries: [entry("one"), entry("two")])
    let mac = SubscriptionSyncDevice(cloud, entries: [])
    defer { phone.clean(); mac.clean() }

    phone.sync.flush(now: start)
    mac.sync.flush(now: start.addingTimeInterval(1))
    #expect(mac.entries.map(\.name).sorted() == ["one", "two"])

    phone.entries[1].syncsWithICloud = false
    phone.sync.flush(now: start.addingTimeInterval(2))
    mac.sync.flush(now: start.addingTimeInterval(3))
    #expect(mac.entries.map(\.name) == ["one"])
    #expect(phone.entries.map(\.name) == ["one", "two"])

    phone.entries[1].syncsWithICloud = true
    phone.sync.flush(now: start.addingTimeInterval(4))
    mac.sync.flush(now: start.addingTimeInterval(5))
    #expect(mac.entries.map(\.name).sorted() == ["one", "two"])
}

@Test @MainActor func singleSiteSyncKeepsLocalSiteAndFiltersOtherDevice() throws {
    let cloud = SubscriptionCloud(), start = Date(timeIntervalSince1970: 6_000_000)
    let phone = SubscriptionSyncDevice(cloud, entries: [entry("one")])
    let mac = SubscriptionSyncDevice(cloud, entries: [])
    defer { phone.clean(); mac.clean() }
    let data = Data(#"{"sites":[{"key":"private","name":"A","type":1,"api":"./a"},{"key":"public","name":"B","type":1,"api":"./b"}]}"#.utf8)
    let document = try Subscription.parse(data, origin: URL(string: phone.entries[0].address)!)
    phone.entries[0].setSiteSync("private", enabled: false)
    phone.sync.flush(now: start)
    mac.sync.flush(now: start.addingTimeInterval(1))
    let received = try #require(mac.entries.first)
    #expect(!received.keepsLocalSites)
    #expect(received.visibleDocument(document).sites.map(\.key) == ["public"])
    let local = try JSONDecoder().decode(SubscriptionEntry.self, from: JSONEncoder().encode(phone.entries[0]))
    #expect(local.visibleDocument(document).sites.count == 2)
    #expect(!local.syncsSite("private"))
    #expect(local.syncsSite("public"))
    #expect(!String(decoding: try JSONEncoder().encode(local.cloudEntry), as: UTF8.self).contains("private"))
    phone.entries[0].setSiteSync("private", enabled: true)
    phone.sync.flush(now: start.addingTimeInterval(2))
    mac.sync.flush(now: start.addingTimeInterval(3))
    #expect(mac.entries.first?.visibleDocument(document).sites.count == 2)
}

@Test @MainActor func singleSiteSyncExcludesPrivateScriptAndKeepsOriginalFile() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appending(path: UUID().uuidString + ".js")
    let config = folder.appending(path: UUID().uuidString + ".json")
    try Data("export default {}".utf8).write(to: script)
    let text = #"{"sites":[{"key":"private","api":"./\#(script.lastPathComponent)"},{"key":"public","api":"./b"}]}"#
    try Data(text.utf8).write(to: config)
    let addresses = try [config, script].map { try ImportedFiles.add($0).absoluteString }
    defer { addresses.forEach(ImportedFiles.remove) }
    var item = SubscriptionEntry(address: addresses[0])
    item.setSiteSync("private", enabled: false)
    let files = ImportedFiles.syncedTexts(for: [item.address], excludedSites: [item.address: try #require(item.excludedSiteIDs)])
    let synced = try #require(files[config.lastPathComponent])
    #expect(!synced.contains("private"))
    #expect(synced.contains("public"))
    #expect(files[script.lastPathComponent] == nil)
    #expect(ImportedFiles.syncedTexts(for: [item.address])[config.lastPathComponent] == text)
}

@MainActor private final class ViewingDevice {
    let device: SubscriptionSyncDevice
    let history: PlaybackHistory
    let favorites: Favorites
    let shows: FollowedShows
    let titles: FollowedTitles

    init(_ cloud: SubscriptionCloud) {
        let device = SubscriptionSyncDevice(cloud, entries: [entry("one"), entry("two")])
        self.device = device
        let defaults = UserDefaults(suiteName: device.suite)!
        history = PlaybackHistory(file: device.directory.appending(path: "playback.json"), defaults: defaults)
        favorites = Favorites(defaults: defaults)
        shows = FollowedShows(defaults: defaults)
        titles = FollowedTitles(defaults: defaults)
        device.sync.registerViewingActivity(history: history, favorites: favorites, shows: shows, titles: titles) { [unowned device] in
            ViewingSyncPolicy(device.entries)
        }
    }
}

private func viewingContext(_ host: String, _ key: String) -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: entry(host).address)!, sourceKey: key, sourceName: key, videoID: "1",
                           videoName: "Film", episodeID: "1", episodeName: "1", episodeFlag: "line")
}

@Test @MainActor func viewingActivityRespectsSiteThenSubscriptionAndRejoins() {
    let cloud = SubscriptionCloud(), phone = ViewingDevice(cloud), tv = ViewingDevice(cloud)
    defer { phone.device.clean(); tv.device.clean() }
    let a = viewingContext("one", "same"), b = viewingContext("one", "other"), c = viewingContext("two", "same")
    let source = ViewingSource(origin: a.origin, sourceKey: a.sourceKey)
    let video = FavoriteVideo(origin: a.origin, sourceKey: a.sourceKey, sourceName: "A", videoID: "1", videoName: "Film",
                              poster: nil, posterHeaders: [:], year: nil)
    let show = TMDBCatalog.Item(id: 1, mediaType: .tv, name: "Series", originalName: "", year: nil, overview: "",
                                poster: nil, backdrop: nil, rating: nil, genreIDs: [])
    let movie = TMDBCatalog.Item(id: 2, mediaType: .movie, name: "Film", originalName: "", year: nil, overview: "",
                                 poster: nil, backdrop: nil, rating: nil, genreIDs: [])
    phone.device.entries[0].setSiteSync(a.sourceKey, enabled: false)
    for context in [a, b, c] { phone.history.record(context, position: 12, duration: 100) }
    phone.favorites.toggle(.video(video))
    phone.favorites.toggle(.episode(FavoriteEpisode(video: video, episodeFlag: "line", episodeName: "1", episodeID: "1")))
    phone.shows.toggle(show, source: source)
    phone.titles.toggle(movie, source: source)
    phone.device.sync.flush()
    tv.device.sync.flush()
    #expect(Set(tv.history.entries.map(\.id)) == [b.id, c.id])
    #expect(tv.favorites.items.isEmpty && tv.shows.shows.isEmpty && tv.titles.titles.isEmpty)

    phone.device.entries[0].setSiteSync(a.sourceKey, enabled: true)
    phone.device.entries[0].syncsWithICloud = false
    phone.history.record(b, position: 23, duration: 100)
    tv.history.record(c, position: 36, duration: 100)
    tv.device.sync.flush()
    phone.device.sync.flush()
    tv.device.sync.flush()
    #expect(phone.history.entries.first { $0.id == a.id }?.position == 12)
    #expect(phone.history.entries.first { $0.id == c.id }?.position == 36)
    #expect(tv.history.entries.first { $0.id == b.id }?.position == 12)
    #expect(tv.favorites.items.isEmpty && tv.shows.shows.isEmpty && tv.titles.titles.isEmpty)

    phone.device.entries[0].syncsWithICloud = true
    phone.device.sync.viewingPolicyChanged()
    phone.device.sync.flushPending()
    tv.device.sync.flush()
    #expect(tv.history.entries.first { $0.id == b.id }?.position == 23)
    #expect(tv.history.entries.first { $0.id == a.id }?.position == 12)
    #expect(tv.favorites.items.count == 2)
    #expect(tv.shows.contains(1) && tv.titles.contains(2))
}

@Test @MainActor func viewingActivityIgnoresRemoteUpdatesWhilePrivate() {
    let cloud = SubscriptionCloud(), phone = ViewingDevice(cloud), tv = ViewingDevice(cloud)
    defer { phone.device.clean(); tv.device.clean() }
    let a = viewingContext("one", "private"), b = viewingContext("two", "public")
    phone.history.record(a, position: 10, duration: 100)
    phone.device.sync.flush()
    tv.device.sync.flush()
    phone.device.entries[0].syncsWithICloud = false
    phone.history.record(a, position: 20, duration: 100)
    tv.history.record(a, position: 50, duration: 100)
    tv.history.record(b, position: 60, duration: 100)
    tv.device.sync.flush()
    phone.device.sync.flush()
    #expect(phone.history.entries.first { $0.id == a.id }?.position == 20)
    phone.history.record(b, position: 70, duration: 100)
    phone.device.sync.flush()
    tv.device.sync.flush()
    #expect(tv.history.entries.first { $0.id == a.id }?.position == 50)
    #expect(tv.history.entries.first { $0.id == b.id }?.position == 70)
}

@Test @MainActor func viewingActivityKeepsPrivateRecordsAcrossAccountChanges() {
    let cloud = SubscriptionCloud(), phone = ViewingDevice(cloud), tv = ViewingDevice(cloud)
    defer { phone.device.clean(); tv.device.clean() }
    let a = viewingContext("one", "private"), b = viewingContext("two", "other")
    phone.device.entries[0].syncsWithICloud = false
    phone.history.record(a, position: 20, duration: 100)
    tv.history.record(a, position: 50, duration: 100)
    tv.history.record(b, position: 60, duration: 100)
    tv.device.sync.flush()
    phone.device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    #expect(phone.history.entries.first { $0.id == a.id }?.position == 20)
    #expect(phone.history.entries.first { $0.id == b.id }?.position == 60)
    cloud.values.removeAll()
    phone.device.sync.receive(reason: NSUbiquitousKeyValueStoreAccountChange, keys: nil)
    let uploaded = cloud.values["sync.history"].flatMap { CloudSync.decode(CloudSyncLedger<PlaybackHistoryEntry>.self, from: $0) }
    #expect(uploaded?.records[a.id] == nil)
    #expect(uploaded?.values[b.id]?.position == 60)
}

@Test func viewingActivityMatchesRedirectsAndLeavesUnscopedTitlesAlone() {
    var subscription = entry("one")
    subscription.setSiteSync("private", enabled: false)
    let redirect = URL(string: "https://cdn.example/config.json")!
    let policy = ViewingSyncPolicy([subscription]) { _ in redirect }
    #expect(policy.keepsLocal(ViewingSource(origin: redirect, sourceKey: "private")))
    #expect(!policy.keepsLocal(ViewingSource(origin: redirect, sourceKey: "another")))
    #expect(!policy.keepsLocal(nil))
}
