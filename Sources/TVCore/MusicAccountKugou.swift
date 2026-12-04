import Foundation
import Security

public enum MusicKugouFeed: Hashable, Sendable {
    case forYou, newSongs, hiddenGems, chart(MusicAccountPlaylist)
    case album(MusicCollection), artist(MusicKugouArtist)

    public var title: String {
        switch self {
        case .forYou: L10n.text("Songs for You")
        case .newSongs: L10n.text("New Song Releases")
        case .hiddenGems: L10n.text("Hidden Gems")
        case .chart(let chart): chart.name
        case .album(let album): album.title
        case .artist(let artist): artist.name
        }
    }
}

public struct MusicKugouArtist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artwork: URL?
}

public struct KugouSMSAccountOption: Identifiable, Sendable {
    public let id: String
    public let name: String
}

public enum KugouSMSResult: Sendable {
    case chooseAccount([KugouSMSAccountOption])
    case signedIn(MusicAccount)
}

public struct KugouSMSLogin: Sendable {
    fileprivate let client: MusicAccountClient
    fileprivate let mobile: String
    fileprivate let guid: String
    fileprivate let mid: String
    fileprivate let mac: String
    fileprivate let device: String
    fileprivate let dfid: String

    public func confirm(code: String, account: KugouSMSAccountOption? = nil) async throws -> KugouSMSResult {
        try await client.confirmKugouSMS(self, code: code, account: account)
    }
}

public enum KugouSMSError: LocalizedError, Equatable, Sendable {
    case invalidPhone, invalidCode, rejected, accountMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidPhone: L10n.text("Enter an 11-digit mainland China mobile number.")
        case .invalidCode: L10n.text("The verification code is incorrect or expired.")
        case .rejected: L10n.text("Kugou could not complete phone sign-in. You can sign in with a QR code.")
        case .accountMismatch: L10n.text("Kugou did not sign in to the account you selected.")
        }
    }
}

extension MusicAccountClient {
    private static let kugouConceptSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let kugouMobileSalt = "OIlwieks28dk2k092lksi2UIkp"
    private static let kugouWebSalt = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"

    private func kugouRequest(_ path: String, session: MusicAccountSession? = nil, mid: String? = nil,
                              query: [String: String] = [:], payload: [String: Any]? = nil,
                              router: String? = nil, web: Bool = false, mobile: Bool = false, post: Bool = false,
                              origin: String? = nil, extraHeaders: [String: String] = [:]) async throws -> JSONValue {
        let identity = mid ?? session?.fields["KUGOU_API_MID"] ?? session?.fields["mid"] ?? session.map { Self.kugouMID($0.userID) } ?? "-"
        let dfid = session?.fields["dfid"] ?? session?.fields["DFID"] ?? "-"
        var parameters = ["appid": mobile ? "1005" : "3116", "clientver": mobile ? "20489" : "11440",
                          "clienttime": String(Int(Date().timeIntervalSince1970)), "uuid": "-", "dfid": dfid, "mid": identity]
        var cookies = ["KUGOU_API_MID": identity, "dfid": dfid]
        if let session {
            for (key, value) in ["userid": session.userID, "token": session.token] { parameters[key] = value; cookies[key] = value }
            if let vip = session.fields["vipType"] ?? session.fields["vip_type"] { cookies["vipType"] = vip; cookies["viptype"] = vip }
        }
        parameters.merge(query) { _, new in new }
        let body = try payload.map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        let salt = web ? Self.kugouWebSalt : mobile ? Self.kugouMobileSalt : Self.kugouConceptSalt
        let ordered = parameters.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined()
        parameters["signature"] = Self.md5(salt + ordered + (body.map { String(decoding: $0, as: UTF8.self) } ?? "") + salt)
        let root = origin ?? (web ? "https://login-user.kugou.com" : "https://gateway.kugou.com")
        var headers = ["mid": identity, "dfid": dfid, "kg-rc": "1", "kg-thash": "5d816a0",
                       "kg-rec": "1", "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F", "clienttime": parameters["clienttime"] ?? "",
                       "User-Agent": web ? MusicHTTP.userAgent : "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi"]
        headers["x-router"] = router
        if session != nil { headers["Cookie"] = Self.cookieHeader(cookies) }
        if body != nil { headers["Content-Type"] = "application/json" }
        headers.merge(extraHeaders) { _, new in new }
        return try await json(request(root + path, query: parameters.map { ($0.key, $0.value) }, headers: headers, body: body ?? (post ? Data() : nil)))
    }

    static func kugouMID(_ seed: String) -> String {
        let hex = md5(seed)
        return UInt64(hex.prefix(15), radix: 16).map(String.init) ?? hex
    }

    public func sendKugouSMS(to phone: String) async throws -> KugouSMSLogin {
        let mobile = phone.filter { !" ()-.".contains($0) && !$0.isWhitespace }
        guard mobile.count == 11, mobile.first == "1", Self.kugouSMSDigits(mobile) else { throw KugouSMSError.invalidPhone }
        let guid = UUID().uuidString
        let attempt = KugouSMSLogin(client: self, mobile: mobile, guid: guid, mid: Self.kugouMID(guid),
                                    mac: Self.kugouSMSRandom(12), device: Self.kugouSMSRandom(16), dfid: Self.kugouSMSRandom(24))
        let json = try await kugouRequest("/v7/send_mobile_code", mid: attempt.mid,
            payload: ["businessid": 5, "mobile": mobile, "plat": 3], router: "login-user.kugou.com",
            origin: "https://login-user.kugou.com")
        try Task.checkCancellation()
        guard json["status"]?.int == 1 else { throw KugouSMSError.rejected }
        return attempt
    }

    fileprivate func confirmKugouSMS(_ attempt: KugouSMSLogin, code: String, account: KugouSMSAccountOption?) async throws -> KugouSMSResult {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(code.count), Self.kugouSMSDigits(code) else { throw KugouSMSError.invalidCode }
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        let seed = Self.kugouSMSRandom(16).lowercased()
        let key = Self.md5(seed)
        let iv = String(key.suffix(16))
        let input = try JSONSerialization.data(withJSONObject: ["mobile": attempt.mobile, "code": code])
        let envelope = try JSONSerialization.data(withJSONObject: ["clienttime_ms": time, "key": seed])
        let maskedMobile = String(attempt.mobile.prefix(2)) + "*****" + String(attempt.mobile.suffix(1))
        let deviceInfo = "\(attempt.guid)|0f607264fc6318a92b9e13c65db7cd3c|\(attempt.mac)|\(attempt.device)|\(time)"
        let t1 = try Self.kugouSMSAES(Data("|\(time)".utf8), key: "5e4ef500e9597fe004bd09a46d8add98", iv: "04bd09a46d8add98")
        let t2 = try Self.kugouSMSAES(Data(deviceInfo.utf8), key: "fd14b35e3f81af3817a20ae7adae7020", iv: "17a20ae7adae7020")
        var payload: [String: Any] = [
            "plat": 1, "support_multi": 1, "t1": t1, "t2": t2, "clienttime_ms": time, "mobile": maskedMobile,
            "key": Self.md5("3116" + Self.kugouConceptSalt + "11440" + String(time)),
            "pk": try Self.kugouSMSWrap(envelope), "params": try Self.kugouSMSAES(input, key: key, iv: iv),
            "dfid": attempt.dfid, "dev": attempt.device, "gitversion": "5f0b7c4",
        ]
        if let account { payload["userid"] = account.id }
        let json = try await kugouRequest("/v7/login_by_verifycode", mid: attempt.mid, payload: payload,
            router: "loginserviceretry.kugou.com", origin: "https://loginserviceretry.kugou.com",
            extraHeaders: ["support-calm": "1", "User-Agent": "Android16-1070-11440-130-0-LOGIN-wifi"])
        try Task.checkCancellation()
        let data = json["data"] ?? json
        var seen = Set<String>()
        let choices = (data["info_list"]?.array ?? []).compactMap { item -> KugouSMSAccountOption? in
            guard let id = item.accountValue("userid", "user_id", "userId"), Self.kugouSMSDigits(id), id != "0",
                  seen.insert(id).inserted else { return nil }
            return KugouSMSAccountOption(id: id, name: item.accountValue("nickname", "username") ?? id)
        }
        if !choices.isEmpty, account == nil { return .chooseAccount(choices) }
        guard json["status"]?.int == 1 else { throw KugouSMSError.rejected }
        let fields = try Self.kugouSMSCredentials(data, key: key, iv: iv)
        guard let uid = fields.accountValue("userid", "user_id", "userId", "uid"), let token = fields.accountValue("token") else {
            throw KugouSMSError.rejected
        }
        if let account, uid != account.id { throw KugouSMSError.accountMismatch }
        try Task.checkCancellation()
        return .signedIn(try save([
            "userid": uid, "token": token, "KUGOU_API_MID": attempt.mid,
            "dfid": fields.accountValue("dfid") ?? attempt.dfid,
            "nickname": fields.accountValue("nickname", "username") ?? account?.name ?? "",
            "vipType": fields.accountValue("vip_type", "vipType") ?? "0",
        ], for: .kugou))
    }

    /// The ciphertext contains either a token or a JSON object with the signed-in fields.
    static func kugouSMSCredentials(_ response: JSONValue, key: String, iv: String) throws -> JSONValue {
        guard let secure = response["secu_params"]?.accountString else { return response }
        guard let body = Data(hex: secure), !body.isEmpty,
              let decrypted = try? ScriptCrypto.aes(encrypt: false, ecb: false, padding: true,
                                                     key: Data(key.utf8), iv: Data(iv.utf8), data: body),
              let text = String(data: decrypted, encoding: .utf8), !text.isEmpty else { throw KugouSMSError.rejected }
        var fields = response.object ?? [:]
        if let extras = try? JSONDecoder().decode([String: JSONValue].self, from: decrypted) {
            fields.merge(extras) { _, new in new }
        } else {
            fields["token"] = (try? JSONDecoder().decode(String.self, from: decrypted)).map(JSONValue.string) ?? .string(text)
        }
        return .object(fields)
    }

    private static func kugouSMSAES(_ data: Data, key: String, iv: String) throws -> String {
        let ciphertext = try ScriptCrypto.aes(encrypt: true, ecb: false, padding: true, key: Data(key.utf8), iv: Data(iv.utf8), data: data)
        return ciphertext.map { String(format: "%02x", $0) }.joined()
    }

    private static func kugouSMSWrap(_ data: Data) throws -> String {
        // Kugou Concept's public key and right-padded RSA envelope for the SMS exchange.
        let encodedKey = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB"
        guard let der = Data(base64Encoded: encodedKey) else { throw KugouSMSError.rejected }
        let pkcs = try ScriptCrypto.subjectPublicKey(der)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(pkcs as CFData, attributes as CFDictionary, nil),
              data.count <= SecKeyGetBlockSize(key),
              let wrapped = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw,
                                                       (data + Data(count: SecKeyGetBlockSize(key) - data.count)) as CFData, nil) else {
            throw KugouSMSError.rejected
        }
        return (wrapped as Data).map { String(format: "%02X", $0) }.joined()
    }

    private static func kugouSMSRandom(_ length: Int) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String((0..<length).map { _ in alphabet[Int.random(in: alphabet.indices)] })
    }

    private static func kugouSMSDigits(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    func kugouQR() async throws -> MusicAccountQRState {
        let mid = Self.kugouMID(UUID().uuidString)
        let json = try await kugouRequest("/v2/qrcode", mid: mid, query: [
            "appid": "1001", "type": "1", "plat": "4", "srcappid": "2919",
            "qrcode_txt": "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=3116&",
        ], router: "login-user.kugou.com", web: true)
        let data = json["data"] ?? json
        guard let key = data.accountValue("qrcode", "key") else { throw MusicProviderError.invalidResponse("Kugou QR code") }
        let address = MusicHTTP.url("https://h5.kugou.com/apps/loginQRCode/html/index.html", [("qrcode", key)])
        return MusicAccountQRState(code: .address(address), key: key, fields: ["KUGOU_API_MID": mid])
    }

    func kugouPoll(_ state: MusicAccountQRState) async throws -> MusicAccountPoll {
        let json = try await kugouRequest("/v2/get_userinfo_qrcode", mid: state.fields["KUGOU_API_MID"],
                                          query: ["plat": "4", "srcappid": "2919", "qrcode": state.key],
                                          router: "login-user.kugou.com", web: true)
        let data = json["data"] ?? json
        guard let uid = data.accountValue("userid", "user_id", "uid", "kugooid"),
              let token = data.accountValue("token", "user_token", "access_token") else {
            switch data["status"]?.int ?? json["status"]?.int {
            case 2: return .scanned
            case 3: return .expired
            default: return .waiting
            }
        }
        return .confirmed(state.fields.merging(["userid": uid, "token": token, "nickname": data.accountValue("nickname", "username", "nick") ?? "",
                                               "vipType": data.accountValue("vip_type", "vipType", "viptype") ?? "0"]) { _, new in new })
    }

    func kugouPlaylists(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        var lists: [MusicAccountPlaylist] = []
        var seen = Set<String>()
        for page in 1...10 {
            let query = ["total_ver": "979", "type": "2", "page": String(page), "pagesize": "200"]
            let json = try await kugouRequest("/v7/get_all_list", session: session, query: query,
                                              payload: ["total_ver": 979, "type": 2, "page": page, "pagesize": 200,
                                                        "userid": Int(session.userID) ?? 0, "token": session.token],
                                              router: "cloudlist.service.kugou.com")
            try Self.kugouCheck(json)
            let rows = json.accountRows(["lists", "list", "info", "data", "listinfo", "collection_list", "playlist"])
            let pageLists = rows.compactMap(Self.kugouPlaylist).filter { seen.insert($0.id).inserted }
            lists += pageLists
            if rows.count < 200 || pageLists.isEmpty { break }
        }
        return lists
    }

    static func kugouPlaylist(_ row: JSONValue) -> MusicAccountPlaylist? {
        guard let id = row.accountValue("listid", "id", "specialid", "global_collection_id"), id != "0",
              let name = row.accountValue("name", "listname", "list_name", "specialname", "title") else { return nil }
        let cover = row.accountValue("pic", "img", "cover", "sizable_cover", "list_pic", "imgurl")?.replacingOccurrences(of: "{size}", with: "300")
        let reference = [row.accountValue("list_create_gid", "create_gid"),
                         row.accountValue("global_collection_id", "collection_id", "gid")]
            .compactMap { $0 }.first { $0.hasPrefix("collection_") }
        return MusicAccountPlaylist(id: id, name: name, artwork: artwork(cover),
                                    count: row.accountValue("count", "song_count", "total", "file_count", "songcount").flatMap(Int.init),
                                    collected: row["type"]?.int == 1, reference: reference)
    }

    func kugouRecommendations() async throws -> [MusicAccountPlaylist] {
        let response = try await request("https://m.kugou.com/plist/index", query: [("json", "true"), ("page", "1")])
        let data = try json(response)
        guard let rows = data[path: "plist", "list", "info"]?.array else {
            throw MusicProviderError.invalidResponse("Kugou playlist directory")
        }
        return rows.compactMap { row in
            guard let id = row.accountValue("specialid"), let list = Self.kugouPlaylist(row) else { return nil }
            let reference = row.accountValue("global_specialid", "global_collection_id")
            return MusicAccountPlaylist(id: id, name: list.name, artwork: list.artwork, count: list.count, reference: reference)
        }
    }

    func kugouChartDirectory() async throws -> [MusicAccountPlaylist] {
        let json = try json(await request("https://m.kugou.com/rank/list", query: [("json", "true")]))
        guard let rows = json[path: "rank", "list"]?.array else {
            throw MusicProviderError.invalidResponse("Kugou chart directory")
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row.accountValue("rankid"), Int(id) ?? 0 > 0, seen.insert(id).inserted,
                  let name = row.accountValue("rankname") else { return nil }
            let cover = row.accountValue("album_img_9", "img_9", "imgurl")?.replacingOccurrences(of: "{size}", with: "300")
            return MusicAccountPlaylist(id: id, name: name, artwork: Self.artwork(cover))
        }
    }

    func kugouAlbumDirectory() async throws -> [MusicCollection] {
        let json = try await kugouRequest("/musicadservice/v1/mobile_newalbum_sp",
            payload: ["apiver": 20, "page": 1, "pagesize": 30, "withpriv": 1], mobile: true)
        try Self.kugouCheck(json)
        let regions = ["chn", "eur", "jpn", "kor"].compactMap { json[path: "data", $0]?.array }
        guard !regions.isEmpty else { throw MusicProviderError.invalidResponse("Kugou new albums") }
        var albums: [MusicCollection] = []
        var seen = Set<String>()
        // The endpoint returns a fixed list per region. Interleave the lists for the home preview.
        for index in 0..<(regions.map(\.count).max() ?? 0) {
            for region in regions where index < region.count {
                let row = region[index]
                guard let id = row["albumid"]?.accountString, Int64(id) ?? 0 > 0,
                      let title = row["albumname"]?.string.map(MusicText.plain), !title.isEmpty,
                      seen.insert(id).inserted else { continue }
                albums.append(MusicCollection(kind: .album, platform: .kugou, collectionID: id, title: title,
                    subtitle: row["singername"]?.string.map(MusicText.plain),
                    artwork: Self.artwork(row["imgurl"]?.string?.replacingOccurrences(of: "{size}", with: "400")),
                    trackCount: row["songcount"]?.int))
            }
        }
        return albums
    }

    func kugouArtistDirectory() async throws -> [MusicKugouArtist] {
        let json = try await kugouRequest("/ocean/v6/singer/list", query: ["musician": "0", "sextype": "0", "showtype": "2",
            "type": "0", "hotsize": "100", "sort": "1", "filtrate": "0", "pagesize": "30", "page": "1"], mobile: true)
        try Self.kugouCheck(json)
        guard let groups = json[path: "data", "info"]?.array else {
            throw MusicProviderError.invalidResponse("Kugou recommended artists")
        }
        var seen = Set<String>()
        return (groups.first?["singer"]?.array ?? []).compactMap { row in
            guard let id = row["singerid"]?.accountString, Int64(id) ?? 0 > 0,
                  let name = row["singername"]?.string.map(MusicText.plain), !name.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let picture = row["imgurl"]?.string?.replacingOccurrences(of: "{size}", with: "400")
            return MusicKugouArtist(id: id, name: name, artwork: Self.artwork(picture))
        }
    }

    private static func kugouCheck(_ json: JSONValue) throws {
        let code = json["error_code"]?.int ?? json["errcode"]?.int ?? json["code"]?.int ?? 0
        if [20018, 20010, 20003, 401, 403].contains(code) { throw MusicProviderError.authRequired }
        guard [0, 200].contains(code), json["status"]?.int != 0 else {
            throw MusicProviderError.invalidResponse("Kugou account code \(code)")
        }
    }

    func kugouTracks(_ feed: MusicAccountFeed, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        switch feed {
        case .daily:
            return try await kugouFeedTracks(session) { mobile in
                try await kugouRequest("/everyday_song_recommend", session: session, query: ["platform": "ios"],
                                       router: "everydayrec.service.kugou.com", mobile: mobile, post: true)
            }
        case .radio:
            let milliseconds = Int64(Date().timeIntervalSince1970 * 1000)
            let mid = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
            let tracks = try await kugouFeedTracks(session) { mobile in
                let appID = mobile ? "1005" : "3116"
                let version = mobile ? "20489" : "11440"
                let salt = mobile ? Self.kugouMobileSalt : Self.kugouConceptSalt
                return try await kugouRequest("/v2/personal_recommend", session: session,
                    payload: ["appid": appID, "clienttime": milliseconds, "mid": mid, "action": "play",
                              "recommend_source_locked": 0, "song_pool_id": 0, "callerid": 0, "m_type": 1, "platform": "ios",
                              "area_code": 1, "remain_songcnt": 0, "clientver": version, "is_overplay": 0, "mode": "normal",
                              "fakem": "ca981cfc583a4c37f28d2d49000013c16a0a", "userid": Int(session.userID) ?? 0,
                              "kguid": Int(session.userID) ?? 0, "token": session.token,
                              "vip_type": Int(session.fields["vipType"] ?? session.fields["vip_type"] ?? "") ?? 0,
                              "key": Self.md5(appID + salt + version + String(milliseconds))],
                    router: "persnfm.service.kugou.com", mobile: mobile)
            }
            if !tracks.isEmpty { return tracks }
            // Personal radio occasionally has no batch for a signed-in listener.
            return Array(try await kugouTracks(.daily, session).prefix(12))
        case .playlist(let playlist):
            return try await kugouPlaylistTracks(playlist, session)
        case .kugou(.forYou):
            return try await kugouCard(1, session: session)
        case .kugou(.hiddenGems):
            return try await kugouCard(4, session: session)
        case .kugou(.newSongs):
            let json = try await kugouRequest("/musicadservice/container/v1/newsong_publish", session: session,
                payload: ["rank_id": 21608, "userid": Int(session.userID) ?? 0, "page": 1, "pagesize": 30, "tags": []],
                mobile: true)
            try Self.kugouCheck(json)
            return Self.kugouSongs(json, session: session)
        case .kugou(.chart(let chart)):
            return try await kugouChartTracks(chart, session: session)
        case .kugou(.album(let album)):
            return try await kugouAlbumTracks(album, session: session)
        case .kugou(.artist(let artist)):
            return try await kugouArtistTracks(artist, session: session)
        }
    }

    private func kugouFeedTracks(_ session: MusicAccountSession, request: (Bool) async throws -> JSONValue) async throws -> [MusicTrack] {
        // QR and SMS accounts can be tied to different app identities.
        var firstError: (any Error)?
        var hasValidResponse = false
        for mobile in [true, false] {
            try Task.checkCancellation()
            do {
                let json = try await request(mobile)
                try Self.kugouCheck(json)
                hasValidResponse = true
                let tracks = Self.kugouSongs(json, session: session)
                if !tracks.isEmpty { return tracks }
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
        }
        if !hasValidResponse, let firstError { throw firstError }
        return []
    }

    private func kugouCard(_ card: Int, session: MusicAccountSession) async throws -> [MusicTrack] {
        let milliseconds = Int64(Date().timeIntervalSince1970 * 1000)
        let mid = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
        let device = "60f7ebf1f812edbac3c63a7310001701760f"
        let json = try await kugouRequest("/singlecardrec.service/v1/single_card_recommend", session: session,
            query: ["card_id": String(card), "fakem": device, "area_code": "1", "platform": "ios"],
            payload: ["appid": 1005, "clientver": 20489, "platform": "android", "clienttime": milliseconds,
                      "userid": Int(session.userID) ?? 0, "key": Self.md5("1005" + Self.kugouMobileSalt + "20489" + String(milliseconds)),
                      "fakem": device, "area_code": 1, "mid": mid, "uuid": "-", "client_playlist": [],
                      "u_info": "a0c35cd40af564444b5584c2754dedec"],
            mobile: true)
        try Self.kugouCheck(json)
        return Self.kugouSongs(json, session: session)
    }

    private func kugouChartTracks(_ chart: MusicAccountPlaylist, session: MusicAccountSession) async throws -> [MusicTrack] {
        var tracks: [MusicTrack] = []
        var seen = Set<String>()
        for page in 1...4 {
            let json = try json(await request("https://m.kugou.com/rank/info",
                query: [("rankid", chart.id), ("json", "true"), ("page", String(page)), ("pagesize", "30")]))
            guard let rows = json[path: "songs", "list"]?.array else {
                throw MusicProviderError.invalidResponse("Kugou chart tracks")
            }
            let new = rows.compactMap { Self.kugouSong($0, session) }.filter { seen.insert($0.id).inserted }
            tracks += new
            if rows.count < 30 || new.isEmpty { break }
        }
        return tracks
    }

    private func kugouAlbumTracks(_ album: MusicCollection, session: MusicAccountSession) async throws -> [MusicTrack] {
        guard album.platform == .kugou, album.kind == .album, let id = Int64(album.collectionID), id > 0 else {
            throw MusicProviderError.noResource
        }
        let size = 30
        var tracks: [MusicTrack] = []
        var seen = Set<String>()
        for page in 1...((MusicCollections.trackLimit + size - 1) / size) {
            try Task.checkCancellation()
            let json = try await kugouRequest("/v1/album_audio/lite",
                payload: ["album_id": id, "is_buy": "", "page": page, "pagesize": size],
                router: "openapi.kugou.com", mobile: true, extraHeaders: ["kg-tid": "255"])
            try Self.kugouCheck(json)
            guard let rows = json[path: "data", "songs"]?.array else {
                throw MusicProviderError.invalidResponse("Kugou album tracks")
            }
            let new = rows.compactMap { row -> MusicTrack? in
                guard var fields = row["base"]?.object, fields["album_id"]?.string == album.collectionID,
                      let audio = row["audio_info"]?.object else { return nil }
                fields.merge(audio) { original, _ in original }
                if let hash = Self.kugouHash(audio["hash_128"]?.string) { fields["hash"] = .string(hash) }
                fields["album_info"] = row["album_info"]
                fields["album_name"] = .string(album.title)
                fields["cover"] = album.artwork.map { .string($0.absoluteString) }
                fields["trans_param"] = row["trans_param"]
                return Self.kugouSong(.object(fields), session)
            }.filter { seen.insert($0.id).inserted }
            tracks += new
            let total = json[path: "data", "total"]?.int ?? 0
            if rows.count < size || new.isEmpty || (total > 0 && page * size >= total) { break }
        }
        return Array(tracks.prefix(MusicCollections.trackLimit))
    }

    private func kugouArtistTracks(_ artist: MusicKugouArtist, session: MusicAccountSession) async throws -> [MusicTrack] {
        let size = 30
        var tracks: [MusicTrack] = []
        var seen = Set<String>()
        for page in 1...4 {
            try Task.checkCancellation()
            let json = try await kugouRequest("/openapi/kmr/v2/audio_group/author",
                query: ["author_id": artist.id, "area_code": "all", "sort": "1", "page": String(page), "pagesize": String(size),
                        "replace_api_version": "1", "mvdata_need": "1", "show_audio_honor": "1", "show_audio_tag": "1", "replace_need": "1"],
                mobile: true, extraHeaders: ["kg-tid": "36"])
            try Self.kugouCheck(json)
            guard let rows = json[path: "data", "songs"]?.array else {
                throw MusicProviderError.invalidResponse("Kugou artist tracks")
            }
            let new = rows.compactMap { Self.kugouSong($0, session) }.filter { seen.insert($0.id).inserted }
            tracks += new
            let total = json[path: "data", "total"]?.int ?? 0
            if rows.count < size || new.isEmpty || (total > 0 && page * size >= total) { break }
        }
        return tracks
    }

    private func kugouPlaylistTracks(_ playlist: MusicAccountPlaylist, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        let publicReference = playlist.reference.flatMap { $0.hasPrefix("collection_") ? $0 : nil }
        if playlist.isRecommendation && publicReference == nil {
            return try await kugouWebPlaylistTracks(playlist, session)
        }
        do {
            return try await kugouCloudPlaylistTracks(playlist, session, publicReference: publicReference)
        } catch {
            try Task.checkCancellation()
            guard playlist.isRecommendation else { throw error }
            return try await kugouWebPlaylistTracks(playlist, session)
        }
    }

    private func kugouWebPlaylistTracks(_ playlist: MusicAccountPlaylist, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        guard let id = Int(playlist.id), id > 0 else { throw MusicProviderError.noResource }
        let response = try await request("https://www.kugou.com/yy/special/single/\(id).html")
        guard let rows = Self.kugouPublicPlaylistRows(response.body) else {
            throw MusicProviderError.invalidResponse("Kugou public playlist tracks")
        }
        return rows.compactMap { Self.kugouSong($0, session) }
    }

    private func kugouCloudPlaylistTracks(_ playlist: MusicAccountPlaylist, _ session: MusicAccountSession,
                                         publicReference: String?) async throws -> [MusicTrack] {
        var result: [MusicTrack] = []
        var seen = Set<String>()
        let size = 200
        var page = 1
        while true {
            try Task.checkCancellation()
            let json: JSONValue
            if (playlist.collected || playlist.isRecommendation), let reference = publicReference {
                json = try await kugouRequest("/pubsongs/v2/get_other_list_file_nofilt", session: session,
                    query: ["global_collection_id": reference, "begin_idx": String((page - 1) * size), "pagesize": String(size),
                            "area_code": "1", "plat": "1", "type": "1", "mode": "1", "personal_switch": "1",
                            "extend_fields": "abtags,hot_cmt,popularization"],
                    mobile: true)
            } else {
                json = try await kugouRequest("/v4/get_list_all_file", session: session,
                    query: ["listid": playlist.id, "page": String(page), "pagesize": String(size)],
                    payload: ["listid": playlist.id, "page": page, "pagesize": size, "area_code": 1, "allplatform": 1,
                              "show_cover": 1, "type": 0, "userid": Int(session.userID) ?? 0, "token": session.token],
                    router: "cloudlist.service.kugou.com")
            }
            try Self.kugouCheck(json)
            let rows = json[path: "data", "songs"]?.array ?? json.accountRows(["songs", "song_list", "songlist", "list", "info", "files", "data"])
            let ordered = rows.enumerated().sorted {
                let a = $0.element["fsort"]?.int ?? $0.offset
                let b = $1.element["fsort"]?.int ?? $1.offset
                return a == b ? $0.offset < $1.offset : a < b
            }
            let tracks = ordered.flatMap { Self.kugouSongs($0.element, session: session) }.filter { seen.insert($0.id).inserted }
            result += tracks
            let total = (json[path: "data", "count"]?.string).flatMap(Int.init)
            if tracks.isEmpty || (total.map { page * size >= $0 } ?? (rows.count < size)) { break }
            page += 1
        }
        return result
    }

    private static func kugouPublicPlaylistRows(_ body: Data) -> [JSONValue]? {
        let document = String(decoding: body, as: UTF8.self)
        guard let marker = document.range(of: #"\bdata\s*=\s*(?=\[)"#, options: .regularExpression) else { return nil }
        let bytes = document[marker.upperBound...].utf8
        var depth = 0
        var quoted = false
        var escaped = false
        for index in bytes.indices {
            let byte = bytes[index]
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 {
                quoted = true
            } else if byte == 91 {
                depth += 1
            } else if byte == 93 {
                depth -= 1
                if depth == 0 { return try? JSONDecoder().decode([JSONValue].self, from: Data(bytes[...index])) }
            }
        }
        return nil
    }

    private static func kugouSongs(_ node: JSONValue, session: MusicAccountSession, depth: Int = 0) -> [MusicTrack] {
        guard depth < 10 else { return [] }
        if let rows = node.array {
            return rows.flatMap { kugouSongs($0, session: session, depth: depth + 1) }
        }
        if let track = kugouSong(node, session) { return [track] }
        return ["data", "songs", "song_list", "songlist", "song", "recommend_song", "recommend", "recommend_list",
                "personal_fm", "list", "lists", "info", "audio", "audio_info", "song_info", "result"].compactMap { node[$0] }
            .flatMap { kugouSongs($0, session: session, depth: depth + 1) }
    }

    static func kugouSong(_ source: JSONValue, _ session: MusicAccountSession) -> MusicTrack? {
        guard var fields = source.object else { return nil }
        for key in ["audio_info", "song_info", "audio", "audioInfo", "album_audio_info", "resource"] {
            if let nested = source[key]?.object { fields.merge(nested) { old, _ in old } }
        }
        let row = JSONValue.object(fields)
        let file = MusicText.plain(row.accountValue("filename", "FileName", "name") ?? "")
        let split = file.components(separatedBy: " - ")
        let standalone = row.accountValue("SongName", "OriSongName", "songname", "song_name", "audio_name", "title").map(MusicText.plain)
        let title = standalone.flatMap { $0.isEmpty || $0 == file ? nil : $0 }
            ?? (split.count > 1 ? split.dropFirst().joined(separator: " - ") : file)
        let authorRows = row["singerinfo"]?.array ?? row["authors"]?.array ?? row["singers"]?.array ?? []
        let namedAuthors = authorRows.compactMap { $0.accountValue("name", "author_name", "singername", "singer_name") }
        let artistLine = row.accountValue("SingerName", "singername", "singer_name", "author_name", "artist", "h5_author_name", "singer")
        let artists = artistLine?.components(separatedBy: CharacterSet(charactersIn: "/、;；"))
            ?? (namedAuthors.isEmpty && split.count > 1 ? [split[0]] : namedAuthors)
        let audio = row.accountValue("AlbumAudioID", "album_audio_id", "albumAudioId", "MixSongID", "mixsongid", "mix_song_id", "audio_id", "songid")
            .flatMap { Int64($0).flatMap { $0 > 0 ? String($0) : nil } }
        let hash = kugouHash(row.accountValue("FileHash", "Hash", "hash", "file_hash", "filehash", "128hash", "audio_hash"))
            ?? kugouHash(row["hash_128"]?.string)
            ?? kugouHash(row[path: "trans_param", "ogg_128_hash"]?.string)
            ?? kugouHash(row.accountValue("320hash", "HQFileHash", "sqhash", "SQFileHash", "flac_hash"))
        guard let id = hash ?? audio else { return nil }
        let cover = row.accountValue("Image", "ImageUrl", "AlbumImg", "pic", "img", "cover", "album_sizable_cover", "sizable_cover")
            ?? row[path: "album_info", "cover"]?.accountString
            ?? row[path: "trans_param", "union_cover"]?.string
        let duration = ["Duration", "duration", "timelength", "timeLen", "time_length", "interval"]
            .lazy.compactMap { row[$0]?.double ?? row[$0]?.string.flatMap(Double.init) }.first
        return song(.kugou, session: session, id: id, title: title, artists: artists.map(MusicText.plain).filter { !$0.isEmpty },
                    album: row.accountValue("AlbumName", "album_name", "albumname", "album")
                        ?? row[path: "album_info", "album_name"]?.accountString ?? row[path: "albuminfo", "name"]?.string,
                    duration: duration.map { $0 > 1000 ? $0 / 1000 : $0 },
                    artwork: artwork(cover?.replacingOccurrences(of: "{size}", with: "300")),
                    secondaryID: audio, albumID: row.accountValue("AlbumID", "album_id", "albumid", "albumId"))
    }

    private static func kugouHash(_ value: String?) -> String? {
        guard let hash = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), hash.utf8.count == 32,
              hash.allSatisfy(\.isHexDigit), hash.contains(where: { $0 != "0" }) else { return nil }
        return hash
    }

    func kugouStream(_ id: String, _ media: MusicAccountMedia?, _ quality: MusicAudioQuality, _ session: MusicAccountSession,
                     track: MusicTrack? = nil) async throws -> ResolvedMusicStream {
        let hash = Self.kugouHash(id)
        var firstError: (any Error)?
        if let hash {
            do { return try await kugouPlayback(hash, media: media, quality: quality, session: session) }
            catch {
                try Task.checkCancellation()
                firstError = error
            }
        }
        if let track, let fresh = try? await kugouRefreshTrack(track, media: media, session: session),
           let id = Self.kugouHash(fresh.ids[.kugou]),
           id != hash || fresh.accountMedia?.secondaryID != media?.secondaryID || fresh.accountMedia?.albumID != media?.albumID {
            return try await kugouPlayback(id, media: fresh.accountMedia, quality: quality, session: session)
        }
        try Task.checkCancellation()
        throw firstError ?? MusicProviderError.noResource
    }

    private func kugouRefreshTrack(_ track: MusicTrack, media: MusicAccountMedia?, session: MusicAccountSession) async throws -> MusicTrack? {
        let query = ([track.title] + track.artists).joined(separator: " ")
        let json = try await kugouRequest("/v2/search/song", session: session,
            query: ["keyword": query, "area_code": "1", "dopicfull": "1", "page": "1", "pagesize": "10", "platform": "AndroidFilter"],
            router: "complexsearch.kugou.com", mobile: true)
        try Self.kugouCheck(json)
        let candidates = Self.kugouSongs(json, session: session).filter { Self.kugouHash($0.ids[.kugou]) != nil }
        if let audio = media?.secondaryID, let match = candidates.first(where: { $0.accountMedia?.secondaryID == audio }) { return match }
        return candidates.first { MusicMatching.sameRecording(track, $0) != nil }
    }

    private func kugouPlayback(_ hash: String, media: MusicAccountMedia?, quality: MusicAudioQuality,
                               session: MusicAccountSession) async throws -> ResolvedMusicStream {
        var firstError: (any Error)?
        for mobile in [false, true] {
            try Task.checkCancellation()
            do {
                let response = try await kugouTracker(hash, media: media, quality: quality, session: session, mobile: mobile)
                return try Self.kugouPlaybackResult(response)
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
        }
        let mid = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
        let dfid = session.fields["dfid"] ?? session.fields["DFID"] ?? "-"
        let cookies = Self.cookieHeader(["KUGOU_API_MID": mid, "dfid": dfid, "userid": session.userID, "token": session.token])
        do {
            let response = try await request("https://wwwapi.kugou.com/yy/index.php",
                query: [("r", "play/getdata"), ("hash", hash.uppercased()), ("appid", "1014"), ("platid", "4"),
                        ("mid", mid), ("dfid", dfid), ("userid", session.userID), ("token", session.token),
                        ("album_id", media?.albumID ?? "0"), ("album_audio_id", media?.secondaryID ?? "0")],
                headers: ["Referer": "https://www.kugou.com/", "Cookie": cookies])
            return try Self.kugouPlaybackResult(json(response))
        } catch {
            try Task.checkCancellation()
            throw firstError ?? error
        }
    }

    private func kugouTracker(_ hash: String, media: MusicAccountMedia?, quality: MusicAudioQuality,
                              session: MusicAccountSession, mobile: Bool) async throws -> JSONValue {
        let mid = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
        let tier = switch quality { case .lossless: "flac"; case .high: "320"; case .standard: "128" }
        let appID = mobile ? "1005" : "3116"
        let salt = mobile ? "57ae12eb6890223e355ccfcb74edf70d" : "185672dd44712f60bb1736df5a377e82"
        return try await kugouRequest("/v5/url", session: session,
            query: ["album_id": media?.albumID ?? "0", "area_code": "1", "hash": hash, "ssa_flag": "is_fromtrack",
                    "version": "11430", "quality": tier, "IsFreePart": "0", "behavior": "play", "pid": mobile ? "2" : "411",
                    "pidversion": "3001", "cmd": "26", "page_id": mobile ? "151369488" : "967177915",
                    "ppage_id": mobile ? "463467626,350369493,788954147" : "356753938,823673182,967485191", "cdnBackup": "1",
                    "module": "", "clientver": "11430", "album_audio_id": media?.secondaryID ?? "0",
                    "key": Self.md5(hash + salt + appID + mid + session.userID)],
            router: "trackercdn.kugou.com", mobile: mobile)
    }

    private static func kugouPlaybackResult(_ json: JSONValue) throws -> ResolvedMusicStream {
        try kugouCheck(json)
        let file = json["data"]?.object == nil ? json : json["data"] ?? json
        for key in ["play_url", "url", "src", "play_backup_url", "backup_url"] {
            let values = file[key]?.array ?? file[key].map { [$0] } ?? []
            for value in values {
                guard let raw = value.string, !raw.isEmpty,
                      let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
                      let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                      url.host != nil, url.user == nil else { continue }
                return ResolvedMusicStream(url: url)
            }
        }
        throw MusicProviderError.noResource
    }
}
