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
                var synced = entry
                synced.syncsWithICloud = true
                values[entry.address] = synced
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
