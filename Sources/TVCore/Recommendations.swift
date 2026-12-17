import CryptoKit
import Foundation
import Observation

public struct PosterResource: Hashable, Sendable {
    public let url: URL
    public let headers: [String: String]
    public static func artworkScope(_ url: URL) -> String { "artwork:" + url.absoluteString }
    /// A cover a script made itself, `data:image/…` (#4449): decoded where it is, never fetched or cached on disk.
    public static func isInline(_ url: URL) -> Bool { url.scheme?.lowercased() == "data" }
    /// The longest inline cover accepted, as text.
    static let inlineLimit = 8_000_000
    /// A cover as history, favorites and downloads keep it: an inline one is left out, since its hundreds of KB would
    /// be written with every save of the list and push it past iCloud's 256 KB a value (`CloudSync.valueLimit`).
    public static func storable(_ url: URL) -> URL? { isInline(url) ? nil : url }
    public var cacheKey: String {
        // An inline cover's address is the picture itself, often hundreds of KB: its digest names it in the decoded
        // image cache and among the loads in flight (#4449).
        if Self.isInline(url) {
            return "data:sha256:" + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return url.absoluteString + headers.sorted { $0.key < $1.key }.map { "\n\($0.key.lowercased()):\($0.value)" }.joined()
    }
    public init(url: URL, headers: [String: String] = [:]) {
        // An inline cover has no host to send headers to, nor a token in a query to strip.
        if Self.isInline(url) { self.url = url; self.headers = [:]; return }
        // A media server's token never names a cover, in the cache or anywhere: it is sent as a header when fetched.
        // A source's proxy address is the source's to read whole (SpiderProxy).
        self.url = SpiderProxy.handles(url) ? url : MediaServerArtwork.stripped(url)
        var headers = headers
        // Douban's image hosts refuse covers without a Douban Referer (HTTP 418, or 403 with another site's);
        // many sources and the Douban lists on Discover show them.
        if url.host()?.hasSuffix(".doubanio.com") == true, !headers.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }) {
            headers["Referer"] = "https://movie.douban.com/"
        }
        self.headers = headers
    }
    /// Base64 without the spaces and line breaks it may be wrapped with, byte by byte: a cover can be megabytes of text,
    /// and most come unwrapped, so those are returned as they are.
    static func withoutWhitespace(_ text: String) -> String {
        func blank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }
        guard text.utf8.contains(where: blank) else { return text }
        return String(decoding: text.utf8.filter { !blank($0) }, as: UTF8.self)
    }

    public init?(address: String, origin: URL) {
        // As other TVBox clients do, a `data:image/…` cover is shown: a script that decrypts a site's encrypted covers
        // can hand them over no other way (#4449). Base64 may come wrapped over several lines.
        if address.prefix(64).trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("data:image/") {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.utf8.count <= Self.inlineLimit, let comma = text.firstIndex(of: ",") else { return nil }
            let base64 = text[..<comma].lowercased().hasSuffix(";base64")
            guard let url = URL(string: base64 ? Self.withoutWhitespace(text) : text) else { return nil }
            self.init(url: url); return
        }
        // TVBox appends transport headers to artwork URLs. Do not send that suffix as part of the URL.
        let pattern = #"@(Headers|Cookie|Referer|User-Agent)="#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let text = address as NSString
        let matches = regex.matches(in: address, range: NSRange(location: 0, length: text.length))
        let endpoint = matches.first.map { text.substring(to: $0.range.location) } ?? address
        guard let url = try? WebAddress.resolve(endpoint, relativeTo: origin) else { return nil }
        var headers: [String: String] = [:]
        for (index, match) in matches.enumerated() {
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : text.length
            let value = text.substring(with: NSRange(location: start, length: end - start))
            let name = text.substring(with: match.range(at: 1))
            if name.lowercased() == "headers", let data = value.data(using: .utf8),
               let values = try? JSONDecoder().decode([String: String].self, from: data) {
                headers.merge(values) { _, new in new }
            } else if name.lowercased() != "headers" { headers[name] = value }
        }
        self.init(url: url, headers: headers.filter { $0.key.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil && !$0.value.contains("\r") && !$0.value.contains("\n") })
    }
}

public struct Recommendation: Identifiable, Hashable, Sendable {
    public enum Destination: Hashable, Sendable {
        case search(String)
        case detail(Video)
    }
    public let id: String
    public let name: String
    public let poster: PosterResource?
    public let remarks: String
    public let destination: Destination
    /// The source row's `vod_id`, kept so a missing CMS cover can be filled after the names are shown.
    let sourceID: String?

    public init?(json: [String: JSONValue], origin: URL, isIndex: Bool) {
        let title = HTMLText.name(json["vod_name"]?.string ?? "")
        guard !title.isEmpty else { return nil }
        let video = Video(json: json, origin: origin)
        // Index actions are provider controls, not title recommendations.
        if (isIndex || video == nil), !(json["action"]?.string ?? "").isEmpty { return nil }
        name = title
        poster = json["vod_pic"]?.string.flatMap { PosterResource(address: $0, origin: origin) }
        remarks = json["vod_remarks"]?.string ?? ""
        sourceID = json["vod_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        // An index source's titles are searched for across sources; its lists (folders) still open (#3739).
        if let video, !isIndex || video.isFolder {
            id = "video:" + video.id; destination = .detail(video)
        } else {
            id = "search:" + title; destination = .search(title)
        }
    }
    private init(id: String, name: String, poster: PosterResource?, remarks: String,
                 destination: Destination, sourceID: String?) {
        self.id = id; self.name = name; self.poster = poster; self.remarks = remarks
        self.destination = destination; self.sourceID = sourceID
    }
    func keepingPoster(_ poster: PosterResource?) -> Recommendation {
        let artwork = self.poster ?? poster
        let destination: Destination
        switch self.destination {
        case .search(let keyword):
            destination = .search(keyword)
        case .detail(let video):
            destination = .detail(artwork.map { video.keepingPoster($0.url, headers: $0.headers) } ?? video)
        }
        guard artwork != self.poster || destination != self.destination else { return self }
        return Recommendation(id: id, name: name, poster: artwork, remarks: remarks,
                              destination: destination, sourceID: sourceID)
    }
}

/// The inputs that can change Watch Now's catalog. A launch update can advance the merged
/// subscription date without changing this source. Keep its in-flight load and visible grid then.
public struct RecommendationRequestID: Hashable, Sendable {
    private let site: Site?
    private let origin: URL
    private let spider: URL?
    private let runtime: SourceRuntime?
    private let accountID: Int?
    private let resets: Int

    public init(site: Site?, subscription: Subscription, accountID: Int?, resets: Int) {
        self.site = site
        // Site equality compares the key and raw fields, excluding provenance and detected runtime.
        origin = site?.origin(or: subscription.origin) ?? subscription.origin
        spider = site?.spider(or: subscription.spiderURL)
        runtime = site?.detectedRuntime
        self.accountID = accountID
        self.resets = resets
    }
}

@MainActor @Observable public final class RecommendationModel {
    public private(set) var items: [Recommendation] = []
    /// The source's own categories, browsable beside its recommendations.
    public private(set) var categories: [Category] = []
    public private(set) var site: Site?
    public private(set) var busy = false
    public private(set) var error: String?
    /// Counts resets that dropped a load or what it showed. A view keys its load on it, so a subscription rebuilt
    /// while the home was loading (built-in sources fetched at launch) loads it again rather than staying blank (#810).
    public private(set) var resets = 0
    private struct Cached {
        let items: [Recommendation]
        let categories: [Category]
        let date: Date
        let bilibiliCookie: String?
    }
    private var cache: [String: Cached] = [:]
    private var identity: String?
    private var activeBilibiliCookie: String?
    private var generation = UUID()
    @ObservationIgnored private var posterTask: Task<Void, Never>?
    public init() {}

    public func reset() {
        // An empty model counts no reset, so a view that resets it for want of a source doesn't load again and again.
        if identity != nil || busy { resets += 1 }
        posterTask?.cancel(); posterTask = nil
        generation = UUID(); identity = nil; activeBilibiliCookie = nil; cache = [:]
        items = []; categories = []; site = nil; busy = false; error = nil
    }

    public func load(client: CatalogClient, subscriptionDate: Date, force: Bool = false) async {
        let key = "\(client.origin)|\(subscriptionDate.timeIntervalSince1970)|\(client.site.key)"
        let bilibiliCookie = client.site.isBilibili ? BilibiliAccount.load().cookie : nil
        let token = UUID(); generation = token
        posterTask?.cancel(); posterTask = nil
        if identity != key || activeBilibiliCookie != bilibiliCookie { items = []; categories = [] }
        activeBilibiliCookie = bilibiliCookie
        identity = key; site = client.site; error = nil
        if !force, let cached = cache[key], cached.bilibiliCookie == bilibiliCookie, Date().timeIntervalSince(cached.date) < 600 {
            items = cached.items; categories = cached.categories; busy = false
            fillPostersIfShown(cached.items, categories: cached.categories, client: client, key: key,
                               bilibiliCookie: bilibiliCookie, token: token)
            return
        }
        busy = true
        do {
            let result = try await client.recommendationPage(preferCategories: true, waitForPosters: false)
            try Task.checkCancellation()
            guard generation == token else { return }
            items = result.items; categories = result.categories; busy = false
            cache[key] = Cached(items: result.items, categories: result.categories, date: Date(), bilibiliCookie: bilibiliCookie)
            if cache.count > 4, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key { cache[oldest] = nil }
            fillPostersIfShown(result.items, categories: result.categories, client: client, key: key,
                               bilibiliCookie: bilibiliCookie, token: token)
        } catch {
            guard generation == token else { return }
            busy = false
            guard !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "recommendations \(client.reportContext)", error)
            self.error = error.localizedDescription
        }
    }

    /// Recommendations open immediately with their names. A CMS source that omits covers fills them in afterwards,
    /// except when this model's home only supplies categories and the view shows the first category instead.
    private func fillPostersIfShown(_ current: [Recommendation], categories: [Category], client: CatalogClient,
                                    key: String, bilibiliCookie: String?, token: UUID) {
        let opensCategory = !client.site.isBilibili && categories.contains { !$0.isRecommendations }
        guard client.site.type == 1, !opensCategory,
              current.contains(where: { $0.poster == nil && $0.sourceID != nil }) else { return }
        posterTask = Task { [weak self] in
            let filled = await client.fillingPosters(in: current)
            guard !Task.isCancelled, let self, self.generation == token, self.items == current else { return }
            self.items = filled
            if let cached = self.cache[key], cached.bilibiliCookie == bilibiliCookie {
                self.cache[key] = Cached(items: filled, categories: cached.categories, date: cached.date,
                                         bilibiliCookie: cached.bilibiliCookie)
            }
            self.posterTask = nil
        }
    }
}
