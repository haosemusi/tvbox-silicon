import Foundation
import Security

actor KugouPlaylistDevice {
    private var registration: (account: UUID, id: UUID, task: Task<String, Error>)?

    func id(for account: UUID, register: @escaping @Sendable () async throws -> String) async throws -> String {
        if let registration, registration.account == account { return try await registration.task.value }
        let id = UUID()
        let task = Task { try await register() }
        registration = (account, id, task)
        do { return try await task.value }
        catch {
            if registration?.id == id { registration = nil }
            throw error
        }
    }
}

public enum MusicKugouFeed: Hashable, Sendable {
    case forYou, newSongs, hiddenGems, chart(MusicAccountPlaylist)
    case album(MusicCollection), artist(MusicKugouArtist), cloud

    public var title: String {
        switch self {
        case .forYou: L10n.text("Songs for You")
        case .newSongs: L10n.text("New Song Releases")
        case .hiddenGems: L10n.text("Hidden Gems")
        case .chart(let chart): chart.name
        case .album(let album): album.title
        case .artist(let artist): artist.name
        case .cloud: L10n.text("Music Cloud Drive")
        }
    }
}

public struct MusicKugouArtist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let artwork: URL?
}

public enum MusicKugouSearchResults: Sendable {
    case songs([MusicTrack])
    case artists([MusicKugouArtist])
    case albums([MusicCollection])
    case playlists([MusicAccountPlaylist])

    public var isEmpty: Bool {
        switch self {
        case .songs(let items): items.isEmpty
        case .artists(let items): items.isEmpty
        case .albums(let items): items.isEmpty
        case .playlists(let items): items.isEmpty
        }
    }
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
    private static let kugouConceptPublicKey = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB"
    private static let kugouAndroidUserAgent = "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi"

    private func kugouRequest(_ path: String, session: MusicAccountSession? = nil, mid: String? = nil,
                              query: [String: String] = [:], payload: [String: Any]? = nil,
                              router: String? = nil, web: Bool = false, mobile: Bool = false, post: Bool = false,
                              origin: String? = nil, extraHeaders: [String: String] = [:],
                              encrypted: (body: Data, secret: String)? = nil) async throws -> JSONValue {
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
        let body = try encrypted?.body ?? payload.map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        let salt = web ? Self.kugouWebSalt : mobile ? Self.kugouMobileSalt : Self.kugouConceptSalt
        let ordered = parameters.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined()
        parameters["signature"] = Self.md5(salt + ordered + (body.map { String(decoding: $0, as: UTF8.self) } ?? "") + salt)
        let root = origin ?? (web ? "https://login-user.kugou.com" : "https://gateway.kugou.com")
        var headers = ["mid": identity, "dfid": dfid, "kg-rc": "1", "kg-thash": "5d816a0",
                       "kg-rec": "1", "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F", "clienttime": parameters["clienttime"] ?? "",
                       "User-Agent": web ? MusicHTTP.userAgent : Self.kugouAndroidUserAgent]
        headers["x-router"] = router
        if session != nil { headers["Cookie"] = Self.cookieHeader(cookies) }
        if body != nil { headers["Content-Type"] = "application/json" }
        headers.merge(extraHeaders) { _, new in new }
        let response = try await request(root + path, query: parameters.map { ($0.key, $0.value) }, headers: headers, body: body ?? (post ? Data() : nil))
        if let encrypted, let decrypted = try? Self.kugouDeviceCrypt(response.body, secret: encrypted.secret, encrypt: false),
           let result = try? JSONDecoder().decode(JSONValue.self, from: decrypted) { return result }
        return try json(response)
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
        guard let wrapped = Self.kugouRawRSA(envelope) else { throw KugouSMSError.rejected }
        let maskedMobile = String(attempt.mobile.prefix(2)) + "*****" + String(attempt.mobile.suffix(1))
        let deviceInfo = "\(attempt.guid)|0f607264fc6318a92b9e13c65db7cd3c|\(attempt.mac)|\(attempt.device)|\(time)"
        let t1 = try Self.kugouSMSAES(Data("|\(time)".utf8), key: "5e4ef500e9597fe004bd09a46d8add98", iv: "04bd09a46d8add98")
        let t2 = try Self.kugouSMSAES(Data(deviceInfo.utf8), key: "fd14b35e3f81af3817a20ae7adae7020", iv: "17a20ae7adae7020")
        var payload: [String: Any] = [
            "plat": 1, "support_multi": 1, "t1": t1, "t2": t2, "clienttime_ms": time, "mobile": maskedMobile,
            "key": Self.md5("3116" + Self.kugouConceptSalt + "11440" + String(time)),
            "pk": wrapped, "params": try Self.kugouSMSAES(input, key: key, iv: iv),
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
            "avatar": fields.accountValue("avatar", "pic", "img", "headpic", "user_pic", "userpic") ?? "",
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

    private static func kugouRawRSA(_ data: Data) -> String? {
        // Kugou Concept expects a right-padded RSA envelope.
        guard let key = try? kugouPublicKey(),
              data.count <= SecKeyGetBlockSize(key),
              let wrapped = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw,
                                                       (data + Data(count: SecKeyGetBlockSize(key) - data.count)) as CFData, nil) else {
            return nil
        }
        return (wrapped as Data).map { String(format: "%02X", $0) }.joined()
    }

    private static func kugouPublicKey() throws -> SecKey {
        guard let der = Data(base64Encoded: kugouConceptPublicKey) else { throw MusicProviderError.invalidResponse("Kugou public key") }
        let raw = try ScriptCrypto.subjectPublicKey(der)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(raw as CFData, attributes as CFDictionary, nil) else {
            throw MusicProviderError.invalidResponse("Kugou public key")
        }
        return key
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
                                               "avatar": data.accountValue("avatar", "pic", "img", "headpic", "user_pic", "userpic") ?? "",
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
            let pageLists = rows.compactMap { row -> MusicAccountPlaylist? in
                guard var playlist = Self.kugouPlaylist(row) else { return nil }
                let creator = row.accountValue("list_create_userid", "create_userid")
                if !playlist.collected, creator == nil || creator == "0" || creator == session.userID,
                   row["listid"]?.int ?? 0 > 0 {
                    playlist.kugouWriteAccountID = session.revision
                }
                return playlist
            }.filter { seen.insert($0.id).inserted }
            lists += pageLists
            if rows.count < 200 || pageLists.isEmpty { break }
        }
        return lists
    }

    static func kugouPlaylist(_ row: JSONValue) -> MusicAccountPlaylist? {
        guard let id = row.accountValue("listid", "id", "specialid", "global_collection_id"), id != "0" else { return nil }
        let name = row.accountValue("name", "listname", "list_name", "specialname", "title").map(MusicText.plain) ?? ""
        let collected = row["type"]?.int == 1
        let cover = row.accountValue("pic", "img", "cover", "sizable_cover", "list_pic", "imgurl")?.replacingOccurrences(of: "{size}", with: "300")
        let creatorReference = row.accountValue("list_create_gid", "create_gid")
        // A saved playlist's global ID belongs to the account's reference. Its songs are in the creator's list.
        let reference = collected ? creatorReference : creatorReference ?? row.accountValue("global_collection_id", "collection_id", "gid")
        return MusicAccountPlaylist(id: id, name: name.isEmpty ? L10n.text("Untitled Playlist") : name, artwork: artwork(cover),
                                    count: row.accountValue("count", "song_count", "total", "file_count", "songcount").flatMap(Int.init),
                                    collected: collected, reference: reference)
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

    struct KugouPlaylistSong: Encodable, Sendable {
        let name: String
        let hash: String
        let album_id: Int
        let mixsongid: Int
        let number = 1
        let size = 0
        let sort = 0
        let timelen = 0
        let bitrate = 0
    }

    func kugouPlaylistSongs(_ tracks: [MusicTrack], session: MusicAccountSession) async throws -> [KugouPlaylistSong] {
        var songs: [KugouPlaylistSong] = []
        var seen = Set<String>()
        for track in tracks {
            try Task.checkCancellation()
            guard !track.isKugouCloudFile, let id = track.ids[.kugou] else { throw MusicProviderError.noMatch }
            let media = track.accountMedia.flatMap { $0.platform == .kugou ? $0 : nil }
            let song: MusicTrack
            if Self.kugouHash(id) != nil {
                song = track
            } else {
                guard let resolved = try await kugouRefreshTrack(track, media: media, session: session) else {
                    throw MusicProviderError.noMatch
                }
                song = resolved
            }
            guard let hash = Self.kugouHash(song.ids[.kugou]) else { throw MusicProviderError.noMatch }
            guard seen.insert(hash).inserted else { continue }
            let identifiers = song.accountMedia.flatMap { $0.platform == .kugou ? $0 : nil }
            let filename = [song.artistLine, song.title].filter { !$0.isEmpty }.joined(separator: " - ")
            songs.append(.init(name: filename, hash: hash, album_id: identifiers?.albumID.flatMap(Int.init) ?? 0,
                               mixsongid: identifiers?.secondaryID.flatMap(Int.init) ?? 0))
        }
        guard !songs.isEmpty else { throw MusicProviderError.noMatch }
        return songs
    }

    func kugouAddSongs(_ songs: [KugouPlaylistSong], to listID: Int, session: MusicAccountSession) async throws {
        let resources = try JSONSerialization.jsonObject(with: JSONEncoder().encode(songs))
        // KuGouMusicApi's playlist_tracks_add protocol, using the Concept identity that issued this token.
        let reply = try await kugouRequest("/v6/add_song", session: session,
            query: ["last_area": "gztx", "last_time": String(Int(Date().timeIntervalSince1970))],
            payload: ["userid": Int(session.userID) ?? 0, "token": session.token, "listid": listID, "list_ver": 0,
                      "type": 0, "slow_upload": 1, "scene": "false;null", "data": resources],
            router: "cloudlist.service.kugou.com")
        try Self.kugouCheck(reply)
        guard reply["status"]?.int == 1 else { throw MusicProviderError.invalidResponse("Kugou playlist update") }
    }

    func kugouPlaylistSessionWithDevice(_ session: MusicAccountSession) async throws -> MusicAccountSession {
        if let dfid = session.fields["dfid"] ?? session.fields["DFID"], !dfid.isEmpty, dfid != "-" {
            // Older SMS logins saved the locally generated 24-character code when the response had no dfid.
            let provisional = dfid.utf8.count == 24 && dfid.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
            if !provisional { return session }
        }
        var registered = session
        var unregistered = session
        unregistered.fields["dfid"] = "-"
        registered.fields["dfid"] = try await kugouPlaylistDevice.id(for: session.revision) { [unregistered] in
            try await kugouRegisterPlaylistDevice(unregistered)
        }
        return registered
    }

    private func kugouRegisterPlaylistDevice(_ session: MusicAccountSession) async throws -> String {
        let identity = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
        let secret = Self.kugouSMSRandom(6).lowercased()
        let device = try JSONSerialization.data(withJSONObject: ["imei": identity, "uuid": identity,
            "brand": "Redmi", "manufacturer": "Xiaomi", "device": "marble", "buildSerial": "unknown",
            "availableRamSize": 4_983_533_568, "availableRomSize": 48_114_719, "availableSDSize": 48_114_717,
            "basebandVer": "", "imsi": "", "batteryLevel": 100, "batteryStatus": 3,
            "accelerometer": false, "gyroscope": false])
        let envelope = try JSONSerialization.data(withJSONObject: ["aes": secret, "uid": Int(session.userID) ?? 0, "token": session.token])
        guard let wrapped = SecKeyCreateEncryptedData(try Self.kugouPublicKey(), .rsaEncryptionPKCS1, envelope as CFData, nil) else {
            throw MusicProviderError.invalidResponse("Kugou device credentials")
        }
        let ciphertext = try Self.kugouDeviceCrypt(device, secret: secret, encrypt: true)
        let reply = try await kugouRequest("/risk/v2/r_register_dev", session: session,
            query: ["part": "1", "platid": "1", "p": (wrapped as Data).map { String(format: "%02x", $0) }.joined()],
            router: "userservice.kugou.com", origin: "https://userservice.kugou.com",
            encrypted: (Data(ciphertext.base64EncodedString().utf8), secret))
        try Self.kugouCheck(reply)
        guard let dfid = reply["data"]?.accountValue("dfid"), dfid != "-" else {
            throw MusicProviderError.invalidResponse("Kugou device registration")
        }
        return dfid
    }

    private static func kugouDeviceCrypt(_ data: Data, secret: String, encrypt: Bool) throws -> Data {
        let digest = md5(secret)
        return try ScriptCrypto.aes(encrypt: encrypt, ecb: false, padding: true, key: Data(digest.prefix(16).utf8),
                                    iv: Data(digest.suffix(16).utf8), data: data)
    }

    func kugouFollowedArtists(_ session: MusicAccountSession) async throws -> [MusicKugouArtist] {
        let time = Int(Date().timeIntervalSince1970)
        let message = try JSONSerialization.data(withJSONObject: ["clienttime": time, "token": session.token], options: [.sortedKeys])
        guard let envelope = Self.kugouRawRSA(message) else { throw MusicProviderError.invalidResponse("Kugou follow credentials") }
        let reply = try await kugouRequest("/v4/follow_list", session: session,
            query: ["plat": "1", "clienttime": String(time)],
            payload: ["merge": 2, "need_iden_type": 1, "ext_params": "k_pic,jumptype,singerid,score", "userid": session.userID,
                      "type": 0, "id_type": 0, "p": envelope], router: "relationuser.kugou.com")
        try Self.kugouCheck(reply)
        var seen = Set<String>()
        return reply.accountRows(["lists", "list", "info"]).compactMap { row in
            guard let id = row.accountValue("singerid", "singer_id", "userid"), Int64(id) ?? 0 > 0,
                  let name = row.accountValue("nickname", "singername", "name").map(MusicText.plain), !name.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let cover = row.accountValue("k_pic", "pic", "avatar")?.replacingOccurrences(of: "{size}", with: "240")
            return MusicKugouArtist(id: id, name: name, artwork: Self.artwork(cover))
        }
    }

    private func kugouCloudTracks(_ session: MusicAccountSession) async throws -> [MusicTrack] {
        let size = 100
        var tracks: [MusicTrack] = []
        var seen = Set<String>()
        for page in 1...100 {
            try Task.checkCancellation()
            let reply = try await kugouCloudList(page: page, size: size, session: session)
            try Self.kugouCheck(reply)
            let data = reply["data"]
            let total = data?["list_count"]?.int
            if total == 0 { return tracks }
            guard let rows = data?["list"]?.array else { throw MusicProviderError.invalidResponse("Kugou cloud list") }
            let added = rows.compactMap { Self.kugouCloudTrack($0, session: session) }.filter { seen.insert($0.id).inserted }
            tracks += added
            if let total, total > 0 {
                if page * size >= total { return tracks }
            } else if rows.count < size { return tracks }
            guard !added.isEmpty else { break }
        }
        throw MusicProviderError.invalidResponse("Kugou cloud pagination")
    }

    private func kugouCloudList(page: Int, size: Int, session: MusicAccountSession) async throws -> JSONValue {
        let appID = "3116", version = "11440", time = String(Int(Date().timeIntervalSince1970))
        let mid = session.fields["KUGOU_API_MID"] ?? session.fields["mid"] ?? Self.kugouMID(session.userID)
        let secret = Self.kugouSMSRandom(6).lowercased()
        let message = try JSONSerialization.data(withJSONObject: ["aes": secret, "uid": Int64(session.userID) ?? 0, "token": session.token])
        guard let envelope = SecKeyCreateEncryptedData(try Self.kugouPublicKey(), .rsaEncryptionPKCS1, message as CFData, nil) else {
            throw MusicProviderError.invalidResponse("Kugou cloud credentials")
        }
        let payload = try JSONSerialization.data(withJSONObject: ["page": page, "pagesize": size, "getkmr": 1])
        let body = try Self.kugouDeviceCrypt(payload, secret: secret, encrypt: true)
        let response = try await request("https://mcloudservice.kugou.com/v1/get_list",
            query: [("appid", appID), ("clientver", version), ("clienttime", time), ("mid", mid),
                    ("key", Self.md5(appID + Self.kugouConceptSalt + version + time)),
                    ("p", (envelope as Data).map { String(format: "%02X", $0) }.joined())],
            headers: ["User-Agent": Self.kugouAndroidUserAgent, "Content-Type": "application/octet-stream"], body: body)
        if let plain = try? Self.kugouDeviceCrypt(response.body, secret: secret, encrypt: false),
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: plain) { return decoded }
        return try json(response)
    }

    private static func kugouCloudTrack(_ row: JSONValue, session: MusicAccountSession) -> MusicTrack? {
        guard let hash = kugouHash(row["hash"]?.string) ?? kugouHash(row["hash_std"]?.string),
              let filename = row.accountValue("name", "audio_name"), var fields = row.object else { return nil }
        let file = filename as NSString
        let title = CloudFile.kind(of: filename) == .audio ? file.deletingPathExtension : filename
        fields["hash"] = .string(hash)
        fields["filename"] = .string(title)
        fields["audio_name"] = nil
        if let cover = row[path: "album_info", "sizable_cover"] { fields["cover"] = cover }
        guard var track = kugouSong(.object(fields), session) else { return nil }
        track.id = "kugou:cloud:\(session.owner):\(hash)"
        track.ids[.kugou] = hash
        if let milliseconds = row["timelen"]?.string.flatMap(Double.init), milliseconds > 0 {
            track.duration = milliseconds / 1000
        }
        track.accountMedia?.secondaryID = row.accountValue("album_audio_id", "AlbumAudioID", "albumAudioId")
        track.accountMedia?.kugouCloudFile = .init(name: filename, audioID: row.accountValue("audio_id") ?? "0")
        return track
    }

    private func kugouCloudStream(_ hash: String, file: MusicAccountMedia.KugouCloudFile, albumAudioID: String?,
                                  session: MusicAccountSession) async throws -> ResolvedMusicStream {
        let reply = try await kugouRequest("/bsstrackercdngz/v2/query_musicclound_url", session: session,
            query: ["hash": hash, "ssa_flag": "is_fromtrack", "version": "20102", "ssl": "1", "pid": "20026",
                    "album_audio_id": albumAudioID ?? "0", "audio_id": file.audioID, "kv_id": "2", "bucket": "musicclound",
                    "name": file.name, "with_res_tag": "0", "key": Self.md5("musicclound\(hash)20026ebd1ac3134c880bda6a2194537843caa0162e2e7")])
        return try Self.kugouPlaybackResult(reply)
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
        case .kugou(.cloud):
            return try await kugouCloudTracks(session)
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

    func kugouArtistAlbumDirectory(_ artist: MusicKugouArtist) async throws -> [MusicCollection] {
        guard let artistID = Int64(artist.id), artistID > 0 else { throw MusicProviderError.noResource }
        let size = 30
        var albums: [MusicCollection] = []
        var seen = Set<String>()
        var page = 1
        while true {
            try Task.checkCancellation()
            let json = try await kugouRequest("/kmr/v1/author/albums",
                payload: ["author_id": artistID, "page": page, "pagesize": size, "sort": 1, "category": 1, "area_code": "all"],
                router: "openapi.kugou.com", mobile: true, extraHeaders: ["kg-tid": "36"])
            try Self.kugouCheck(json)
            guard let rows = json["data"]?.array else {
                throw MusicProviderError.invalidResponse("Kugou artist albums")
            }
            guard !rows.isEmpty else { break }
            albums += rows.compactMap { row in
                guard let id = row.accountValue("album_id"), Int64(id) ?? 0 > 0,
                      let title = row.accountValue("album_name").map(MusicText.plain), !title.isEmpty,
                      seen.insert(id).inserted else { return nil }
                let cover = row.accountValue("sizable_cover", "cover")?.replacingOccurrences(of: "{size}", with: "400")
                let date = Self.kugouReleaseDate(row.accountValue("publish_date"))
                return MusicCollection(kind: .album, platform: .kugou, collectionID: id, title: title,
                    subtitle: row.accountValue("author_name").map(MusicText.plain), artwork: Self.artwork(cover),
                    year: date.map { String($0.prefix(4)) })
            }
            if let total = json["total"]?.int {
                if page * size >= total { break }
            } else if rows.count < size {
                break
            }
            page += 1
        }
        return albums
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
        if playlist.collected && publicReference == nil { throw MusicProviderError.invalidResponse("Kugou collected playlist source") }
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
        let reference = (playlist.collected || playlist.isRecommendation) ? publicReference : nil
        var entries: [(track: MusicTrack, position: Int?)] = []
        var seen = Set<String>()
        let size = 200
        var page = 1
        while true {
            try Task.checkCancellation()
            let json: JSONValue
            if let reference {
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
            let ordered = reference == nil ? rows : rows.enumerated().sorted {
                ($0.element["fsort"]?.int ?? $0.offset) < ($1.element["fsort"]?.int ?? $1.offset)
            }.map(\.element)
            let tracks = ordered.flatMap { row in
                let position = row["fsort"]?.int ?? row["sort"]?.int ?? row["position"]?.int
                return Self.kugouSongs(row, session: session).map { (track: $0, position: position) }
            }.filter { seen.insert($0.track.id).inserted }
            entries += tracks
            let total = json[path: "data", "count"]?.int
            if tracks.isEmpty || (total.map { page * size >= $0 } ?? (rows.count < size)) { break }
            page += 1
        }
        if reference == nil {
            // Positions belong to the whole playlist. Keep the server's slots for rows without a position.
            let sorted = entries.compactMap { entry in
                entry.position.map { (track: entry.track, position: $0) }
            }.sorted { $0.position < $1.position }
            var next = sorted.makeIterator()
            for index in entries.indices where entries[index].position != nil {
                if let entry = next.next() { entries[index].track = entry.track }
            }
        }
        let result = entries.map(\.track)
        guard !playlist.isRecommendation else { return result }
        return result.map { track in
            guard CloudFile.kind(of: track.title) == .audio,
                  let dot = track.title.lastIndex(of: ".") else { return track }
            let title = track.title[..<dot].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return track }
            var track = track
            track.title = title
            return track
        }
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
        func hash(_ keys: [String]) -> String? {
            keys.lazy.compactMap { kugouHash(row[$0]?.string) }.first
        }
        let standard = hash(["128hash", "hash_128"])
        let high = hash(["320hash", "HQFileHash", "hash_320"])
        let lossless = hash(["sqhash", "SQFileHash", "flac_hash", "hash_flac"])
        let base = hash(["FileHash", "Hash", "hash", "file_hash", "filehash", "128hash", "audio_hash"])
            ?? standard
            ?? kugouHash(row[path: "trans_param", "ogg_128_hash"]?.string)
            ?? high ?? lossless
        guard let id = base ?? audio else { return nil }
        let cover = row.accountValue("Image", "ImageUrl", "AlbumImg", "pic", "img", "cover", "album_sizable_cover", "sizable_cover")
            ?? row[path: "album_info", "cover"]?.accountString
            ?? row[path: "trans_param", "union_cover"]?.string
        let duration = ["Duration", "duration", "timelength", "timeLen", "time_length", "interval"]
            .lazy.compactMap { row[$0]?.double ?? row[$0]?.string.flatMap(Double.init) }.first
        var track = song(.kugou, session: session, id: id, title: title, artists: artists.map(MusicText.plain).filter { !$0.isEmpty },
                         album: row.accountValue("AlbumName", "album_name", "albumname", "album")
                             ?? row[path: "album_info", "album_name"]?.accountString ?? row[path: "albuminfo", "name"]?.string,
                         duration: duration.map { $0 > 1000 ? $0 / 1000 : $0 },
                         artwork: artwork(cover?.replacingOccurrences(of: "{size}", with: "300")),
                         secondaryID: audio, albumID: row.accountValue("AlbumID", "album_id", "albumid", "albumId"))
        let hashes = [MusicAudioQuality.standard: standard, .high: high, .lossless: lossless].compactMapValues { $0 }
        if !hashes.isEmpty { track?.accountMedia?.kugouHashes = hashes }
        return track
    }

    static func kugouHash(_ value: String?) -> String? {
        guard let hash = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), hash.utf8.count == 32,
              hash.allSatisfy(\.isHexDigit), hash.contains(where: { $0 != "0" }) else { return nil }
        return hash
    }

    func kugouStream(_ id: String, _ media: MusicAccountMedia?, _ quality: MusicAudioQuality, _ session: MusicAccountSession,
                     track: MusicTrack? = nil) async throws -> ResolvedMusicStream {
        let hash = Self.kugouHash(id)
        if let file = media?.kugouCloudFile {
            guard let hash else { throw MusicProviderError.noResource }
            return try await kugouCloudStream(hash, file: file, albumAudioID: media?.secondaryID, session: session)
        }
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
           id != hash || fresh.accountMedia?.secondaryID != media?.secondaryID || fresh.accountMedia?.albumID != media?.albumID
               || fresh.accountMedia?.kugouHashes?[quality] != media?.kugouHashes?[quality] {
            return try await kugouPlayback(id, media: fresh.accountMedia, quality: quality, session: session)
        }
        try Task.checkCancellation()
        throw firstError ?? MusicProviderError.noResource
    }

    private func kugouRefreshTrack(_ track: MusicTrack, media: MusicAccountMedia?, session: MusicAccountSession) async throws -> MusicTrack? {
        let query = ([track.title] + track.artists).joined(separator: " ")
        let result = try await kugouSearchSongs(query, page: 1, size: 10, session: session)
        let candidates = result.tracks.filter { Self.kugouHash($0.ids[.kugou]) != nil }
        if let audio = media?.secondaryID, let match = candidates.first(where: { $0.accountMedia?.secondaryID == audio }) { return match }
        return candidates.first { MusicMatching.sameRecording(track, $0) != nil }
    }

    func kugouSearchSongs(_ query: String, page: Int, size: Int, session: MusicAccountSession) async throws
        -> (tracks: [MusicTrack], hasMore: Bool) {
        let json = try await kugouSearchResponse("/v2/search/song", keyword: query, page: page, size: size, session: session)
        let tracks = Self.kugouSongs(json, session: session)
        let rowCount = json[path: "data", "lists"]?.array?.count ?? tracks.count
        let total = json[path: "data", "total"]?.accountString.flatMap(Int.init)
        let hasMore = total.map { page * size < $0 } ?? (rowCount >= size)
        return (tracks, !tracks.isEmpty && hasMore)
    }

    func kugouSearch(_ keyword: String, kind: MusicSearchKind, session: MusicAccountSession) async throws -> MusicKugouSearchResults {
        let path: String
        let size: Int
        switch kind {
        case .songs: (path, size) = ("/v2/search/song", 100)
        case .artists: (path, size) = ("/v1/search/author", 500)
        case .albums: (path, size) = ("/v1/search/album", 500)
        case .playlists: (path, size) = ("/v1/search/special", 100)
        case .top: throw MusicProviderError.noResource
        }

        var rows: [JSONValue] = []
        if !keyword.isEmpty {
            let first = try await kugouSearchPage(path, keyword: keyword, page: 1, size: size, session: session)
            rows = first.rows
            let total = min(first.total ?? rows.count, 500)
            let lastPage = (total + size - 1) / size
            // Rank results across the provider's pages before presenting them.
            if !rows.isEmpty, lastPage > 1 {
                let remaining = try await withThrowingTaskGroup(of: (Int, [JSONValue]).self) { group in
                    for page in 2...lastPage {
                        group.addTask {
                            let answer = try await kugouSearchPage(path, keyword: keyword, page: page, size: size, session: session)
                            return (page, answer.rows)
                        }
                    }
                    var responses: [(Int, [JSONValue])] = []
                    for try await response in group { responses.append(response) }
                    return responses.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
                }
                rows += remaining
            }
        }

        var seen = Set<String>()
        switch kind {
        case .songs:
            let ordered = rows.sorted {
                ($0["HeatLevel"]?.int ?? 0, $0["OwnerCount"]?.int ?? 0) > ($1["HeatLevel"]?.int ?? 0, $1["OwnerCount"]?.int ?? 0)
            }
            return .songs(ordered.compactMap { Self.kugouSong($0, session) }.filter { seen.insert($0.id).inserted })
        case .artists:
            return .artists(rows.compactMap { row in
                guard let id = row.accountValue("AuthorId", "author_id", "singerid"), Int64(id) ?? 0 > 0,
                      let name = row.accountValue("AuthorName", "author_name", "singername").map(MusicText.plain),
                      !name.isEmpty, seen.insert(id).inserted else { return nil }
                let cover = row.accountValue("Avatar", "avatar", "imgurl")?.replacingOccurrences(of: "{size}", with: "400")
                return MusicKugouArtist(id: id, name: name, artwork: Self.artwork(cover))
            })
        case .albums:
            let ordered = rows.map { ($0, Self.kugouReleaseDate($0.accountValue("publish_time", "publishtime"))) }
                .sorted { ($0.1 ?? "") > ($1.1 ?? "") }
            return .albums(ordered.compactMap { row, date in
                guard let id = row.accountValue("albumid", "album_id"), Int64(id) ?? 0 > 0,
                      let title = row.accountValue("albumname", "album_name").map(MusicText.plain),
                      !title.isEmpty, seen.insert(id).inserted else { return nil }
                let cover = row.accountValue("img", "imgurl", "cover")?.replacingOccurrences(of: "{size}", with: "400")
                return MusicCollection(kind: .album, platform: .kugou, collectionID: id, title: title,
                    subtitle: row.accountValue("singer", "singername").map(MusicText.plain), artwork: Self.artwork(cover),
                    trackCount: row["songcount"]?.int, year: date.map { String($0.prefix(4)) })
            })
        case .playlists:
            return .playlists(rows.compactMap { row in
                guard let id = row.accountValue("specialid", "id"), Int64(id) ?? 0 > 0,
                      let list = Self.kugouPlaylist(row), seen.insert(id).inserted else { return nil }
                let reference = row.accountValue("gid", "global_specialid", "global_collection_id") ?? list.reference
                return MusicAccountPlaylist(id: id, name: MusicText.plain(list.name), artwork: list.artwork,
                                            count: list.count, reference: reference, isRecommendation: true)
            })
        case .top: throw MusicProviderError.noResource
        }
    }

    private static func kugouReleaseDate(_ value: String?) -> String? {
        guard let value else { return nil }
        let date = String(value.prefix(10))
        guard date.range(of: #"^[1-9][0-9]{3}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        return date
    }

    private func kugouSearchPage(_ path: String, keyword: String, page: Int, size: Int, session: MusicAccountSession) async throws
        -> (rows: [JSONValue], total: Int?) {
        let json = try await kugouSearchResponse(path, keyword: keyword, page: page, size: size, session: session)
        guard let rows = json[path: "data", "lists"]?.array else {
            throw MusicProviderError.invalidResponse("Kugou search results")
        }
        return (rows, json[path: "data", "total"]?.int)
    }

    private func kugouSearchResponse(_ path: String, keyword: String, page: Int, size: Int, session: MusicAccountSession) async throws -> JSONValue {
        let json = try await kugouRequest(path, session: session,
            query: ["keyword": keyword, "area_code": "1", "dopicfull": "1", "page": String(page),
                    "pagesize": String(size), "platform": "AndroidFilter"],
            router: "complexsearch.kugou.com", mobile: true)
        try Self.kugouCheck(json)
        return json
    }

    private func kugouPlayback(_ hash: String, media: MusicAccountMedia?, quality: MusicAudioQuality,
                               session: MusicAccountSession) async throws -> ResolvedMusicStream {
        if let preferred = Self.kugouHash(media?.kugouHashes?[quality]), preferred != hash {
            do { return try await kugouPlaybackHash(preferred, media: media, quality: quality, session: session) }
            catch { try Task.checkCancellation() }
        }
        return try await kugouPlaybackHash(hash, media: media, quality: quality, session: session)
    }

    private func kugouPlaybackHash(_ hash: String, media: MusicAccountMedia?, quality: MusicAudioQuality,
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
