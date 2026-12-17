import Foundation

/// Files added as subscriptions, carried to the viewer's other devices with the subscription list (#1235). Apple TV has
/// no Files app, so a playlist or spider added from a file on an iPhone is the only way such a file reaches it.
/// iCloud key-value storage holds 1 MB for everything the app syncs, so only text files go, compressed, first come
/// first served up to `syncBudget(room:)`; a larger one stays on its device and says so where it is missing.
extension ImportedFiles {
    /// The compressed bytes all synced files may take together at least, leaving room for favorites, history and the rest.
    nonisolated public static let syncBudget = 160 * 1024
    /// The most they may take, when the other kinds leave that much of iCloud's room.
    nonisolated public static let largestSyncBudget = 512 * 1024

    /// The files' budget when `room` bytes of iCloud are free for them (`CloudSync.room(for:)`), nil when that isn't
    /// known. In 64 KB steps, so two devices that see the store a little differently still pick the same files.
    nonisolated public static func syncBudget(room: Int?) -> Int {
        guard let room else { return syncBudget }
        let step = 64 * 1024
        return min(max(room / step * step, syncBudget), largestSyncBudget)
    }

    /// The files the given subscription addresses name, by file name, as text: the ones that fit, in list order.
    /// A config picked with its supporting scripts (#2902) names them beside itself (`./x.js`), but only the
    /// config is a subscription, so the scripts are carried too when a synced config names them and they fit
    /// what is left of the budget — otherwise the config arrives on another device without its script (#4651).
    /// Names in `excluding` are subscriptions the viewer kept on this device, so neither they nor scripts only
    /// they name go up.
    @MainActor public static func syncedTexts(for addresses: [String], excluding excluded: Set<String> = [], excludedSites: [String: Set<String>] = [:], budget: Int = syncBudget) -> [String: String] {
        var texts: [String: String] = [:], used = 0
        for address in addresses {
            guard let url = URL(string: address), let file = file(for: url), texts[file.lastPathComponent] == nil,
                  !excluded.contains(file.lastPathComponent), var entry = syncEntry(file) else { continue }
            if let ids = excludedSites[address], !ids.isEmpty {
                guard let text = filteredConfig(entry.text, excluding: ids),
                      let packed = try? (Data(text.utf8) as NSData).compressed(using: .lzfse) else { continue }
                entry = (text, packed.length)
            }
            guard used + entry.compressed <= budget else { continue }
            used += entry.compressed
            texts[file.lastPathComponent] = entry.text
        }
        // Searched as bytes: Foundation's `String.contains` bridged every text to NSString and walked it as UTF-16 again
        // for each script name, which kept a 2017 iPad's main thread busy for over 20 s on a flush and got the app
        // killed in the background (13a901daef53).
        let named = texts.values.map { Array($0.utf8) }
        for name in names() where texts[name] == nil && !excluded.contains(name) && isScript(URL(fileURLWithPath: name))
            && named.contains(where: { mentions($0, name) }) {
            guard let file = file(named: name), let entry = syncEntry(file),
                  used + entry.compressed <= budget else { continue }
            used += entry.compressed
            texts[name] = entry.text
        }
        return texts
    }

    /// The files the given subscription addresses name that are on this device but don't go to iCloud: past what is left
    /// of the budget, or not text. For Settings, so the viewer knows which ones to add by web address instead.
    @MainActor public static func unsyncedNames(for addresses: [String], budget: Int = syncBudget) -> [String] {
        unsyncedNames(for: addresses, synced: syncedTexts(for: addresses, budget: budget))
    }

    /// Reuse the actual upload selection, including its site exclusions, without compressing files again.
    @MainActor public static func unsyncedNames(for addresses: [String], synced: [String: String]) -> [String] {
        var seen: Set<String> = []
        return addresses.compactMap { address in
            guard let url = URL(string: address), let file = file(for: url), FileManager.default.fileExists(atPath: file.path) else { return nil }
            let name = file.lastPathComponent
            guard synced[name] == nil, seen.insert(name).inserted else { return nil }
            return name
        }
    }

    // Filter before discovering companion scripts. Never fall back to sending an unfiltered file.
    static func filteredConfig(_ text: String, excluding ids: Set<String>) -> String? {
        guard var raw = try? SubscriptionDocument.decode(Data(text.utf8)),
              let sites = raw["sites"]?.array else { return nil }
        raw["sites"] = .array(sites.filter { site in
            guard let key = site.object?["key"]?.string else { return false }
            return !ids.contains(SubscriptionEntry.siteID(key))
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(raw)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Whether `text` holds the UTF-8 bytes of `name`.
    nonisolated static func mentions(_ text: [UInt8], _ name: String) -> Bool {
        let needle = Array(name.utf8)
        guard !needle.isEmpty, needle.count <= text.count else { return false }
        return text.withUnsafeBytes { haystack in
            needle.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
        }
    }

    /// Writes the files another device added that are missing or older here. Returns whether any was written.
    @discardableResult
    public static func adopt(_ texts: [String: String]) -> Bool {
        var wrote = false
        for (name, text) in texts {
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { continue }
            let file = directory.appending(path: name), data = Data(text.utf8)
            guard (try? Data(contentsOf: file)) != data else { continue }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                wrote = true
            } catch {
                Diagnostics.shared.failure("icloud", "write synced file", error)
            }
        }
        return wrote
    }

    /// A file's text and compressed size, read again only when the file changes: every flush of the subscription
    /// list asks for them, and compressing a large playlist each time would cost the main thread for nothing.
    @MainActor private static var syncEntries: [String: (stamp: String, entry: (text: String, compressed: Int)?)] = [:]

    @MainActor private static func syncEntry(_ file: URL) -> (text: String, compressed: Int)? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        let stamp = "\(size)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        if let cached = syncEntries[file.path], cached.stamp == stamp { return cached.entry }
        var entry: (text: String, compressed: Int)?
        // A file far past the largest budget can't compress into it; don't read it at all.
        if size <= largestSyncBudget * 8, let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8),
           let packed = try? (data as NSData).compressed(using: .lzfse) {
            entry = (text, packed.length)
        }
        syncEntries[file.path] = (stamp, entry)
        return entry
    }
}
