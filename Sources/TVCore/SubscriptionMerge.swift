import Foundation

/// Where a merged source came from. Its relative addresses, `ext` and default spider resolve
/// against its own subscription, never against the first one in the list.
public struct SourceProvenance: Codable, Hashable, Sendable {
    public let origin: URL
    public let spider: URL?
    public init(origin: URL, spider: URL?) { self.origin = origin; self.spider = spider }
}

extension Site {
    /// The key the subscription gave this source. `key` differs only when a merge renamed a clash;
    /// plugins, history and per-source settings keep using this one.
    public var sourceKey: String { raw["key"]?.string ?? key }
    /// The address this source resolves against: its own subscription's, else `fallback`.
    public func origin(or fallback: URL) -> URL { provenance?.origin ?? fallback }
    /// The spider archive a JAR source without its own `jar` runs from.
    public func spider(or fallback: URL?) -> URL? { provenance.map(\.spider) ?? fallback }

    /// Two entries are one source when they run the same way once their addresses are resolved.
    /// An archive whose MD5 the subscription declares is known by it: mirrors of one subscription
    /// host the same spider at different addresses.
    func fingerprint(origin: URL, spider: URL?, spiderChecksum: String?) -> String {
        let api = runtime == .jar ? self.api : ((try? WebAddress.resolve(self.api, relativeTo: origin).absoluteString) ?? self.api)
        let archive: String
        if runtime != .jar {
            archive = ""
        } else if let jar = raw["jar"]?.string, !jar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            archive = Self.declaredChecksum(jar) ?? (try? pluginURL(origin: origin, fallback: spider))?.absoluteString ?? ""
        } else {
            archive = spiderChecksum ?? spider?.absoluteString ?? ""
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let ext = (try? pluginExtension(origin: origin)).flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return [String(type), api, archive, ext].joined(separator: "\n")
    }

    /// The MD5 an archive address declares after `;md5;`, when it is a well-formed one.
    static func declaredChecksum(_ address: String) -> String? {
        let fields = address.components(separatedBy: ";md5;")
        guard fields.count > 1 else { return nil }
        let checksum = fields[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return checksum.count == 32 && checksum.allSatisfy(\.isHexDigit) ? "md5:" + checksum : nil
    }
}

extension Subscription {
    /// Several subscriptions shown as one, in the order given.
    ///
    /// Each source keeps its own subscription (`provenance`), so it resolves and runs as it did
    /// alone. A source an earlier subscription already offers, the same once resolved, appears
    /// once; repeats inside one subscription stay, as they always have. Unrelated sources often
    /// share a key across subscriptions, so a later one gets its subscription's tag on the key and
    /// keeps the original as `sourceKey`. Live playlists and parse services are joined without repeats.
    public static func merge(_ parts: [Subscription]) -> Subscription? {
        guard let first = parts.first else { return nil }
        var sites: [Site] = [], keys = Set<String>(), offered = Set<String>()
        var lives: [LiveSource] = [], liveURLs = Set<URL>()
        var parses: [JSONValue] = [], parseURLs = Set<String>()
        var hosts: [JSONValue] = [], hostEntries = Set<String>()
        var doh: [JSONValue]?
        for part in parts {
            let provenance = SourceProvenance(origin: part.origin, spider: part.spiderURL)
            var own = Set<String>()
            for var site in part.sites {
                let fingerprint = site.fingerprint(origin: part.origin, spider: part.spiderURL, spiderChecksum: part.spiderChecksum)
                guard !offered.contains(fingerprint) else { continue }
                own.insert(fingerprint)
                if !keys.insert(site.key).inserted {
                    let renamed = site.key + "@" + part.tag
                    guard keys.insert(renamed).inserted else { continue }
                    site = Site(key: renamed, name: site.name, type: site.type, api: site.api, raw: site.raw, detectedRuntime: site.detectedRuntime)
                }
                site.provenance = provenance
                sites.append(site)
            }
            offered.formUnion(own)
            for live in part.lives where liveURLs.insert(live.url).inserted { lives.append(live) }
            for parse in part.raw["parses"]?.array ?? [] {
                guard let url = parse.object?["url"]?.string, parseURLs.insert(url).inserted else { continue }
                parses.append(parse)
            }
            for host in part.raw["hosts"]?.array ?? [] {
                guard let text = host.string, hostEntries.insert(text).inserted else { continue }
                hosts.append(host)
            }
            if doh == nil, let providers = part.raw["doh"]?.array, !providers.isEmpty { doh = providers }
        }
        var raw = first.raw
        if !parses.isEmpty { raw["parses"] = .array(parses) }
        if !hosts.isEmpty { raw["hosts"] = .array(hosts) }
        if raw["doh"] == nil, let doh { raw["doh"] = .array(doh) }
        return Subscription(origin: first.origin, importedAt: parts.map(\.importedAt).max() ?? first.importedAt,
                            sites: sites, lives: lives, raw: raw)
    }

    /// The MD5 the subscription declares for its spider archive.
    var spiderChecksum: String? { raw["spider"]?.string.flatMap(Site.declaredChecksum) }

    /// A short, stable tag for this subscription's address.
    var tag: String { String(PluginChecksum.sha256(Data(origin.absoluteString.utf8)).prefix(6)) }

    /// The subscriptions a directory (多仓) lists: `urls` as [{name, url}], or `storeHouse` as
    /// [{sourceName, sourceUrl}]. Nil when the document is not a directory.
    public static func directory(_ data: Data, origin: URL) -> [SubscriptionEntry]? {
        guard let raw = try? SubscriptionDocument.decode(data), raw["sites"] == nil, raw["lives"] == nil else { return nil }
        var seen = Set<String>()
        let entries = ((raw["urls"]?.array ?? []) + (raw["storeHouse"]?.array ?? [])).compactMap { item -> SubscriptionEntry? in
            guard let fields = item.object, let text = (fields["url"] ?? fields["sourceUrl"])?.string,
                  let url = try? WebAddress.resolve(text, relativeTo: origin), seen.insert(url.absoluteString).inserted else { return nil }
            return SubscriptionEntry(address: url.absoluteString, name: (fields["name"] ?? fields["sourceName"])?.string ?? "", enabled: false)
        }
        return entries.isEmpty ? nil : entries
    }
}

/// A subscription the viewer added. Any number can be on; the app shows them merged, in list order.
public struct SubscriptionEntry: Codable, Hashable, Identifiable, Sendable {
    public var address: String
    public var name: String
    public var enabled: Bool
    /// Off keeps this subscription and any file it uses on this device: iCloud neither receives it nor applies
    /// another device's copy. On by default, including for entries saved before this setting existed.
    public var syncsWithICloud: Bool
    // Only digests travel with the address. The device that opted out keeps its own sites usable.
    public private(set) var excludedSiteIDs: Set<String>?
    private var localSiteIDs: Set<String>?
    public var keepsLocalSites: Bool { localSiteIDs?.isEmpty == false }

    static func siteID(_ key: String) -> String { PluginChecksum.sha256(Data(key.utf8)) }

    public func syncsSite(_ key: String) -> Bool {
        syncsWithICloud && excludedSiteIDs?.contains(Self.siteID(key)) != true
    }

    public mutating func setSiteSync(_ key: String, enabled: Bool) {
        let id = Self.siteID(key)
        var excluded = excludedSiteIDs ?? [], local = localSiteIDs ?? []
        if enabled { excluded.remove(id); local.remove(id) }
        else { excluded.insert(id); local.insert(id) }
        excludedSiteIDs = excluded.isEmpty ? nil : excluded
        localSiteIDs = local.isEmpty ? nil : local
    }

    public var cloudEntry: Self {
        var copy = self
        copy.localSiteIDs = nil
        return copy
    }

    public func visibleDocument(_ document: Subscription) -> Subscription {
        guard syncsWithICloud, let excludedSiteIDs else { return document }
        let removed = excludedSiteIDs.subtracting(localSiteIDs ?? [])
        guard !removed.isEmpty else { return document }
        return Subscription(origin: document.origin, importedAt: document.importedAt,
                            sites: document.sites.filter { !removed.contains(Self.siteID($0.sourceKey)) },
                            lives: document.lives, raw: document.raw)
    }

    /// The user's own note on this subscription, shown beside its name so several
    /// subscriptions can be told apart. Empty when unset.
    public var note: String
    public var id: String { address }
    public init(address: String, name: String = "", enabled: Bool = true, syncsWithICloud: Bool = true, note: String = "") {
        self.address = address; self.name = name; self.enabled = enabled; self.syncsWithICloud = syncsWithICloud; self.note = note
    }
    private enum CodingKeys: String, CodingKey { case address, name, enabled, syncsWithICloud, note, excludedSiteIDs, localSiteIDs }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        excludedSiteIDs = try values.decodeIfPresent(Set<String>.self, forKey: .excludedSiteIDs)
        localSiteIDs = try values.decodeIfPresent(Set<String>.self, forKey: .localSiteIDs)
        address = try values.decode(String.self, forKey: .address)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        // Entries saved before notes existed have no key; they must still load.
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        syncsWithICloud = try values.decodeIfPresent(Bool.self, forKey: .syncsWithICloud) ?? true
    }
    /// Its name, else where it lives and its file: many subscriptions share a host such as
    /// raw.githubusercontent.com, so a GitHub address reads as its repository. A Telegram channel reads as its @handle.
    public var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty else { return name }
        guard let url = URL(string: address), let host = url.host() else { return address }
        if ImportedFiles.isImported(address) { return url.lastPathComponent }
        // A public Telegram channel by its handle, not as "t.me" with the channel under it (#4559).
        if let channel = TelegramSource.channel(url) { return "@" + channel }
        let parts = url.pathComponents.filter { $0 != "/" }
        let place = host == "raw.githubusercontent.com" && parts.count > 2 ? parts[0] + "/" + parts[1]
            : host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return parts.last.map { place + " · " + $0 } ?? place
    }
    /// The file name its last good copy is kept under.
    public var cacheName: String { PluginChecksum.sha256(Data(address.utf8)) + ".json" }
}

extension SubscriptionEntry {
    /// The subscriptions to show after iCloud brought the ones it carries: cloud order for synced entries, with
    /// entries kept on this device staying in the slots they hold locally. A stale cloud copy of a local-only
    /// subscription is ignored, while a cloud removal still takes a synced one away.
    public static func merging(local: [SubscriptionEntry], cloud: [SubscriptionEntry]) -> [SubscriptionEntry] {
        let localOnly = Set(local.lazy.filter { !$0.syncsWithICloud }.map(\.address))
        let incoming = cloud.filter { !localOnly.contains($0.address) }.map { entry in
            var merged = entry.cloudEntry
            if let kept = local.first(where: { $0.address == entry.address })?.localSiteIDs {
                merged.localSiteIDs = kept
                merged.excludedSiteIDs = (merged.excludedSiteIDs ?? []).union(kept)
            }
            return merged
        }
        var merged: [SubscriptionEntry] = []
        var next = 0
        for entry in local {
            if !entry.syncsWithICloud {
                merged.append(entry)
            } else if next < incoming.count {
                merged.append(incoming[next]); next += 1
            }
        }
        while next < incoming.count { merged.append(incoming[next]); next += 1 }
        return merged
    }
}

/// What an added address holds: one subscription, a directory that lists several, or AList servers
/// (the server itself, or a TVBox AList configuration that lists them) for Cloud Files.
public enum SubscriptionImport: Sendable {
    case subscription(Subscription)
    case directory([SubscriptionEntry])
    case alist([AListServer])
    /// A Venera comic source list (`index.json` of venera-configs or a copy), with how many sources it lists:
    /// it feeds the Manga section, not Watch Now.
    case comicSources(Int)
    /// A Legado book source list (one JSON array of `bookSourceUrl` sources), with the data downloaded:
    /// it feeds the Novels section.
    case novelSources(Int, Data)
    /// A page of Legado book source lists, or a Legado subscription source (订阅源) that opens one: the lists it links
    /// to, for the viewer to choose from in Book Sources.
    case novelIndex([NovelSourceOffer])
    /// An LX Music custom source (洛雪音源), the script's text: people add these here too (#1177). It goes to Music's
    /// LX Music Sources, not Watch Now. Only content that is no subscription reads as one.
    case lxMusicSource(String)
    /// An RSS/Atom feed (#6035), the address it was fetched from and the document read there: it
    /// feeds the RSS section. Recognised by its content, never by a `.xml`/`.rss` suffix — a feed
    /// directory's feeds live at extensionless addresses (`plink.anyfeeder.com/thepaper`).
    case feed(URL, FeedDocument)
    /// An OPML list of feeds (#6035): every feed it names, for the RSS section to add at once.
    case feedList([FeedOutline])
}

extension Subscription {
    /// The request headers written after an added address, as TVBox writes them after a channel's:
    /// `https://…/iptv.m3u?…|User-Agent=qqlive`. Some playlists answer, and their channels play, only for one user agent,
    /// and a bare playlist has no `ua` field to name it. The address keeps them (its `|` encoded as `%7C`), so a refresh
    /// sends them again. Only header names count: a `|` in the address's own query stays part of it.
    static func headerSuffix(_ url: URL) -> (url: URL, headers: [String: String]) {
        let text = url.absoluteString
        guard let bar = text.range(of: "%7C", options: [.caseInsensitive, .backwards]),
              let base = URL(string: String(text[..<bar.lowerBound])) else { return (url, [:]) }
        var headers: [String: String] = [:]
        for pair in text[bar.upperBound...].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { $0.removingPercentEncoding ?? String($0) }
            guard kv.count == 2, let name = headerNames[kv[0].lowercased()] else { return (url, [:]) }
            headers[name] = kv[1]
        }
        return headers.isEmpty ? (url, [:]) : (base, headers)
    }
    private static let headerNames = ["user-agent": "User-Agent", "ua": "User-Agent", "referer": "Referer", "referrer": "Referer",
                                      "origin": "Origin", "cookie": "Cookie"]
}

extension HTTPClient {
    /// `fresh`: the viewer added the address by hand, so it reads what the address holds now, and a lone spider's script
    /// becomes the one its source runs. Adding a script again is how people get its new version (#1431).
    public func subscriptionImport(_ address: URL, fresh: Bool = false) async throws -> SubscriptionImport {
        let (url, headers) = Subscription.headerSuffix(address)
        // A public Telegram channel's address is a subscription of its own; its page is not fetched as one.
        if let channel = TelegramSource.channel(url) { return .subscription(TelegramSource.subscription(channel, origin: url)) }
        // Any other Telegram address (an invite link, a private channel, a user) has no public
        // preview, so refuse it plainly instead of fetching its landing page and failing obscurely.
        if TelegramSource.isTelegramHost(url) {
            throw TVError.unsupported(L10n.text("Only public Telegram channels can be added. Invite links and private channels have no public preview."))
        }
        let (data, finalURL) = try await get(url, headers: ["User-Agent": Self.subscriptionUserAgent].merging(headers) { $1 },
                                             fresh: fresh, limit: Self.subscriptionLimit)
        if let bundle = CatPawOpen.bundle(data, at: finalURL) { return .subscription(try await CatPawOpen.subscription(bundle: bundle, origin: finalURL, http: self)) }
        if let count = MangaSources.listedCount(data) { return .comicSources(count) }
        if let sources = NovelSource.list(from: data) { return .novelSources(sources.count, data) }
        if let pages = NovelSourceIndex.pages(from: data) { return .novelIndex(try await NovelSourceIndex.offers(pages: pages, http: self)) }
        if let servers = AListServer.list(from: data) { return .alist(servers) }
        if let entries = Subscription.directory(data, origin: finalURL) { return .directory(entries) }
        // RSS/Atom and OPML are XML, so they are sniffed after every JSON kind above and confirmed
        // by parsing, before the page scan and the subscription parse: a feed's article HTML must
        // not read as a page of book source lists, and its commas and addresses must not read as a
        // TXT live playlist.
        if let feed = Self.feedImport(data, origin: finalURL) { return feed }
        let offers = NovelSourceIndex.offers(inPage: data, origin: finalURL)
        if !offers.isEmpty { return .novelIndex(offers) }
        do {
            let subscription = try await Subscription.parse(data, origin: finalURL, headers: headers).sniffingScripts(http: self)
            if fresh, subscription.isSingleSpider { await PluginDownloads.shared.store(data, for: finalURL) }
            return .subscription(subscription)
        }
        catch {
            // An LX Music source isn't a subscription, but people add one here to play music (#1177).
            if let script = LXSourceLibrary.script(in: data) { return .lxMusicSource(script) }
            // An AList server answers its address with its web page.
            if let server = await AList.probe(url, session: session) { return .alist([server]) }
            throw error
        }
    }

    /// The feed or OPML list `data` holds, or nil when it holds neither. The root element decides
    /// whether parsing is even attempted — a playlist, a script or a web page never reaches the XML
    /// parser — and the parse itself confirms it, so other XML (an XMLTV guide, say) is no feed.
    static func feedImport(_ data: Data, origin: URL) -> SubscriptionImport? {
        switch rootElement(data)?.lowercased() {
        case "rss", "feed", "rdf:rdf":
            return (try? FeedParser.parse(data, baseURL: origin)).map { .feed(origin, $0) }
        case "opml":
            guard let outlines = OPMLParser.outlines(data), !outlines.isEmpty else { return nil }
            return .feedList(outlines)
        default:
            return nil
        }
    }

    /// The document's root element name, skipping the byte-order mark, whitespace, processing
    /// instructions, comments and the doctype. Nil when the opening isn't markup of that shape;
    /// only the first 64 KB are looked at, which any feed's prolog fits in.
    private static func rootElement(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(65_536))
        var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        func starts(_ text: String) -> Bool {
            let needle = [UInt8](text.utf8)
            return bytes[index...].starts(with: needle)
        }
        func skipPast(_ text: String) -> Bool {
            let needle = [UInt8](text.utf8)
            var at = index
            while at + needle.count <= bytes.count {
                if bytes[at...].starts(with: needle) { index = at + needle.count; return true }
                at += 1
            }
            return false
        }
        while index < bytes.count {
            while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09
                    || bytes[index] == 0x0A || bytes[index] == 0x0D { index += 1 }
            if starts("<?") { guard skipPast("?>") else { return nil } }
            else if starts("<!--") { guard skipPast("-->") else { return nil } }
            else if starts("<!") { guard skipPast(">") else { return nil } }
            else { break }
        }
        guard index < bytes.count, bytes[index] == UInt8(ascii: "<") else { return nil }
        index += 1
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            let name = byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")
                || byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")
                || byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
                || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
            guard name else { break }
            index += 1
        }
        guard index > start else { return nil }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }
}

/// Local to the profile. Keep the downloaded document intact so removing and
/// re-adding a subscription can start over with all its sources.
public struct DeletedSubscriptionSites {
    private let defaults: UserDefaults
    private static let key = "deletedSubscriptionSites.v1"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private var saved: [String: [String]] {
        get { defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }

    public func delete(_ site: Site, from address: String) {
        var keys = Set(saved[address] ?? [])
        if keys.insert(site.sourceKey).inserted { saved[address] = keys.sorted() }
    }

    public func clear(_ address: String) {
        if saved[address] != nil { saved[address] = nil }
    }

    public func move(from old: String, to new: String) {
        var entries = saved
        guard let keys = entries.removeValue(forKey: old) else { return }
        entries[new] = keys
        saved = entries
    }

    public func applying(to document: Subscription, at address: String) -> Subscription {
        guard let keys = saved[address] else { return document }
        let removed = Set(keys)
        return Subscription(origin: document.origin, importedAt: document.importedAt,
                            sites: document.sites.filter { !removed.contains($0.sourceKey) },
                            lives: document.lives, raw: document.raw)
    }
}

/// Records the source selected when following a title without copying a subscription URL into Discover.
public struct ViewingSource: Codable, Hashable, Sendable {
    let originID: String
    let siteID: String

    public init(origin: URL, sourceKey: String) {
        originID = SubscriptionEntry.siteID(origin.absoluteString)
        siteID = SubscriptionEntry.siteID(sourceKey)
    }
}

/// Match both the saved address and the resolved URL (including redirects). Site keys alone can collide.
public struct ViewingSyncPolicy {
    private var blockedOrigins = Set<String>()
    private var blockedSites: [String: Set<String>] = [:]

    public init(_ entries: [SubscriptionEntry], resolved: (String) -> URL? = { _ in nil }) {
        for entry in entries where !entry.syncsWithICloud || entry.excludedSiteIDs != nil {
            for address in [entry.address, resolved(entry.address)?.absoluteString].compactMap({ $0 }) {
                let id = SubscriptionEntry.siteID(address)
                if !entry.syncsWithICloud { blockedOrigins.insert(id) }
                else if let sites = entry.excludedSiteIDs { blockedSites[id, default: []].formUnion(sites) }
            }
        }
    }

    func keepsLocal(_ source: ViewingSource?) -> Bool {
        guard let source else { return false }
        return blockedOrigins.contains(source.originID) || blockedSites[source.originID]?.contains(source.siteID) == true
    }

    func keepsLocal(_ context: PlaybackHistoryContext) -> Bool {
        guard !blockedOrigins.isEmpty || !blockedSites.isEmpty else { return false }
        return keepsLocal(ViewingSource(origin: context.origin, sourceKey: context.sourceKey))
    }

    func keepsLocal(_ item: FavoriteItem) -> Bool {
        guard !blockedOrigins.isEmpty || !blockedSites.isEmpty else { return false }
        let video: FavoriteVideo
        switch item {
        case .video(let value): video = value
        case .episode(let episode): video = episode.video
        default: return false
        }
        return keepsLocal(ViewingSource(origin: video.origin, sourceKey: video.sourceKey))
    }
}
