import Foundation

extension MusicAccountClient {
    private func bodian(_ path: String, session: MusicAccountSession? = nil, device: String? = nil,
                        query: [(String, String)] = [], payload: [String: Any]? = nil, signed: Bool = false) async throws -> JSONValue {
        let device = device ?? session?.fields["deviceID"] ?? Self.md5(session?.userID ?? UUID().uuidString)
        let path = "/api/" + path
        var parameters = query + [("uid", session?.userID ?? "-1"), ("token", session?.token ?? "")]
        let body = try payload.map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        if signed {
            parameters.append(("timestamp", String(Int64(Date().timeIntervalSince1970 * 1000))))
            let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")
            func escape(_ text: String) -> String {
                (text.addingPercentEncoding(withAllowedCharacters: ascii) ?? "").replacingOccurrences(of: "%20", with: "+")
            }
            let encoded = parameters.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
            let sorted = String(encoded.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.sorted())
            let digest = body.map { Self.md5(String(decoding: $0, as: UTF8.self) + "kuwotest") } ?? ""
            parameters.append(("sign", Self.md5("kuwotest" + sorted + digest + path)))
        }
        var headers = ["User-Agent": "Dart/3.3 (dart:io)", "plat": "win", "channel": "W1", "ver": "1.1.7", "svrver": "13",
                       "api-ver": "application/json", "brand": "Windows", "net": "wifi", "devid": device, "qimei36": device, "Content-Type": "application/json"]
        if let session { headers["uid"] = session.userID; headers["token"] = session.token }
        let json = try await json(request("https://bd-api.kuwo.cn" + path, query: parameters, headers: headers, body: body))
        let code = json["code"]?.int ?? -1
        if code == 11012 { throw MusicProviderError.authRequired }
        if path == "/api/ucenter/users/login", code == 11027 { return .null }
        guard code == 200 else { throw MusicProviderError.invalidResponse("Bodian account code \(code)") }
        return json["data"] ?? .null
    }

    func bodianQR() async throws -> MusicAccountQRState {
        let device = Self.md5(UUID().uuidString)
        let data = try await bodian("ucenter/login/qrCode", device: device, signed: true)
        guard let key = data["qrCode"]?.accountString else { throw MusicProviderError.invalidResponse("Bodian QR code") }
        let address = MusicHTTP.url("https://bodian-oia.kuwo.cn/bodian/download.html", [("pageName", "login_pc"), ("pt", "3"), ("id", key)])
        return MusicAccountQRState(code: .address(address), key: key, fields: ["deviceID": device], expiresAt: Date().addingTimeInterval(300))
    }

    func bodianPoll(_ state: MusicAccountQRState) async throws -> MusicAccountPoll {
        let device = state.fields["deviceID"]
        let data = try await bodian("ucenter/login/qrCodeStatus", device: device, query: [("qrCode", state.key)], signed: true)
        switch data["status"]?.int {
        case 1: return .waiting
        case 2: return .expired
        case 3:
            let user = try await bodian("ucenter/users/login", device: device, payload: ["authType": 10, "qrCode": state.key], signed: true)
            if case .null = user { return .scanned }
            let profile = user["userInfo"] ?? user["user"]
            let ids = [user["id"], user["uid"], profile?["id"], profile?["uid"]].compactMap { $0?.accountString }
            guard let uid = ids.first, ids.allSatisfy({ $0 == uid }), let token = user["token"]?.accountString else { throw MusicProviderError.authRequired }
            return .confirmed(state.fields.merging(["userid": uid, "token": token, "nickname": profile?["nickname"]?.string ?? ""]) { _, new in new })
        default: throw MusicProviderError.invalidResponse("Bodian QR status")
        }
    }

    func bodianPlaylists(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        let user = [("userId", session.userID), ("fromUid", session.userID)]
        async let favorites = bodian("service/playlist/fond", session: session, query: user)
        async let own = bodian("service/playlist/userCreate", session: session, query: user)
        async let collected = bodianPages("service/collect/4/list", session, query: user, field: "playLists")
        let (favorite, created, saved) = try await (favorites, own, collected)
        var seen = Set<String>()
        let personal = ([favorite] + (created["playLists"]?.array ?? [])).compactMap { Self.bodianPlaylist($0, collected: false) }
        let subscriptions = saved.filter { $0["sourceType"]?.int != 6 }.compactMap { Self.bodianPlaylist($0, collected: true) }
        return (personal + subscriptions).filter { seen.insert($0.id).inserted }
    }

    private func bodianPages(_ path: String, _ session: MusicAccountSession, query: [(String, String)], field: String) async throws -> [JSONValue] {
        var all: [JSONValue] = []
        for page in 1...10 {
            let data = try await bodian(path, session: session, query: query + [("pn", String(page)), ("rn", "100")])
            let rows = data[field]?.array ?? []
            all += rows
            if rows.count < 100 || all.count >= (data["total"]?.int ?? Int.max) { break }
        }
        return all
    }

    func bodianRecommendations(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        let data = try await bodian("service/finds/playlist", session: session)
        return data.accountRows(["playLists"]).compactMap { Self.bodianPlaylist($0, collected: false, source: "4") }
    }

    private static func bodianPlaylist(_ row: JSONValue, collected: Bool, source: String? = nil) -> MusicAccountPlaylist? {
        guard let id = row["id"]?.accountString, let title = row["name"]?.accountString else { return nil }
        let reference = source ?? (collected ? (row["sourceType"]?.accountString ?? "4") : "5")
        return MusicAccountPlaylist(id: id, name: title, artwork: artwork(row["pic"]?.string),
                                    count: row["musicCount"]?.int ?? row["musicCnt"]?.int, collected: collected, reference: reference)
    }

    func bodianTracks(_ feed: MusicAccountFeed, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        let rows: [JSONValue]
        switch feed {
        case .kugou: throw MusicProviderError.noResource
        case .daily:
            let data = try await bodian("service/home/aiPlaylistDetail", session: session, query: [("index", "0"), ("passRecName", "")])
            rows = data["musicList"]?.array ?? data["musics"]?.array ?? []
        case .radio:
            rows = try await bodian("service/music/recommendList", session: session)["musicList"]?.array ?? []
        case .playlist(let playlist):
            guard UInt64(playlist.id) != nil else { throw MusicProviderError.noResource }
            rows = try await bodianPages("service/playlist/" + playlist.id + "/musicList", session,
                                         query: [("source", playlist.reference ?? "4")], field: "list")
        }
        return rows.compactMap { row in
            guard let id = row["id"]?.accountString, let title = row.accountValue("songName", "name") else { return nil }
            let credits = row["artists"]?.array?.compactMap { $0["name"]?.accountString } ?? []
            return Self.song(.bodian, session: session, id: id, title: title,
                             artists: credits.isEmpty ? [row["artist"]?.string].compactMap { $0 } : credits,
                             album: row["album"]?.string, duration: row["duration"]?.double, artwork: Self.artwork(row["albumPic"]?.string),
                             secondaryID: row.accountValue("freeSign", "fsig"))
        }
    }

    func bodianStream(_ id: String, _ media: MusicAccountMedia?, _ quality: MusicAudioQuality, _ session: MusicAccountSession) async throws -> ResolvedMusicStream {
        let freeSign = media?.secondaryID ?? ""
        let right = try await bodian("play/music/v2/checkRight", session: session, query: [("musicId", id), ("freeSign", freeSign)], signed: true)
        guard let status = right["status"]?.int, status != 3, status != 7 else { throw MusicProviderError.noResource }
        let format = switch quality { case .lossless: ("flac", "2000kflac"); case .high: ("mp3", "320kmp3"); case .standard: ("mp3", "128kmp3") }
        let device = session.fields["deviceID"] ?? Self.md5(session.userID)
        let audio = try await bodian("play/music/v2/audioUrl", session: session,
                                     query: [("devId", device), ("musicId", id), ("format", format.0), ("br", format.1), ("freeSign", freeSign)], signed: true)
        return ResolvedMusicStream(url: try Self.streamURL(audio.accountValue("audioHttpsUrl", "audioUrl")))
    }
}
