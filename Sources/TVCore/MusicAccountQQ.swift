import Foundation

extension MusicAccountClient {
    private static let qqLogin = "https://ssl.ptlogin2.qq.com"
    private static let qqGateway = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private static let qqLoginHeaders = ["Referer": "https://xui.ptlogin2.qq.com/"]

    func qqQR() async throws -> MusicAccountQRState {
        let address = Self.qqLogin + "/ptqrshow"
        let response = try await request(address, query: [
            ("appid", "716027609"), ("e", "2"), ("l", "M"), ("s", "3"), ("d", "72"), ("v", "4"),
            ("t", String(Double.random(in: 0...1))), ("daid", "383"), ("pt_3rd_aid", "100497308"),
        ], headers: Self.qqLoginHeaders)
        guard let signature = Self.cookies(response, at: URL(string: address)!)["qrsig"], !signature.isEmpty else {
            throw MusicProviderError.invalidResponse("QQ QR code")
        }
        return MusicAccountQRState(code: .image(response.body), key: signature)
    }

    func qqPoll(_ state: MusicAccountQRState) async throws -> (MusicAccountPoll, MusicAccountQRState) {
        var headers = Self.qqLoginHeaders
        headers["Cookie"] = "qrsig=" + state.key
        let response = try await request(Self.qqLogin + "/ptqrlogin", query: [
            ("u1", "https://graph.qq.com/oauth2.0/login_jump"), ("ptqrtoken", String(Self.qqHash(state.key, seed: 0))),
            ("ptredirect", "0"), ("h", "1"), ("t", "1"), ("g", "1"), ("from_ui", "1"), ("ptlang", "2052"),
            ("action", "0-0-" + String(Int64(Date().timeIntervalSince1970 * 1000))), ("js_ver", "22080914"),
            ("js_type", "1"), ("pt_uistyle", "40"), ("aid", "716027609"), ("daid", "383"), ("pt_3rd_aid", "100497308"),
        ], headers: headers)
        let text = String(decoding: response.body, as: UTF8.self)
        let parts = text.split(separator: "'", omittingEmptySubsequences: false)
        guard parts.count >= 6 else { throw MusicProviderError.invalidResponse("QQ QR status") }
        switch parts[1] {
        case "65", "68": return (.expired, state)
        case "67": return (.scanned, state)
        case "66": return (.waiting, state)
        case "0":
            guard let redirect = URL(string: String(parts[5])) else { throw MusicProviderError.invalidResponse("QQ authorization") }
            let name = parts.count > 11 ? String(parts[11]) : ""
            return (.confirmed(try await qqAuthorize(redirect, signature: state.key, nickname: name)), state)
        default: throw MusicProviderError.invalidResponse("QQ QR status")
        }
    }

    private static let qqAuthorizationSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: MusicQQNoRedirect(), delegateQueue: nil)
    }()

    private func qqAuthorize(_ redirect: URL, signature: String, nickname: String) async throws -> [String: String] {
        var cookies: [HTTPCookie] = []
        func values(for url: URL) -> [String: String] {
            let host = url.host ?? ""
            return cookies.reduce(into: [:]) { result, cookie in
                let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)),
                      url.path.hasPrefix(cookie.path) else { return }
                result[cookie.name] = cookie.value
            }
        }
        func send(_ url: URL, _ body: Data? = nil) async throws -> HTTPURLResponse {
            let host = url.host ?? ""
            guard url.scheme == "https", url.user == nil, url.password == nil,
                  host == "qq.com" || host.hasSuffix(".qq.com") else { throw MusicProviderError.authRequired }
            var headers = Self.qqLoginHeaders
            var fields = values(for: url)
            if url.path == "/check_sig" { fields["qrsig"] = signature }
            headers["Cookie"] = Self.cookieHeader(fields)
            if body != nil { headers["Content-Type"] = "application/x-www-form-urlencoded"; headers["Referer"] = "https://graph.qq.com/" }
            var urlRequest = MusicHTTP.request(url, timeout: 15, headers: headers)
            if let body { urlRequest.httpMethod = "POST"; urlRequest.httpBody = body }
            let (_, raw) = try await Self.qqAuthorizationSession.data(for: urlRequest)
            guard let response = raw as? HTTPURLResponse, (200..<400).contains(response.statusCode) else { throw MusicProviderError.authRequired }
            let headersByName = response.allHeaderFields.reduce(into: [String: String]()) { $0[String(describing: $1.key)] = String(describing: $1.value) }
            cookies += HTTPCookie.cookies(withResponseHeaderFields: headersByName, for: url)
            return response
        }
        var next = redirect
        for _ in 0..<6 {
            let response = try await send(next)
            guard let location = response.value(forHTTPHeaderField: "Location"),
                  let following = URL(string: location, relativeTo: next)?.absoluteURL else { break }
            next = following
        }
        let authorization = URL(string: "https://graph.qq.com/oauth2.0/authorize")!
        let graph = values(for: authorization)
        guard let secret = graph["p_skey"] ?? graph["skey"], !secret.isEmpty else { throw MusicProviderError.authRequired }
        let response = try await send(authorization, Self.form([
            "response_type": "code", "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "all", "state": UUID().uuidString, "switch": "", "from_ptlogin": "1", "src": "1",
            "update_auth": "1", "openapi": "80901010_1030", "g_tk": String(Self.qqHash(secret, seed: 5381)),
            "auth_time": String(Int64(Date().timeIntervalSince1970 * 1000)), "ui": UUID().uuidString,
        ]))
        guard let location = response.value(forHTTPHeaderField: "Location"),
              let callback = URLComponents(string: location), callback.host == "y.qq.com",
              let code = callback.queryItems?.first(where: { $0.name == "code" })?.value else { throw MusicProviderError.authRequired }
        let data = try await qqCall("QQConnectLogin.LoginServer", "QQLogin", ["code": code], nil)
        guard let uid = data.accountValue("str_musicid", "musicid"), let key = data.accountValue("musickey") else {
            throw MusicProviderError.authRequired
        }
        return ["userid": uid, "token": key, "nickname": nickname,
                "encryptUin": data.accountValue("encryptUin") ?? "", "loginType": data.accountValue("loginType") ?? "1"]
    }

    private static func qqHash(_ text: String, seed: UInt32) -> UInt32 {
        text.utf8.reduce(seed) { $0 &* 33 &+ UInt32($1) } & 0x7FFF_FFFF
    }

    private func qqCall(_ module: String, _ method: String, _ params: [String: Any], _ session: MusicAccountSession?) async throws -> JSONValue {
        var headers = ["Referer": "https://y.qq.com/", "Content-Type": "application/json"]
        var common: [String: Any] = ["ct": 24, "cv": 0, "platform": "yqq", "format": "json"]
        if let session {
            let id = session.userID
            let key = session.token
            let login = session.fields["loginType"] ?? "1"
            common["uin"] = Int64(id) ?? 0
            common["g_tk"] = Self.qqHash(key, seed: 5381)
            common["authst"] = key
            common["tmeLoginType"] = Int(login) ?? 1
            common["qq"] = id
            headers["Cookie"] = Self.cookieHeader(["uin": id, "qqmusic_uin": id, "qm_keyst": key, "qqmusic_key": key, "music_login_type": login])
        }
        let body = try JSONSerialization.data(withJSONObject: ["comm": common, "req": ["module": module, "method": method, "param": params]])
        let json = try await json(request(Self.qqGateway, headers: headers, body: body))
        let code = json[path: "req", "code"]?.int ?? json["code"]?.int ?? -1
        if [1000, 4000, 104400, 104401].contains(code) { throw MusicProviderError.authRequired }
        guard code == 0, let data = json[path: "req", "data"] else { throw MusicProviderError.invalidResponse("QQ \(method) code \(code)") }
        return data
    }

    func qqPlaylists(_ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        async let own = qqPlaylistGroup(1, session)
        async let saved = qqPlaylistGroup(2, session)
        async let liked = try? qqPlaylistGroup(3, session)
        let (created, collected, favorites) = try await (own, saved, liked)
        var seen = Set<String>()
        return ((favorites ?? []) + created + collected).filter { seen.insert($0.id).inserted }
    }

    private func qqPlaylistGroup(_ group: Int, _ session: MusicAccountSession) async throws -> [MusicAccountPlaylist] {
        let uid = Int64(session.userID) ?? 0
        var result: [MusicAccountPlaylist] = []
        var seen = Set<String>()
        for offset in stride(from: 0, to: 2_000, by: 100) {
            let data: JSONValue
            if group == 2, let encrypted = session.fields["encryptUin"], !encrypted.isEmpty {
                do {
                    data = try await qqCall("music.musicasset.PlaylistFavRead", "CgiGetPlaylistFavInfo",
                                            ["uin": encrypted, "offset": offset, "size": 100], session)
                } catch let error as MusicProviderError where error != .authRequired {
                    data = try await qqCall("music.musichallSong.PlayListDataServer", "GetUserPlaylist",
                                            ["uin": uid, "sin": offset, "size": 100, "order": group], session)
                }
            } else {
                data = try await qqCall("music.musichallSong.PlayListDataServer", "GetUserPlaylist",
                                        ["uin": uid, "sin": offset, "size": 100, "order": group], session)
            }
            let rows = data.accountRows(["disslist", "cdlist", "v_playlist", "v_list", "playlist", "playlists", "list"])
            let lists = rows.compactMap { Self.qqPlaylist($0, collected: group == 2) }.filter { seen.insert($0.id).inserted }
            result += lists
            if rows.count < 100 || lists.isEmpty { break }
        }
        return result
    }

    static func qqPlaylist(_ row: JSONValue, collected: Bool) -> MusicAccountPlaylist? {
        let name = row.accountValue("dirName", "diss_name", "dissname", "name", "title", "dissName")
        let directory = row.accountValue("dirid", "dirId")
        let id = row.accountValue("dissid", "diss_id", "dissId", "tid", "id")
        guard let id = directory == "201" ? "liked" : id, id != "0", let name, !name.isEmpty else { return nil }
        return MusicAccountPlaylist(id: id, name: MusicText.plain(name),
                                    artwork: artwork(row.accountValue("diss_cover", "dir_pic_url", "logo", "picUrl", "picurl", "pic_url", "cover", "cover_url", "imgurl")),
                                    count: row.accountValue("songNum", "song_cnt", "songnum", "total_song_num", "song_count").flatMap(Int.init),
                                    collected: collected, reference: collected ? nil : directory)
    }

    func qqTracks(_ feed: MusicAccountFeed, _ session: MusicAccountSession) async throws -> [MusicTrack] {
        let rows: [JSONValue]
        switch feed {
        case .kugou: throw MusicProviderError.noResource
        case .daily:
            rows = try await qqCall("music.srfDissInfo.aiDissInfo", "uniform_get_Dissinfo",
                      ["dirid": 202, "optype": 3, "tag": 1, "userinfo": 0, "pic_dpi": 300], session)["songlist"]?.array ?? []
        case .radio:
            rows = try await qqCall("music.recommend.TrackRelationServer", "GetRadarSong",
                                    ["Page": 1, "ReqType": 0, "FavSongs": [], "EntranceSongs": []], session)["VecSongs"]?.array ?? []
        case .playlist(let playlist):
            var params: [String: Any] = ["disstid": Int64(playlist.id) ?? 0, "userinfo": 0, "tag": 1, "is_pc": 1,
                                        "song_begin": 0, "song_num": MusicCollections.trackLimit, "onlysonglist": 0]
            if let directory = playlist.reference.flatMap(Int.init) { params["dirid"] = directory; params["optype"] = 3 }
            rows = try await qqCall("music.srfDissInfo.aiDissInfo", "uniform_get_Dissinfo", params, session)["songlist"]?.array ?? []
        }
        return rows.compactMap { item in
            let row = item["Track"] ?? item["songInfo"] ?? item["songinfo"] ?? item
            var track = QQMusicCatalog.track(row)
            track?.accountMedia = MusicAccountMedia(platform: .qq, owner: session.owner, secondaryID: row[path: "file", "media_mid"]?.string)
            return track
        }
    }

    func qqStream(_ id: String, _ media: MusicAccountMedia?, _ quality: MusicAudioQuality, _ session: MusicAccountSession) async throws -> ResolvedMusicStream {
        let prefix = switch quality { case .lossless: "F000"; case .high: "M800"; case .standard: "M500" }
        let suffix = quality == .lossless ? ".flac" : ".mp3"
        let media = media?.secondaryID ?? id
        var seen = Set<String>()
        let names = [prefix + id + media + suffix, prefix + media + suffix, prefix + id + id + suffix, prefix + id + suffix]
            .filter { seen.insert($0).inserted }
        let result = try await qqCall("vkey.GetVkeyServer", "CgiGetVkey", [
            "filename": names, "guid": String(UInt64.random(in: 1_000_000_000...9_999_999_999)),
            "songmid": Array(repeating: id, count: names.count), "songtype": Array(repeating: 0, count: names.count),
            "uin": session.userID, "loginflag": 1, "platform": "20",
        ], session)
        let path = result["midurlinfo"]?.array?.lazy.compactMap { $0["purl"]?.accountString }.first
        guard let path else { throw MusicProviderError.noResource }
        if let url = Self.artwork(path), url.host != nil { return ResolvedMusicStream(url: url) }
        guard let server = result["sip"]?.array?.lazy.compactMap({ Self.artwork($0.string) }).first,
              let url = URL(string: path, relativeTo: server)?.absoluteURL, url.host == server.host else { throw MusicProviderError.noResource }
        return ResolvedMusicStream(url: url, headers: ["Referer": "https://y.qq.com/"])
    }
}

private final class MusicQQNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
