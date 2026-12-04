import Foundation
import CryptoKit

extension MusicPlatform: Identifiable {
    public var id: String { rawValue }

    public static let accountPlatforms: [Self] = [.netease, .qq, .kugou, .qishui, .bodian]

    public var hasDailyRecommendations: Bool { Self.accountPlatforms.contains(self) && self != .qishui }
    public var hasPersonalRadio: Bool { Self.accountPlatforms.contains(self) }
}

public struct MusicAccount: Hashable, Identifiable, Sendable {
    public let id: UUID
    public let platform: MusicPlatform
    public let nickname: String
}

struct MusicAccountSession: Codable, Sendable {
    var revision = UUID()
    var fields: [String: String]

    var userID: String { fields["userid"] ?? "" }
    var token: String { fields["token"] ?? "" }
    var owner: String { MusicAccountClient.accountOwner(userID) }

    func summary(_ platform: MusicPlatform) -> MusicAccount {
        MusicAccount(id: revision, platform: platform, nickname: fields["nickname"].flatMap { $0.isEmpty ? nil : $0 } ?? platform.name)
    }
}

/// Credentials are stored one platform per Keychain item, outside profiles and iCloud sync.
public final class MusicAccountVault: Sendable {
    public static let shared = MusicAccountVault()
    private let records: [MusicPlatform: SecretVault]

    public init(store: any SecretStore = SecretStores.app) {
        records = Dictionary(uniqueKeysWithValues: MusicPlatform.accountPlatforms.map {
            ($0, SecretVault(store: store, account: "music.accounts." + $0.rawValue, legacyFile: nil))
        })
    }

    func session(_ platform: MusicPlatform) throws -> MusicAccountSession? {
        guard let data = try records[platform]?.read() else { return nil }
        return try JSONDecoder().decode(MusicAccountSession.self, from: data)
    }

    func save(_ fields: [String: String], for platform: MusicPlatform) throws -> MusicAccount {
        guard let record = records[platform] else { throw MusicProviderError.noResource }
        let session = MusicAccountSession(fields: fields)
        try record.write(JSONEncoder().encode(session))
        return session.summary(platform)
    }

    public func account(_ platform: MusicPlatform) throws -> MusicAccount? {
        try session(platform)?.summary(platform)
    }

    public func signOut(_ platform: MusicPlatform) throws {
        try records[platform]?.write(nil)
    }
}

public struct MusicAccountMedia: Hashable, Codable, Sendable {
    let platform: MusicPlatform
    let owner: String
    var secondaryID: String? = nil
    var albumID: String? = nil
}

public struct MusicAccountPlaylist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artwork: URL?
    public var count: Int? = nil
    public var collected = false
    var reference: String? = nil
    var isRecommendation = false
}

public enum MusicAccountFeed: Hashable, Sendable {
    case daily, radio, playlist(MusicAccountPlaylist)
    case kugou(MusicKugouFeed)

    public var title: String {
        switch self {
        case .daily: L10n.text("Daily Recommendations")
        case .radio: L10n.text("Personal Radio")
        case .playlist(let playlist): playlist.name
        case .kugou(let feed): feed.title
        }
    }
}

public enum MusicAccountQRCode: Sendable {
    case address(URL)
    case image(Data)
}

public enum MusicAccountLoginStatus: Sendable {
    case waiting, scanned, expired, confirmed(MusicAccount)
}

struct MusicAccountQRState: Sendable {
    let code: MusicAccountQRCode
    let key: String
    var fields: [String: String] = [:]
    var expiresAt = Date().addingTimeInterval(180)
}

enum MusicAccountPoll: Sendable {
    case waiting, scanned, expired, confirmed([String: String])
}

public actor MusicAccountLogin {
    public nonisolated let code: MusicAccountQRCode
    private let platform: MusicPlatform
    private let client: MusicAccountClient
    private var state: MusicAccountQRState
    private var finished = false
    private var polling = false

    init(platform: MusicPlatform, state: MusicAccountQRState, client: MusicAccountClient) {
        self.platform = platform
        self.state = state
        self.client = client
        code = state.code
    }

    public func poll() async throws -> MusicAccountLoginStatus {
        guard !finished, state.expiresAt > Date() else { return .expired }
        guard !polling else { return .waiting }
        polling = true
        defer { polling = false }
        let (result, next) = try await client.poll(platform, state: state)
        try Task.checkCancellation()
        guard !finished else { throw CancellationError() }
        state = next
        switch result {
        case .waiting: return .waiting
        case .scanned: return .scanned
        case .expired: finished = true; return .expired
        case .confirmed(let fields):
            let account = try client.save(fields, for: platform)
            finished = true
            return .confirmed(account)
        }
    }
}

public struct MusicAccountClient: Sendable {
    public static let shared = MusicAccountClient()
    let transport: any MusicTransport
    let vault: MusicAccountVault

    // Platform requests only carry the credentials explicitly supplied for that platform.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: MusicAccountNoRedirect(), delegateQueue: nil)
    }()

    public init(transport: (any MusicTransport)? = nil, vault: MusicAccountVault = .shared) {
        self.transport = transport ?? URLSessionMusicTransport(session: Self.session)
        self.vault = vault
    }

    public func startLogin(_ platform: MusicPlatform) async throws -> MusicAccountLogin {
        let state: MusicAccountQRState
        switch platform {
        case .netease: state = try await neteaseQR()
        case .qq: state = try await qqQR()
        case .kugou: state = try await kugouQR()
        case .qishui: state = try await qishuiQR()
        case .bodian: state = try await bodianQR()
        default: throw MusicProviderError.noResource
        }
        return MusicAccountLogin(platform: platform, state: state, client: self)
    }

    func poll(_ platform: MusicPlatform, state: MusicAccountQRState) async throws -> (MusicAccountPoll, MusicAccountQRState) {
        switch platform {
        case .netease: try await neteasePoll(state)
        case .qq: try await qqPoll(state)
        case .kugou: (try await kugouPoll(state), state)
        case .qishui: try await qishuiPoll(state)
        case .bodian: (try await bodianPoll(state), state)
        default: throw MusicProviderError.noResource
        }
    }

    public func playlists(_ platform: MusicPlatform) async throws -> [MusicAccountPlaylist] {
        let session = try accountSession(platform)
        let result = try await playlists(platform, session)
        try requireCurrent(platform, session)
        return result
    }

    private func playlists(_ platform: MusicPlatform, _ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        switch platform {
        case .netease: try await neteasePlaylists(session)
        case .qq: try await qqPlaylists(session)
        case .kugou: try await kugouPlaylists(session)
        case .qishui: try await qishuiPlaylists(session)
        case .bodian: try await bodianPlaylists(session)
        default: throw MusicProviderError.noResource
        }
    }

    public func tracks(_ feed: MusicAccountFeed, platform: MusicPlatform) async throws -> [MusicTrack] {
        let session = try accountSession(platform)
        let result: [MusicTrack]
        switch platform {
        case .netease: result = try await neteaseTracks(feed, session)
        case .qq: result = try await qqTracks(feed, session)
        case .kugou: result = try await kugouTracks(feed, session)
        case .qishui: result = try await qishuiTracks(feed, session)
        case .bodian: result = try await bodianTracks(feed, session)
        default: throw MusicProviderError.noResource
        }
        try requireCurrent(platform, session)
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    func stream(_ id: String, platform: MusicPlatform, media: MusicAccountMedia?, quality: MusicAudioQuality,
                track: MusicTrack? = nil) async throws -> ResolvedMusicStream {
        let session = try accountSession(platform)
        guard media?.owner == nil || media?.owner == session.owner else { throw MusicProviderError.authRequired }
        let stream: ResolvedMusicStream
        switch platform {
        case .netease: stream = try await neteaseStream(id, quality, session)
        case .qq: stream = try await qqStream(id, media, quality, session)
        case .kugou: stream = try await kugouStream(id, media, quality, session, track: track)
        case .qishui: stream = try await qishuiStream(id, quality, session)
        case .bodian: stream = try await bodianStream(id, media, quality, session)
        default: throw MusicProviderError.noResource
        }
        try requireCurrent(platform, session)
        return stream
    }

    public func recommendedPlaylists(_ platform: MusicPlatform) async throws -> [MusicAccountPlaylist] {
        let session = try accountSession(platform)
        let items: [MusicAccountPlaylist]
        switch platform {
        case .netease, .qq:
            let catalog: any MusicBrowseSource = platform == .qq ? QQMusicCatalog(transport: transport) : NeteaseMusicCatalog(transport: transport)
            let sections = try await catalog.browseSections()
            items = (sections.first { $0.id == MusicBrowse.playlists }?.collections ?? []).map {
                MusicAccountPlaylist(id: $0.collectionID, name: $0.title, artwork: $0.artwork, count: $0.trackCount)
            }
        case .kugou: items = try await kugouRecommendations()
        case .qishui: items = try await qishuiRecommendations(session)
        case .bodian: items = try await bodianRecommendations(session)
        default: throw MusicProviderError.noResource
        }
        try requireCurrent(platform, session)
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }.prefix(30).map { item in
            var recommendation = item
            recommendation.isRecommendation = true
            return recommendation
        }
    }

    public func kugouCharts() async throws -> [MusicAccountPlaylist] {
        let session = try accountSession(.kugou)
        let charts = try await kugouChartDirectory()
        try requireCurrent(.kugou, session)
        return charts
    }

    public func kugouNewAlbums() async throws -> [MusicCollection] {
        let session = try accountSession(.kugou)
        let albums = try await kugouAlbumDirectory()
        try requireCurrent(.kugou, session)
        return albums
    }

    public func kugouRecommendedArtists() async throws -> [MusicKugouArtist] {
        let session = try accountSession(.kugou)
        let artists = try await kugouArtistDirectory()
        try requireCurrent(.kugou, session)
        return artists
    }

    func save(_ fields: [String: String], for platform: MusicPlatform) throws -> MusicAccount {
        try vault.save(Self.normalized(fields, for: platform), for: platform)
    }

    private func accountSession(_ platform: MusicPlatform) throws -> MusicAccountSession {
        guard let session = try vault.session(platform) else { throw MusicProviderError.authRequired }
        return session
    }

    private func requireCurrent(_ platform: MusicPlatform, _ session: MusicAccountSession) throws {
        try Task.checkCancellation()
        guard try vault.session(platform)?.revision == session.revision else { throw CancellationError() }
    }

    private static func normalized(_ fields: [String: String], for platform: MusicPlatform) throws -> [String: String] {
        let allowed: Set<String>
        let required: [String]
        var values = fields
        switch platform {
        case .netease:
            allowed = ["userid", "nickname", "MUSIC_U", "MUSIC_R_T", "__csrf"]
            required = ["userid", "MUSIC_U"]
        case .qq:
            values["userid"] = fields["str_musicid"] ?? fields["musicid"] ?? fields["uin"] ?? fields["qqmusic_uin"] ?? fields["userid"]
            values["token"] = fields["musickey"] ?? fields["qm_keyst"] ?? fields["token"]
            values["loginType"] = fields["loginType"] ?? fields["music_login_type"]
            allowed = ["userid", "nickname", "token", "loginType", "encryptUin"]
            required = ["userid", "token"]
        case .kugou:
            values["userid"] = fields["userid"] ?? fields["user_id"]
            allowed = ["userid", "nickname", "token", "mid", "KUGOU_API_MID", "dfid", "DFID", "vipType", "vip_type"]
            required = ["userid", "token"]
        case .bodian:
            allowed = ["userid", "nickname", "token", "deviceID"]
            required = ["userid", "token"]
        case .qishui:
            allowed = ["userid", "nickname", "sessionid", "cookie"]
            required = ["userid", "sessionid"]
        default: throw MusicProviderError.authRequired
        }
        let clean = values.filter { allowed.contains($0.key) && $0.value.utf8.count <= 16_384 && !$0.value.contains(where: \.isNewline) }
        guard let id = clean["userid"], !id.isEmpty, id != "0", id.utf8.count <= 24,
              id.utf8.allSatisfy({ (48...57).contains($0) }),
              required.allSatisfy({ clean[$0]?.trimmingCharacters(in: .whitespaces).isEmpty == false }) else {
            throw MusicProviderError.authRequired
        }
        return clean
    }
}

private final class MusicAccountNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct MusicAccountStreamProvider: MusicStreamProvider {
    var id: MusicProviderID { .account }
    let platforms: Set<MusicPlatform>
    let client: MusicAccountClient

    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        try await client.stream(songID, platform: platform, media: nil, quality: quality)
    }

    func resolve(_ songID: String, platform: MusicPlatform, track: MusicTrack?, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        let media = track?.accountMedia.flatMap { $0.platform == platform ? $0 : nil }
        return try await client.stream(songID, platform: platform, media: media, quality: quality, track: track)
    }
}

extension MusicAccountClient {
    func request(_ address: String, query: [(String, String)] = [], headers: [String: String] = [:], body: Data? = nil) async throws -> MusicHTTPResponse {
        var request = MusicHTTP.request(MusicHTTP.url(address, query), timeout: 15, headers: headers)
        request.httpShouldHandleCookies = false
        if let body { request.httpMethod = "POST"; request.httpBody = body }
        let response = try await transport.send(request, limit: 4_000_000)
        guard (200..<300).contains(response.status), !response.truncated else {
            if response.status == 401 || response.status == 403 { throw MusicProviderError.authRequired }
            if response.status == 429 { throw MusicProviderError.rateLimited(until: response.retryAfter()) }
            throw MusicProviderError.invalidResponse("HTTP \(response.status)")
        }
        return response
    }

    func json(_ response: MusicHTTPResponse) throws -> JSONValue {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: response.body) else {
            throw MusicProviderError.invalidResponse("music account JSON")
        }
        return decoded
    }

    static func form(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return Data(fields.sorted(by: { $0.key < $1.key }).map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&").utf8)
    }

    static func cookies(_ response: MusicHTTPResponse, at url: URL) -> [String: String] {
        guard let header = response.headers["set-cookie"] else { return [:] }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url)
        return Dictionary(cookies.map { ($0.name, $0.value) }, uniquingKeysWith: { _, new in new })
    }

    static func cookieHeader(_ fields: [String: String]) -> String {
        fields.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func accountOwner(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func artwork(_ text: String?) -> URL? {
        guard let text, !text.isEmpty else { return nil }
        let url = URL(string: text.hasPrefix("//") ? "https:" + text : text.replacingOccurrences(of: "http://", with: "https://", options: .anchored))
        return url?.scheme == "https" ? url : nil
    }

    static func streamURL(_ text: String?) throws -> URL {
        guard let url = artwork(text), url.host != nil, url.user == nil else { throw MusicProviderError.noResource }
        return url
    }

    static func song(_ platform: MusicPlatform, session: MusicAccountSession, id: String, title: String,
                     artists: [String], album: String? = nil, duration: Double? = nil, artwork: URL? = nil,
                     secondaryID: String? = nil, albumID: String? = nil) -> MusicTrack? {
        guard !id.isEmpty, id != "0", !title.isEmpty else { return nil }
        var track = MusicTrack(platform: platform, songID: id, title: title, artists: artists, album: album, duration: duration, artwork: artwork)
        track.accountMedia = MusicAccountMedia(platform: platform, owner: session.owner, secondaryID: secondaryID, albumID: albumID)
        return track
    }
}

extension JSONValue {
    var accountFlag: Bool? {
        if case .bool(let value) = self { return value }
        switch accountString?.lowercased() {
        case "true", "1": return true
        case "false", "0": return false
        default: return nil
        }
    }

    var accountString: String? {
        if let string, !string.isEmpty { return string }
        if let int { return String(int) }
        return nil
    }

    func accountValue(_ names: String...) -> String? {
        names.lazy.compactMap { self[$0]?.accountString }.first
    }

    func accountRows(_ keys: Set<String>, depth: Int = 0) -> [JSONValue] {
        guard depth < 8 else { return [] }
        if let array { return array.flatMap { $0.accountRows(keys, depth: depth + 1) } }
        guard let object else { return [] }
        return object.flatMap { key, value in
            if keys.contains(key), let rows = value.array { return rows }
            return value.accountRows(keys, depth: depth + 1)
        }
    }
}
