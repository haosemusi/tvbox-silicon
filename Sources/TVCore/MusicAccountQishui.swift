import Foundation

extension MusicAccountClient {
    private static let qishuiHost = "https://api.qishui.com"

    private func qishuiRequest(_ path: String, cookie: String = "", query: [(String, String)] = [],
                               parameters: [String: Any]? = nil, form: [String: String]? = nil) async throws -> (JSONValue, [String: String]) {
        var headers = ["User-Agent": "LunaPC/3.3.0(359450208)", "Accept": "application/json"]
        if !cookie.isEmpty { headers["Cookie"] = cookie }
        let body: Data?
        if let form {
            body = Self.form(form)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        } else {
            body = try parameters.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            if body != nil { headers["Content-Type"] = "application/json; charset=utf-8" }
        }
        if path.hasPrefix("/passport/") {
            headers["Referer"] = "https://api.qishui.com/"
            let cookies = Self.parseCookies(cookie)
            headers["X-Tt-Passport-Csrf-Token"] = cookies["passport_csrf_token"] ?? cookies["passport_csrf_token_default"]
        }
        if let body { headers["X-SS-STUB"] = Self.md5(String(decoding: body, as: UTF8.self)).uppercased() }
        let address = Self.qishuiHost + path
        let response = try await request(address, query: [("aid", "386088")] + query, headers: headers, body: body)
        return (try json(response), Self.cookies(response, at: URL(string: address)!))
    }

    private func qishuiData(_ path: String, _ session: MusicAccountSession, query: [(String, String)] = [], payload: [String: Any]? = nil) async throws -> JSONValue {
        let (json, _) = try await qishuiRequest(path, cookie: Self.qishuiCookie(session.fields),
            query: [("app_name", "luna_pc"), ("device_platform", "windows"), ("version_code", "30030000")] + query, parameters: payload)
        let data = json["data"] ?? json
        let code = data["error_code"]?.int ?? json["status_code"]?.int ?? json["error_code"]?.int ?? 0
        if [401, 403, 1000016].contains(code) { throw MusicProviderError.authRequired }
        guard code == 0 else { throw MusicProviderError.invalidResponse("Qishui account code \(code)") }
        return data
    }

    private static func qishuiCookie(_ fields: [String: String]) -> String {
        var cookies = parseCookies(fields["cookie"] ?? "")
        if let id = fields["sessionid"], !id.isEmpty { cookies["sessionid"] = id }
        return cookieHeader(cookies)
    }

    private static let qishuiPassportQuery = [("passport_jssdk_version", "2.4.13"), ("passport_jssdk_type", "normal"),
                                              ("is_from_ttaccountsdk", "1"), ("is_new_login", "1")]

    func qishuiQR() async throws -> MusicAccountQRState {
        let (json, cookies) = try await qishuiRequest("/passport/web/get_qrcode/", query: Self.qishuiPassportQuery + [
            ("need_logo", "false"), ("need_short_url", "false"), ("next", Self.qishuiHost),
        ])
        let data = json["data"] ?? json
        guard let key = data["token"]?.accountString, let address = data["qrcode_index_url"]?.string,
              let url = URLComponents(string: address), url.scheme == "https", url.host == "bff-pc.qishui.com",
              let token = url.queryItems?.first(where: { $0.name == "token" })?.value else {
            throw MusicProviderError.invalidResponse("Qishui QR code")
        }
        let link = MusicHTTP.url("https://bff-pc.qishui.com/light/invoke/scan_login", [("token", token), ("os", "Windows"), ("computer_name", "JustSee")])
        return MusicAccountQRState(code: .address(link), key: key, fields: cookies)
    }

    func qishuiPoll(_ state: MusicAccountQRState) async throws -> (MusicAccountPoll, MusicAccountQRState) {
        let (json, cookies) = try await qishuiRequest("/passport/web/check_qrconnect/", cookie: Self.cookieHeader(state.fields),
            query: Self.qishuiPassportQuery, form: ["token": state.key, "need_logo": "false", "need_short_url": "false",
                                                   "is_frontier": "true", "is_new_login": "1", "next": Self.qishuiHost])
        var next = state
        next.fields.merge(cookies) { _, new in new }
        let data = json["data"] ?? json
        if let cookie = data["session_cookie"]?.string { next.fields.merge(Self.parseCookies(cookie)) { _, new in new } }
        let code = data["error_code"]?.int ?? json["error_code"]?.int ?? 0
        if [2, 10001].contains(code) { return (.expired, next) }
        if code == 2046 { throw MusicProviderError.upstreamRisk }
        if [7, 1049].contains(code) { return (.scanned, next) }
        guard code == 0 else { throw MusicProviderError.invalidResponse("Qishui QR status \(code)") }
        switch data.accountValue("status", "qr_status")?.lowercased() {
        case "1", "scanned", "scaned": return (.scanned, next)
        case "confirmed", "3", "success", "confirm":
            guard let id = next.fields["sessionid"] ?? next.fields["sessionid_ss"], !id.isEmpty else { return (.scanned, next) }
            let fields = ["sessionid": id, "cookie": Self.cookieHeader(next.fields)]
            return (.confirmed(try await qishuiAccount(fields)), next)
        case "expired", "cancelled", "canceled", "timeout", "-1": return (.expired, next)
        default: return (.waiting, next)
        }
    }

    func qishuiAccount(_ fields: [String: String]) async throws -> [String: String] {
        let sessionID = fields["sessionid"] ?? fields["cookie"].flatMap { Self.parseCookies($0)["sessionid"] }
        guard let sessionID, !sessionID.isEmpty else { throw MusicProviderError.authRequired }
        var verified = fields
        verified["sessionid"] = sessionID
        let data = try await qishuiData("/luna/pc/me", MusicAccountSession(fields: verified))
        let profile = data["my_info"] ?? data["user"] ?? data
        guard let id = profile["id"]?.accountString else { throw MusicProviderError.authRequired }
        verified["userid"] = id
        verified["nickname"] = profile.accountValue("nickname", "name") ?? ""
        return verified
    }

    func qishuiPlaylists(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        async let own = qishuiPages("/luna/pc/me/playlist", session, field: "playlists")
        async let saved = qishuiPages("/luna/me/collection/mixed", session, field: "mixed_collections", query: [("item_types", "playlist")])
        let (personal, collected) = try await (own, saved)
        var seen = Set<String>()
        return (personal.compactMap { Self.qishuiPlaylist($0, collected: false) } +
                collected.compactMap { Self.qishuiPlaylist($0["playlist"] ?? $0, collected: true) })
            .filter { seen.insert($0.id).inserted }
    }

    func qishuiRecommendations(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        let data = try await qishuiData("/luna/pc/discover/mix", session, query: [("region", "cn")], payload: [
            "block_type": "discover_playlist_mix", "sub_channel_id": 0, "exposure_radio_list": [],
        ])
        return (data["inner_block"]?.array ?? []).flatMap { [$0] + ($0["resources"]?.array ?? []) }.compactMap {
            guard let row = $0[path: "entity", "playlist"] else { return nil }
            return Self.qishuiPlaylist(row, collected: false)
        }
    }

    private func qishuiPages(_ path: String, _ session: MusicAccountSession, field: String, query: [(String, String)] = []) async throws -> [JSONValue] {
        var cursor = ""
        var seen = Set<String>()
        var result: [JSONValue] = []
        for _ in 0..<40 {
            let data = try await qishuiData(path, session, query: query + [("cursor", cursor), ("count", "50")])
            result += data[field]?.array ?? []
            guard data["has_more"]?.accountFlag == true else { break }
            guard let next = data["next_cursor"]?.accountString, seen.insert(next).inserted else {
                throw MusicProviderError.invalidResponse("Qishui playlist cursor")
            }
            cursor = next
        }
        return result
    }

    private static func qishuiPlaylist(_ row: JSONValue, collected: Bool) -> MusicAccountPlaylist? {
        guard let id = row["id"]?.accountString, let title = row.accountValue("public_title", "title", "name") else { return nil }
        return MusicAccountPlaylist(id: id, name: title, artwork: qishuiArtwork(row["url_cover"] ?? row["cover_url"]),
                                    count: row["count_tracks"]?.int ?? row["track_count"]?.int, collected: collected)
    }

    func qishuiTracks(_ feed: MusicAccountFeed, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        let rows: [JSONValue]
        switch feed {
        case .kugou: throw MusicProviderError.noResource
        case .daily: throw MusicProviderError.noResource
        case .radio:
            let data = try await qishuiData("/luna/pc/feed/song-tab", session, payload: [
                "played_media": [], "did_first_use_time": Int(Date().timeIntervalSince1970), "is_first_request": true,
                "is_did_first_request": true, "feed_counts": ["mix_session_count": 1],
            ])
            guard let items = data["items"]?.array else { throw MusicProviderError.invalidResponse("Qishui listening feed") }
            rows = items
        case .playlist(let list):
            rows = try await qishuiPages("/luna/pc/playlist/detail", session, field: "media_resources", query: [("playlist_id", list.id)])
        }
        return rows.prefix(MusicCollections.trackLimit).compactMap { value in
            let entity = value["entity"] ?? value
            let track = entity[path: "track_wrapper", "track"] ?? entity["track"] ?? entity
            guard let id = track["id"]?.accountString, let title = track["name"]?.accountString else { return nil }
            let album = track["album"]
            let artists = track["artists"]?.array?.compactMap { $0.accountValue("name", "simple_display_name") ?? $0[path: "user_info", "nickname"]?.string } ?? []
            let duration = track["duration"]?.double ?? track["duration_ms"]?.double
            return Self.song(.qishui, session: session, id: id, title: title, artists: artists, album: album?["name"]?.string,
                             duration: duration.map { $0 / 1000 }, artwork: Self.qishuiArtwork(album?["url_cover"] ?? track["url_cover"] ?? track["cover_url"]))
        }
    }

    private static func qishuiArtwork(_ value: JSONValue?) -> URL? {
        artwork(value?.string ?? value?["urls"]?.array?.first?.string ?? value?["url"]?.string)
    }

    func qishuiStream(_ id: String, _ quality: MusicAudioQuality, _ session: MusicAccountSession) async throws -> ResolvedMusicStream {
        let data = try await qishuiData("/luna/pc/track_v2", session, query: [("track_id", id)])
        let track = data["track"] ?? data["track_info"]
        let duration = track?["duration"]?.double ?? 0
        let range = track?["playable_range"]
        if let start = range?["start"]?.double, start > 0 { throw MusicProviderError.noResource }
        if let allowed = range?["duration"]?.double, allowed > 0, duration > allowed + 1000 { throw MusicProviderError.noResource }
        guard let player = data["track_player"] else { throw MusicProviderError.noResource }
        var model = player["video_model"] ?? player
        if let text = model.string, let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) { model = decoded }
        let rows = (model.array ?? []) + model.accountRows(["PlayInfoList", "play_info_list", "audio_list", "video_list", "url_list"])
        let available = rows.compactMap { row -> (URL, Double, Bool)? in
            guard row.accountValue("play_auth", "PlayAuth", "spade_a") == nil, row["encrypt_info"]?.object == nil,
                  row["EncryptInfo"]?.object == nil else { return nil }
            let address = row.accountValue("main_url", "main_play_url", "MainPlayUrl", "MainUrl", "url", "backup_url")
            guard let url = try? Self.streamURL(address) else { return nil }
            let seconds = row["duration"]?.double ?? row["Duration"]?.double ?? row["video_duration"]?.double
            if let seconds, seconds > 0, (seconds > 1000 ? seconds : seconds * 1000) + 1000 < duration { return nil }
            let codec = row.accountValue("codec_type", "format", "Format")?.lowercased() ?? ""
            return (url, row["bitrate"]?.double ?? row["Bitrate"]?.double ?? 0, ["flac", "alac"].contains(codec))
        }
        let streams = quality == .lossless ? available : available.filter { !$0.2 }
        let ordered = streams.sorted { quality == .standard ? $0.1 < $1.1 : ($0.2 ? 1 : 0, $0.1) > ($1.2 ? 1 : 0, $1.1) }
        guard let stream = ordered.first else { throw MusicProviderError.noResource }
        return ResolvedMusicStream(url: stream.0)
    }
}
