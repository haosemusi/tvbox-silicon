import CommonCrypto
import Foundation

/// One SMS sign-in attempt, with only the cookies issued to that attempt.
public struct NeteaseSMSLogin: Sendable {
    fileprivate let client: MusicAccountClient
    fileprivate let phone: String
    fileprivate let countryCode: String
    fileprivate let cookies: [String: String]

    public func confirm(code: String) async throws -> MusicAccount {
        try await client.confirmNeteaseSMS(self, code: code)
    }
}

public enum NeteaseSMSError: LocalizedError, Equatable, Sendable {
    case invalidPhone, invalidCode, sendFailed, signInFailed

    public var errorDescription: String? {
        switch self {
        case .invalidPhone: L10n.text("Enter a valid phone number and calling code.")
        case .invalidCode: L10n.text("The verification code is incorrect or expired.")
        case .sendFailed: L10n.text("NetEase could not send a verification code.")
        case .signInFailed: L10n.text("NetEase could not finish the phone sign-in.")
        }
    }
}

extension MusicAccountClient {
    private static let neteaseOrigin = "https://interface.music.163.com"

    public func sendNeteaseSMS(to phone: String, countryCode: String = "86") async throws -> NeteaseSMSLogin {
        let local = phone.filter { !" ()-.".contains($0) && !$0.isWhitespace }
        let area = countryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = area.hasPrefix("+") ? String(area.dropFirst()) : area
        guard Self.isPhoneDigits(local), (5...14).contains(local.count), Self.isPhoneDigits(region),
              (1...3).contains(region.count), region.first != "0", local.count + region.count <= 15 else {
            throw NeteaseSMSError.invalidPhone
        }
        let (json, cookies) = try await neteaseWebForm("/sms/captcha/sent", [
            "ctcode": region, "cellphone": local, "secrete": "music_middleuser_pclogin",
        ])
        try Task.checkCancellation()
        let status = json["code"]?.int
        if status == 429 { throw MusicProviderError.rateLimited(until: nil) }
        if status == -460 { throw MusicProviderError.upstreamRisk }
        guard status == 200 else { throw NeteaseSMSError.sendFailed }
        return NeteaseSMSLogin(client: self, phone: local, countryCode: region, cookies: cookies)
    }

    fileprivate func confirmNeteaseSMS(_ attempt: NeteaseSMSLogin, code: String) async throws -> MusicAccount {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(code.count), Self.isPhoneDigits(code) else { throw NeteaseSMSError.invalidCode }
        let (json, received) = try await neteaseWebForm("/w/login/cellphone", [
            "type": "1", "https": "true", "phone": attempt.phone, "countrycode": attempt.countryCode,
            "captcha": code, "remember": "true",
        ], cookies: attempt.cookies)
        try Task.checkCancellation()
        switch json["code"]?.int {
        case 200: break
        case 400, 502, 503: throw NeteaseSMSError.invalidCode
        case 429: throw MusicProviderError.rateLimited(until: nil)
        case -460: throw MusicProviderError.upstreamRisk
        default: throw NeteaseSMSError.signInFailed
        }
        var fields = attempt.cookies.merging(received) { _, new in new }
        if let cookie = json["cookie"]?.string { fields.merge(Self.parseCookies(cookie)) { _, new in new } }
        guard fields["MUSIC_U"]?.isEmpty == false else { throw NeteaseSMSError.signInFailed }
        if let uid = json[path: "profile", "userId"]?.accountString {
            fields["userid"] = uid
            fields["nickname"] = json[path: "profile", "nickname"]?.string
        } else {
            fields = try await neteaseAccount(fields)
        }
        try Task.checkCancellation()
        return try save(fields, for: .netease)
    }

    private func neteaseWebForm(_ path: String, _ fields: [String: String], cookies: [String: String] = [:]) async throws -> (JSONValue, [String: String]) {
        let address = "https://music.163.com/api" + path
        var headers = ["Referer": "https://music.163.com/", "Content-Type": "application/x-www-form-urlencoded"]
        if !cookies.isEmpty { headers["Cookie"] = Self.cookieHeader(cookies) }
        let response = try await request(address, headers: headers, body: Self.form(fields))
        return (try json(response), Self.cookies(response, at: URL(string: address)!))
    }

    private static func isPhoneDigits(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func neteaseRequest(_ path: String, fields: [String: String] = [:], payload: [String: Any] = [:]) async throws -> (JSONValue, [String: String]) {
        let auth = fields.filter { ["MUSIC_U", "MUSIC_R_T", "__csrf"].contains($0.key) }
        let header = auth.merging(["os": "pc", "appver": "3.1.17.204416", "channel": "netease",
                                   "requestId": String(Int64(Date().timeIntervalSince1970 * 1000)) + "_0001"]) { old, _ in old }
        var parameters = payload
        parameters["header"] = header
        parameters["e_r"] = false
        let pathForDigest = "/api" + path
        let json = String(decoding: try JSONSerialization.data(withJSONObject: parameters), as: UTF8.self)
        let digest = Self.md5("nobody" + pathForDigest + "use" + json + "md5forencrypt")
        let data = Data([pathForDigest, json, digest].joined(separator: "-36cd479b6b5-").utf8)
        let key = Data("e82ckenh8dichen8".utf8)
        var encrypted = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = encrypted.count
        let status = encrypted.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding), keyBytes.baseAddress,
                            key.count, nil, input.baseAddress, data.count, output.baseAddress, capacity, &written)
                }
            }
        }
        guard status == kCCSuccess else { throw MusicProviderError.invalidResponse("NetEase request encryption") }
        let url = Self.neteaseOrigin + "/eapi" + path
        let response = try await request(url, headers: ["Cookie": Self.cookieHeader(header), "Referer": "https://music.163.com/",
                                                         "Content-Type": "application/x-www-form-urlencoded"],
                                         body: Self.form(["params": encrypted.prefix(written).map { String(format: "%02X", $0) }.joined()]))
        return (try self.json(response), Self.cookies(response, at: URL(string: url)!))
    }

    private func neteaseData(_ path: String, _ session: MusicAccountSession, payload: [String: Any] = [:]) async throws -> JSONValue {
        let (json, _) = try await neteaseRequest(path, fields: session.fields, payload: payload)
        if json["code"]?.int == 301 || json["code"]?.int == 401 { throw MusicProviderError.authRequired }
        guard json["code"]?.int == 200 else { throw MusicProviderError.invalidResponse("NetEase account code \(json["code"]?.int ?? -1)") }
        return json
    }

    func neteaseQR() async throws -> MusicAccountQRState {
        let (json, cookies) = try await neteaseRequest("/login/qrcode/unikey", payload: ["type": 3])
        guard let key = json["unikey"]?.string, !key.isEmpty else { throw MusicProviderError.invalidResponse("NetEase QR code") }
        return MusicAccountQRState(code: .address(MusicHTTP.url("https://music.163.com/login", [("codekey", key)])), key: key, fields: cookies)
    }

    func neteasePoll(_ state: MusicAccountQRState) async throws -> (MusicAccountPoll, MusicAccountQRState) {
        let (json, cookies) = try await neteaseRequest("/login/qrcode/client/login", fields: state.fields, payload: ["key": state.key, "type": 3])
        var next = state
        next.fields.merge(cookies) { _, new in new }
        switch json["code"]?.int {
        case 800: return (.expired, next)
        case 801: return (.waiting, next)
        case 802: return (.scanned, next)
        case 803:
            if let cookie = json["cookie"]?.string { next.fields.merge(Self.parseCookies(cookie)) { _, new in new } }
            return (.confirmed(try await neteaseAccount(next.fields)), next)
        default: throw MusicProviderError.invalidResponse("NetEase QR status")
        }
    }

    func neteaseAccount(_ fields: [String: String]) async throws -> [String: String] {
        guard fields["MUSIC_U"]?.isEmpty == false else { throw MusicProviderError.authRequired }
        let json = try await neteaseData("/nuser/account/get", MusicAccountSession(fields: fields))
        guard let id = json[path: "profile", "userId"]?.accountString else { throw MusicProviderError.authRequired }
        return fields.merging(["userid": id, "nickname": json[path: "profile", "nickname"]?.string ?? ""]) { _, new in new }
    }

    func neteasePlaylists(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        guard let uid = Int(session.userID) else { throw MusicProviderError.authRequired }
        var result: [MusicAccountPlaylist] = []
        var seen = Set<String>()
        for offset in stride(from: 0, to: 2_000, by: 100) {
            let json = try await neteaseData("/user/playlist", session, payload: ["uid": uid, "limit": 100, "offset": offset])
            guard let rows = json["playlist"]?.array else { throw MusicProviderError.invalidResponse("NetEase library") }
            result += rows.compactMap { row in
                guard let id = row["id"]?.accountString, let name = row["name"]?.string, seen.insert(id).inserted else { return nil }
                return MusicAccountPlaylist(id: id, name: name, artwork: Self.artwork(row["coverImgUrl"]?.string),
                                            count: row["trackCount"]?.int, collected: row["userId"]?.accountString.map { $0 != session.userID } ?? false)
            }
            if rows.count < 100 || json["more"]?.accountFlag == false { break }
        }
        return result
    }

    func neteaseTracks(_ feed: MusicAccountFeed, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        let items: [JSONValue]
        switch feed {
        case .kugou: throw MusicProviderError.noResource
        case .daily:
            items = try await neteaseData("/v3/discovery/recommend/songs", session)[path: "data", "dailySongs"]?.array ?? []
        case .radio:
            items = try await neteaseData("/v1/radio/get", session)["data"]?.array ?? []
        case .playlist(let playlist):
            guard let id = Int(playlist.id) else { throw MusicProviderError.noResource }
            let json = try await neteaseData("/v6/playlist/detail", session, payload: ["id": id, "n": MusicCollections.trackLimit, "s": 0])
            items = json[path: "playlist", "tracks"]?.array ?? []
        }
        return items.compactMap {
            var track = NeteaseMusicCatalog.track($0)
            track?.accountMedia = MusicAccountMedia(platform: .netease, owner: session.owner)
            return track
        }
    }

    func neteaseStream(_ id: String, _ quality: MusicAudioQuality, _ session: MusicAccountSession) async throws -> ResolvedMusicStream {
        guard Int64(id) != nil else { throw MusicProviderError.noResource }
        let level = switch quality { case .lossless: "lossless"; case .high: "exhigh"; case .standard: "standard" }
        let json = try await neteaseData("/song/enhance/player/url/v1", session, payload: ["ids": "[" + id + "]", "level": level, "encodeType": quality == .lossless ? "flac" : "mp3"])
        guard let stream = json["data"]?.array?.first, stream["code"]?.int == 200 else { throw MusicProviderError.noResource }
        if stream["freeTrialInfo"]?.object != nil { throw MusicProviderError.noResource }
        return ResolvedMusicStream(url: try Self.streamURL(stream["url"]?.string), headers: ["Referer": "https://music.163.com/"])
    }

    static func parseCookies(_ string: String) -> [String: String] {
        Dictionary(string.split(separator: ";").compactMap { item in
            let pair = item.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { return nil }
            return (pair[0].trimmingCharacters(in: .whitespaces), String(pair[1]))
        }, uniquingKeysWith: { _, new in new })
    }
}
