import Foundation
import Observation

/// iCloud key-value storage, or a stand-in in tests. Without the iCloud entitlement (a sideloaded
/// build) the system store keeps values on this device only, so nothing breaks; it just doesn't sync.
@MainActor public protocol CloudValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
    /// Every key and value in the store, to tell how much of iCloud's room it takes.
    var dictionaryRepresentation: [String: Any] { get }
}

extension NSUbiquitousKeyValueStore: CloudValueStore {}

/// One synced item: its value, or nil once it was removed, and when that last changed on any device.
public struct CloudSyncRecord<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var value: Value?
    public var stamp: Date
    public init(value: Value?, stamp: Date) { self.value = value; self.stamp = stamp }
}

/// A live item after a merge, with when it last changed, for stores that order by it.
public struct CloudSyncItem<Value: Sendable>: Sendable {
    public let id: String
    public let value: Value
    public let stamp: Date
}

/// Every item a device knows, removed ones included, so a removal travels to other devices like an
/// addition does. Each item's newest change wins.
public struct CloudSyncLedger<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var records: [String: CloudSyncRecord<Value>] = [:]
    public init() {}

    /// Stamps changes when they are noticed, unless the value already records when it changed (playback history).
    /// That date must survive delayed uploads; otherwise an idle/offline device's old position can win on reconnect.
    /// `movedAt`, for a reading place, is when the place last moved: a value that moved since its last stamp takes that
    /// date, so the place read last wins even when it is noticed late; any other edit (a bookmark) is stamped when noticed.
    @discardableResult public mutating func note(_ current: [String: Value], now: Date, modifiedAt: ((Value) -> Date)? = nil,
                                                 movedAt: ((Value) -> Date)? = nil) -> Bool {
        var changed = false
        for (id, value) in current where records[id]?.value != value {
            let previous = records[id]?.stamp
            let stamp: Date
            if let modifiedAt {
                stamp = modifiedAt(value)
            } else if let movedAt {
                let moved = movedAt(value)
                stamp = previous.map { moved > $0 ? moved : Self.after($0, now) } ?? moved
            } else {
                stamp = Self.after(previous, now)
            }
            records[id] = CloudSyncRecord(value: value, stamp: stamp)
            changed = true
        }
        for (id, record) in records where record.value != nil && current[id] == nil {
            records[id] = CloudSyncRecord(value: nil, stamp: Self.after(record.stamp, now))
            changed = true
        }
        return changed
    }

    /// Drops live items absent from `current` without stamping them as removals, so items removed while
    /// iCloud sync was off do not wipe the cloud copy when sync is turned back on.
    @discardableResult mutating func forgetMissing(_ current: [String: Value]) -> Bool {
        var changed = false
        for (id, record) in records where record.value != nil && current[id] == nil {
            records.removeValue(forKey: id)
            changed = true
        }
        return changed
    }

    /// Older app versions stamped history at upload time. Read their values' own dates before comparing them;
    /// deletion dates have no value to recover and keep their original meaning.
    @discardableResult mutating func useModificationDates(_ modifiedAt: ((Value) -> Date)?) -> Bool {
        guard let modifiedAt else { return false }
        var changed = false
        for (id, record) in records {
            guard let value = record.value else { continue }
            let stamp = modifiedAt(value)
            if stamp != record.stamp { records[id]?.stamp = stamp; changed = true }
        }
        return changed
    }

    /// Takes each item's newer change from another device's ledger. True when a value changed here.
    @discardableResult public mutating func merge(_ other: Self) -> Bool {
        var changed = false
        for (id, theirs) in other.records {
            if let mine = records[id] {
                if mine.stamp > theirs.stamp { continue }
                // Two devices that stamped different values alike would each keep their own and send it back forever;
                // both pick the same one instead.
                if mine.stamp == theirs.stamp, mine.value == theirs.value || !Self.precedes(mine.value, theirs.value) { continue }
            }
            if records[id]?.value != theirs.value { changed = true }
            records[id] = theirs
        }
        return changed
    }

    /// An order every device agrees on, for values stamped alike: by their JSON.
    private static func precedes(_ a: Value?, _ b: Value?) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let x = try? encoder.encode(a), let y = try? encoder.encode(b) else { return false }
        return x.lexicographicallyPrecedes(y)
    }

    /// Forgets removals older than `date`; every device has long since seen them.
    public mutating func prune(before date: Date) {
        records = records.filter { $0.value.value != nil || $0.value.stamp >= date }
    }

    fileprivate mutating func exclude(_ ids: Set<String>) {
        for id in ids { records.removeValue(forKey: id) }
    }

    public var live: [CloudSyncItem<Value>] {
        records.compactMap { id, record in record.value.map { CloudSyncItem(id: id, value: $0, stamp: record.stamp) } }
    }

    public var values: [String: Value] { records.compactMapValues(\.value) }

    private static func after(_ previous: Date?, _ now: Date) -> Date {
        guard let previous, previous >= now else { return now }
        return previous.addingTimeInterval(0.001)
    }
}

@MainActor private protocol CloudSyncChannel: AnyObject {
    var content: CloudSync.Content? { get }
    var delay: Duration { get }
    func flush(_ cloud: any CloudValueStore, now: Date) -> CloudSync.ChannelIssue?
    /// iCloud's account changed: what this device holds is the other account's, so the next flush takes the
    /// cloud's copy as this account's whole truth instead of merging the two.
    func adoptAccount()
    /// Sync was turned back on: local items missing since it was turned off must not become cloud deletions.
    func rejoin()
}

/// One kind of data (favorites, history, …): what it holds on this device, how to take what other
/// devices changed, and the ledger that tells the two apart. The ledger is kept in a file, since
/// tvOS aborts apps whose defaults grow large.
@MainActor private final class SyncChannel<Value: Codable & Equatable & Sendable>: CloudSyncChannel {
    let key: String
    let content: CloudSync.Content?
    let file: URL
    let delay: Duration
    /// The most compressed bytes this kind's ledger may take in iCloud.
    let limit: Int
    let modifiedAt: ((Value) -> Date)?
    let movedAt: ((Value) -> Date)?
    let excludedIDs: Set<String>
    var localOnly: (@MainActor () -> (Value) -> Bool)?
    let current: @MainActor () -> [String: Value]
    let apply: @MainActor ([CloudSyncItem<Value>], Date) -> Void
    var ledger: CloudSyncLedger<Value>
    /// Set by `adoptAccount()`: the ledger now describes another account's past, so the next flush starts from
    /// the new account's copy.
    var adoptingAccount = false
    /// Set by `rejoin()`: the next flush restores cloud items absent locally instead of stamping them removed.
    var rejoining = false

    init(key: String, content: CloudSync.Content?, file: URL, delay: Duration, limit: Int, modifiedAt: ((Value) -> Date)?, movedAt: ((Value) -> Date)?,
         excludedIDs: Set<String>, current: @escaping @MainActor () -> [String: Value],
         apply: @escaping @MainActor ([CloudSyncItem<Value>], Date) -> Void) {
        self.limit = limit
        self.content = content
        self.key = key; self.file = file; self.delay = delay; self.current = current; self.apply = apply
        self.modifiedAt = modifiedAt; self.movedAt = movedAt
        self.excludedIDs = excludedIDs
        ledger = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(CloudSyncLedger<Value>.self, from: $0) } ?? CloudSyncLedger()
        ledger.exclude(excludedIDs)
    }

    private var localValues: [String: Value] {
        var values = current()
        for id in excludedIDs { values.removeValue(forKey: id) }
        return values
    }

    // Leave an opted-out record untouched in the shared ledger. In particular, hiding a local
    // value must neither send a deletion nor overwrite another device's copy during an unrelated edit.
    private func partition(_ remote: CloudSyncLedger<Value>) -> (shared: [String: Value], kept: [String: Value], hidden: Set<String>) {
        var shared = localValues
        guard let blocked = localOnly?() else { return (shared, [:], []) }
        var kept = shared.filter { blocked($0.value) }
        var hidden = Set(kept.keys)
        for (id, record) in remote.records where record.value.map(blocked) == true { hidden.insert(id) }
        for (id, record) in ledger.records where shared[id] == nil && record.value.map(blocked) == true { hidden.insert(id) }
        for id in hidden { kept[id] = shared.removeValue(forKey: id) }
        return (shared, kept, hidden)
    }

    private func applyMerge(keeping kept: [String: Value], now: Date) {
        apply(ledger.live + kept.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: modifiedAt?($0.value) ?? .distantPast) }, now)
    }

    func flush(_ cloud: any CloudValueStore, now: Date) -> CloudSync.ChannelIssue? {
        let cutoff = now.addingTimeInterval(-CloudSync.removalLifetime)
        if adoptingAccount {
            // Nothing goes up until the new account's own copy has been read: one this build cannot read is
            // left alone and tried again, never replaced with what the old account left here (#2347).
            return adopt(cloud, cutoff: cutoff, now: now)
        }
        var remote = CloudSyncLedger<Value>()
        if let data = cloud.data(forKey: key) {
            // A copy this build cannot read is left alone rather than treated as empty and overwritten.
            guard let decoded = CloudSync.decode(CloudSyncLedger<Value>.self, from: data) else { return .invalidData }
            remote = decoded
        }
        remote.exclude(excludedIDs)
        let (local, kept, hidden) = partition(remote)
        let isolated = hidden.contains { ledger.records[$0] != nil }
        ledger.exclude(hidden)
        var preserved: [String: CloudSyncRecord<Value>] = [:]
        for id in hidden { preserved[id] = remote.records.removeValue(forKey: id) }
        let forgot = rejoining && ledger.forgetMissing(local)
        rejoining = false
        let restamped = ledger.useModificationDates(modifiedAt)
        let noted = ledger.note(local, now: now, modifiedAt: modifiedAt, movedAt: movedAt)
        remote.useModificationDates(modifiedAt)
        remote.prune(before: cutoff)
        let incoming = ledger.merge(remote)
        ledger.prune(before: cutoff)
        if isolated || forgot || restamped || noted || incoming { save() }
        if incoming { applyMerge(keeping: kept, now: now) }
        return ledger == remote ? nil : push(cloud, preserving: preserved)
    }

    func adoptAccount() { adoptingAccount = true }
    func rejoin() { rejoining = true }

    /// Another iCloud account: its items are the ones to show, and this device's items for the old account must
    /// not travel into it. An unreadable copy leaves adoption pending for the next flush.
    private func adopt(_ cloud: any CloudValueStore, cutoff: Date, now: Date) -> CloudSync.ChannelIssue? {
        // A copy this build cannot read is left alone rather than overwritten with the old account's items.
        guard let data = cloud.data(forKey: key) else {
            // A key the new account has never had starts from what the device holds, so switching to an
            // account that has never synced keeps the subscriptions, favorites and history instead of
            // emptying them.
            let hadRecords = !ledger.records.isEmpty
            ledger = CloudSyncLedger()
            let noted = ledger.note(partition(ledger).shared, now: now, modifiedAt: modifiedAt, movedAt: movedAt)
            if hadRecords || noted { save() }
            adoptingAccount = false; rejoining = false
            return noted ? push(cloud) : nil
        }
        guard var remote = CloudSync.decode(CloudSyncLedger<Value>.self, from: data) else { return .invalidData }
        remote.exclude(excludedIDs)
        remote.useModificationDates(modifiedAt)
        remote.prune(before: cutoff)
        let (_, kept, hidden) = partition(remote)
        remote.exclude(hidden)
        ledger = remote
        save()
        applyMerge(keeping: kept, now: now)
        adoptingAccount = false; rejoining = false
        return nil
    }

    private func push(_ cloud: any CloudValueStore, preserving records: [String: CloudSyncRecord<Value>] = [:]) -> CloudSync.ChannelIssue? {
        var outgoing = ledger
        if !records.isEmpty { outgoing.records.merge(records) { _, original in original } }
        guard let data = CloudSync.encode(outgoing) else { return .invalidData }
        guard data.count <= limit else {
            Diagnostics.shared.record(.warning, "icloud", "\(key) is \(data.count) bytes, over the \(limit) byte limit; not synced")
            return .valueLimit
        }
        cloud.set(data, forKey: key)
        return nil
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(ledger).write(to: file, options: .atomic)
        } catch {
            Diagnostics.shared.failure("icloud", "save \(key)", error)
        }
    }
}

/// Keeps favorites, Continue Watching, subscriptions and source choices — and the music, comic, book and live sources
/// people add, with the comic and book shelves (SourceSync.swift) — the same on every device signed in to the same
/// iCloud account, Yingxia Beta and Pro included (one key-value store for every app), through iCloud key-value storage
/// (1 MB in all, which works on Apple TV too). Stores report changes with `changed(_:)`; a pause gathers a burst of them
/// into one write.
@MainActor @Observable public final class CloudSync {
    public enum Status: Equatable, Sendable {
        case off, paused, noContent, starting, enabled, unavailable, quotaWarning, valueLimit, invalidData
    }

    public enum Content: String, CaseIterable, Hashable, Sendable {
        case history, favorites, following, subscriptions, sourceChoices, music, reading, mediaServers, preferences

        /// Device preferences only. Never include these in a cloud channel.
        public var enabledKey: String { "iCloudSync.content." + rawValue }
    }

    fileprivate enum ChannelIssue: Equatable { case valueLimit, invalidData }

    nonisolated public static let enabledKey = "iCloudSync.enabled"
    /// iCloud allows 1 MB per app; every kind together has to fit.
    nonisolated public static let valueLimit = 256 * 1024
    /// iCloud key-value storage's whole room for the app, keys included.
    nonisolated public static let storeLimit = 1024 * 1024
    /// Kept free when one kind takes what the others leave (`room(for:)`), so they can grow between its writes.
    nonisolated static let headroom = 128 * 1024
    nonisolated static let removalLifetime: TimeInterval = 90 * 24 * 3600

    private let cloud: any CloudValueStore
    /// What Settings shows about syncing: when, whether it is running now, and what iCloud refused.
    public let activity = CloudSyncStatus()
    private let directory: URL
    private let defaults: UserDefaults
    @ObservationIgnored private var channels: [String: any CloudSyncChannel] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    /// `start()` ran: the saved subscriptions are loaded and the notifications are heard.
    @ObservationIgnored private var started = false
    private var requestAccepted: Bool? {
        didSet { activity.unavailable = requestAccepted == false }
    }
    private var quotaWarning = false { didSet { activity.full = quotaWarning } }
    private var channelIssues: [String: ChannelIssue] = [:]

    /// When this app session last processed an update delivered by the system's iCloud store.
    public private(set) var lastCloudUpdate: Date?
    /// When a category's incoming data was last applied on this device during this app session.
    public private(set) var lastMerge: [Content: Date] = [:]

    public var status: Status {
        if isSuspended { return .paused }
        if !isEnabled { return .off }
        if enabledContent.isEmpty && channels.values.allSatisfy({ $0.content != nil }) { return .noContent }
        if requestAccepted == false { return .unavailable }
        if quotaWarning { return .quotaWarning }
        if channelIssues.values.contains(.valueLimit) { return .valueLimit }
        if channelIssues.values.contains(.invalidData) { return .invalidData }
        return requestAccepted == nil ? .starting : .enabled
    }

    public init(cloud: any CloudValueStore = NSUbiquitousKeyValueStore.default, directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.cloud = cloud; self.defaults = defaults
        self.directory = directory ?? AppLibraryStorage.libraryDirectory.appending(path: "icloud-sync")
    }

    /// On unless the viewer turned it off in Settings.
    public var isEnabled: Bool {
        access(keyPath: \.isEnabled)
        return defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// The device's selection survives turning off the master switch.
    public var enabledContent: Set<Content> {
        access(keyPath: \.enabledContent)
        return Set(Content.allCases.filter { isEnabled(for: $0) })
    }

    public func isEnabled(for content: Content) -> Bool {
        defaults.object(forKey: content.enabledKey) as? Bool ?? true
    }

    private func allows(_ channel: any CloudSyncChannel) -> Bool {
        channel.content.map { isEnabled(for: $0) } ?? true
    }

    /// Stop both directions without writing a deletion. On rejoin, restore items removed
    /// while disconnected, just like the master switch, without flushing unrelated edits.
    public func setEnabled(_ enabled: Bool, for content: Content) {
        guard enabled != isEnabled(for: content) else { return }
        withMutation(keyPath: \.enabledContent) { defaults.set(enabled, forKey: content.enabledKey) }
        let keys = Set(order.filter { channels[$0]?.content == content })
        if enabled {
            for key in keys { channels[key]?.rejoin() }
            if started, isEnabled, !isSuspended {
                refresh()
                flush(keys)
            }
        } else {
            for key in keys {
                pending.removeValue(forKey: key)?.cancel()
                channelIssues[key] = nil
            }
        }
    }

    /// Set while a profile other than the main one is open (#1456): only the main profile's library syncs, so nothing
    /// goes up or comes down meanwhile. Cleared, whatever changed on either side merges, as when sync is turned back on.
    public var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended { cancelPending() } else if started, isEnabled { refresh(); flush() }
        }
    }

    /// `current` is what this device holds now, by id; `apply` replaces it with the merged result.
    /// `delay` batches changes before upload. `modifiedAt`, when supplied, orders values by their actual change
    /// date instead of upload time; it also reads that date from older versions' ledger records. `movedAt` orders a
    /// reading place by when it moved and its other edits by when they were noticed (see `CloudSyncLedger.note`).
    /// `excluding` retires item IDs from an existing channel without turning their old ledger entries into removals.
    public func register<Value: Codable & Equatable & Sendable>(_ key: String, content: Content? = nil, delay: Duration = .seconds(3), limit: Int = CloudSync.valueLimit,
                                                                modifiedAt: ((Value) -> Date)? = nil,
                                                                movedAt: ((Value) -> Date)? = nil,
                                                                excluding excludedIDs: Set<String> = [],
                                                                localOnly: (@MainActor () -> (Value) -> Bool)? = nil,
                                                                current: @escaping @MainActor () -> [String: Value],
                                                                apply: @escaping @MainActor ([CloudSyncItem<Value>]) -> Void) {
        let cloudKey = "sync." + key
        if channels[cloudKey] == nil { order.append(cloudKey) }
        let channel = SyncChannel(key: cloudKey, content: content, file: directory.appending(path: key + ".json"), delay: delay, limit: limit, modifiedAt: modifiedAt,
                                         movedAt: movedAt, excludedIDs: excludedIDs, current: current) { [weak self] items, now in
            apply(items)
            if let content { self?.lastMerge[content] = now }
        }
        channel.localOnly = localOnly
        channels[cloudKey] = channel
    }

    /// Listens for other devices' changes and merges everything once.
    public func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                              object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                MainActor.assumeIsolated { self?.receive(reason: reason, keys: keys) }
            }
        }
        started = true
        guard isEnabled, !isSuspended else { return }
        refresh()
        flush()
    }

    /// Sync Now in Settings: sends what is waiting, asks iCloud for what changed on other devices and merges every kind.
    /// iCloud trades in the background and what it brings arrives as a notification that `receive` merges, so the
    /// spinner stays a moment for that answer before iCloud is asked again.
    public func syncNow(answerWait: Duration = .seconds(1)) async {
        guard started, isEnabled, !isSuspended, !activity.syncing, status != .noContent else { return }
        activity.syncing = true
        defer { activity.syncing = false }
        quotaWarning = false
        cancelPending()
        refresh()
        flush()
        try? await Task.sleep(for: answerWait)
        guard isEnabled, !isSuspended else { return }
        refresh()
        activity.lastSync = Date()
    }

    /// The bytes iCloud holds for the app now, keys included.
    public var usedBytes: Int {
        cloud.dictionaryRepresentation.reduce(0) { $0 + Self.size(key: $1.key, value: $1.value) }
    }

    /// What iCloud's room leaves for `key` once every other value is in, less headroom for them to grow; nil once iCloud
    /// said the store is full, so the kind takes only its fixed share until Sync Now.
    public func room(for key: String) -> Int? {
        guard !activity.full else { return nil }
        let key = "sync." + key
        let others = cloud.dictionaryRepresentation.reduce(0) { $1.key == key ? $0 : $0 + Self.size(key: $1.key, value: $1.value) }
        return Self.storeLimit - Self.headroom - others
    }

    nonisolated private static func size(key: String, value: Any) -> Int {
        let bytes = switch value {
        case let data as Data: data.count
        case let text as String: text.utf8.count
        default: 16
        }
        return key.utf8.count + bytes
    }

    /// The app is back in front: asks iCloud for what changed while it was away, as Apple advises. What that
    /// brings arrives as a notification that `receive` merges, an account change included — a viewer switch on
    /// an Apple TV, whose sessions run for days (#584) — so nothing is merged here, and coming back costs no
    /// merge of every kind on the main thread. Before `start()` it does nothing: the first merge waits for the
    /// saved subscriptions to load.
    public func refresh() {
        guard started, isEnabled, !isSuspended else { return }
        requestAccepted = cloud.synchronize()
        activity.lastRequest = Date()
    }

    /// Something changed on this device; it goes up after its kind's pause.
    public func changed(_ key: String) {
        let key = "sync." + key
        guard isEnabled, !isSuspended, pending[key] == nil, let channel = channels[key], allows(channel) else { return }
        let delay = channel.delay
        pending[key] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pending[key] = nil
            self.flush([key])
        }
    }

    /// Sends what is waiting now, as the app goes to the background.
    public func flushPending() {
        let keys = Set(pending.keys)
        cancelPending()
        if !keys.isEmpty { flush(keys) }
    }

    private func cancelPending() {
        for task in pending.values { task.cancel() }
        pending = [:]
    }

    /// Merges the given cloud keys (every kind when nil) both ways.
    @discardableResult func flush(_ keys: Set<String>? = nil, now: Date = Date()) -> Bool {
        guard isEnabled, !isSuspended else { return false }
        var processed = false
        for key in order where keys?.contains(key) ?? true {
            guard let channel = channels[key], allows(channel) else { continue }
            let issue = channel.flush(cloud, now: now)
            if channelIssues[key] != issue { channelIssues[key] = issue }
            if issue == nil { processed = true }
        }
        if processed { activity.lastSync = now }
        return processed
    }

    /// Turned back on: additions and edits from either side merge, and items removed locally while sync
    /// was off are restored from iCloud instead of deleting the cloud copy. Turned off: nothing more is sent.
    public func setEnabled(_ enabled: Bool) {
        withMutation(keyPath: \.isEnabled) { defaults.set(enabled, forKey: Self.enabledKey) }
        if enabled {
            for channel in channels.values { channel.rejoin() }
            start()
        } else {
            cancelPending()
        }
    }

    func receive(reason: Int?, keys: [String]?, now: Date = Date()) {
        switch reason {
        case NSUbiquitousKeyValueStoreAccountChange:
            // Another iCloud account: its copy is the one to show, and nothing here counts as its past.
            activity.lastRequest = nil
            lastCloudUpdate = nil
            lastMerge.removeAll()
            quotaWarning = false
            channelIssues.removeAll()
            for channel in channels.values { channel.adoptAccount() }
            flush(now: now)
        case NSUbiquitousKeyValueStoreQuotaViolationChange:
            quotaWarning = true
            Diagnostics.shared.record(.warning, "icloud", "iCloud key-value storage is over its quota")
        case NSUbiquitousKeyValueStoreInitialSyncChange, NSUbiquitousKeyValueStoreServerChange:
            // The initial sync brings a whole account's store, so it is not limited to the keys it named.
            if flush(reason == NSUbiquitousKeyValueStoreInitialSyncChange ? nil : keys.map(Set.init), now: now) {
                requestAccepted = true
                lastCloudUpdate = now
                activity.lastSync = now
            }
        default:
            flush(keys.map(Set.init), now: now)
        }
    }

    /// An ordered list as each item's place, so two devices' additions merge instead of one list replacing the other.
    nonisolated public static func ranks(_ keys: [String]) -> [String: Int] {
        Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    }

    /// The list back from places; two items given the same place on different devices put the newer one first.
    nonisolated public static func ordered(_ items: [CloudSyncItem<Int>]) -> [String] {
        items.sorted { ($0.value, $1.stamp, $0.id) < ($1.value, $0.stamp, $1.id) }.map(\.id)
    }

    nonisolated static func encode<Value>(_ ledger: CloudSyncLedger<Value>) -> Data? {
        guard let json = try? JSONEncoder().encode(ledger) else { return nil }
        return try? (json as NSData).compressed(using: .lzfse) as Data
    }

    nonisolated static func decode<Value>(_ type: CloudSyncLedger<Value>.Type, from data: Data) -> CloudSyncLedger<Value>? {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode(type, from: json)
    }
}

/// What Settings shows about iCloud sync. Kept apart from `CloudSync` so only its few values are observed.
@MainActor @Observable public final class CloudSyncStatus {
    /// A request can fail or bring no changes. Only lastCloudUpdate tracks a delivered update.
    public internal(set) var lastRequest: Date?
    /// Last local processing pass, including passes that found nothing to send.
    public internal(set) var lastSync: Date?
    /// Sync Now is running.
    public internal(set) var syncing = false
    /// iCloud refused to sync: no iCloud account on the device, or a build without iCloud.
    public internal(set) var unavailable = false
    /// iCloud said the app's 1 MB is full.
    public internal(set) var full = false
    nonisolated init() {}
}

extension CloudSync {
    public func registerViewingActivity(history: PlaybackHistory, favorites: Favorites, shows: FollowedShows,
                                        titles: FollowedTitles, policy: @escaping @MainActor () -> ViewingSyncPolicy) {
        register("favorites", content: .favorites, localOnly: { policy().keepsLocal },
                 current: { favorites.syncValues }, apply: { favorites.adopt($0) })
        register("followedShows", content: .following, localOnly: {
            let rules = policy()
            return { rules.keepsLocal($0.viewingSource) }
        }, current: { shows.syncValues }, apply: { shows.adopt($0) })
        register("followedTitles", content: .following, localOnly: {
            let rules = policy()
            return { rules.keepsLocal($0.viewingSource) }
        }, current: { titles.syncValues }, apply: { titles.adopt($0) })
        register("history", content: .history, delay: .seconds(30), modifiedAt: { $0.updatedAt }, localOnly: {
            let rules = policy()
            return { rules.keepsLocal($0.context) }
        }, current: { Dictionary(history.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) },
        apply: { history.adopt($0.map(\.value)) })
    }

    public func viewingPolicyChanged() {
        for key in ["history", "favorites", "followedShows", "followedTitles"] { changed(key) }
    }
}
