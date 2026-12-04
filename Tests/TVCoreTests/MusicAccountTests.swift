import Foundation
import Testing
@testable import TVCore

private struct MusicAccountFixture: MusicTransport {
    var emptyRadio = false

    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let path = url.path
        let track = #"{"FileHash":"00000000000000000000000000000001","AlbumAudioID":"319","SongName":"山海","SingerName":"草东没有派对","Duration":247000}"#
        let cloudTrack = #"{"name":"草东没有派对 - 山海","audio_info":{"file_hash":"00000000000000000000000000000001","album_audio_id":319,"duration":247}}"#
        let body: String
        switch path {
        case "/v2/qrcode":
            #expect(url.host == "login-user.kugou.com")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            body = #"{"status":1,"data":{"qrcode":"fixture-scan"}}"#
        case "/v2/get_userinfo_qrcode":
            #expect(query.first(where: { $0.name == "qrcode" })?.value == "fixture-scan")
            body = #"{"status":1,"data":{"userid":"123","token":"fixture-token","nickname":"测试听众"}}"#
        case "/v7/get_all_list":
            #expect(url.host == "gateway.kugou.com")
            #expect(query.first(where: { $0.name == "userid" })?.value == "123")
            body = #"{"status":1,"data":{"lists":[{"listid":91,"listname":"自建歌单","type":0},{"listid":92,"listname":"收藏歌单","type":1,"list_create_gid":"collection_999","count":1}]}}"#
        case "/pubsongs/v2/get_other_list_file_nofilt":
            let reference = query.first(where: { $0.name == "global_collection_id" })?.value
            #expect(reference == "collection_999" || reference == "collection_1001")
            body = #"{"status":1,"data":{"songs":[\#(cloudTrack)]}}"#
        case "/v4/get_list_all_file":
            let page = try #require(query.first(where: { $0.name == "page" })?.value.flatMap(Int.init))
            let first = (page - 1) * 200 + 1
            let songs = (first..<(first + (page < 4 ? 200 : 1))).map { number in
                let hash = String(format: "%032x", number)
                return #"{"FileHash":"\#(hash)","SongName":"Song \#(number)"}"#
            }
            body = #"{"status":1,"data":{"count":601,"songs":[\#(songs.joined(separator: ","))]}}"#
        case "/everyday_song_recommend":
            #expect(request.httpMethod == "POST")
            body = #"{"status":1,"data":{"recommend_list":[{"song_list":[\#(track)]}]}}"#
        case "/v2/personal_recommend":
            #expect(request.httpMethod == "POST")
            if emptyRadio || query.first(where: { $0.name == "appid" })?.value == "1005" {
                body = #"{"status":1,"data":{"personal_fm":[]}}"#
            } else {
                body = #"{"status":1,"data":{"personal_fm":{"audio_info":\#(track)}}}"#
            }
        case "/singlecardrec.service/v1/single_card_recommend":
            #expect(request.httpMethod == "POST")
            #expect(["1", "4"].contains(query.first(where: { $0.name == "card_id" })?.value ?? ""))
            body = #"{"status":1,"data":{"song_list":[\#(track)]}}"#
        case "/musicadservice/container/v1/newsong_publish":
            #expect(request.httpMethod == "POST")
            body = #"{"status":1,"data":[\#(track)]}"#
        case "/musicadservice/v1/mobile_newalbum_sp":
            #expect(request.httpMethod == "POST")
            #expect(query.allSatisfy { $0.name != "token" })
            body = #"{"status":1,"data":{"chn":[{"albumid":35,"albumname":"山海 EP","singername":"草东没有派对","imgurl":"//album.example/{size}/ep.png","songcount":1},{"albumid":36,"albumname":"华语新碟"}],"eur":[{"albumid":"37","albumname":"Another Album"},{"albumid":35,"albumname":"Duplicate"}],"jpn":[],"kor":[]}}"#
        case "/ocean/v6/singer/list":
            #expect(query.allSatisfy { $0.name != "token" })
            body = #"{"status":1,"data":{"info":[{"singer":[{"singerid":88,"singername":"草东没有派对","imgurl":"https://artist.example/{size}/picture.png"},{"singerid":"88","singername":"Duplicate"}]}]}}"#
        case "/v1/album_audio/lite":
            #expect(request.value(forHTTPHeaderField: "x-router") == "openapi.kugou.com")
            let payload = try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
            #expect(payload["album_id"]?.int == 35)
            body = #"{"status":1,"data":{"total":1,"songs":[{"base":{"album_id":35,"album_audio_id":319,"audio_name":"山海","author_name":"草东没有派对"},"audio_info":{"hash_128":"00000000000000000000000000000001","duration":247}},{"base":{"album_id":36,"album_audio_id":320,"audio_name":"Other album"},"audio_info":{"hash_128":"00000000000000000000000000000002"}}]}}"#
        case "/openapi/kmr/v2/audio_group/author":
            #expect(query.first(where: { $0.name == "author_id" })?.value == "88")
            body = #"{"status":1,"data":{"total":1,"songs":[{"album_id":35,"album_audio_id":319,"audio_name":"山海","author_name":"草东没有派对","audio_info":{"hash":"00000000000000000000000000000001","timelength":247000},"album_info":{"album_name":"山海 EP","cover":"https://album.example/{size}/ep.png"}}]}}"#
        case "/rank/list":
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            body = #"{"rank":{"list":[{"rankid":8888,"rankname":"TOP500","album_img_9":"https://album.example/{size}/cover.png"}]}}"#
        case "/rank/info":
            #expect(query.first(where: { $0.name == "rankid" })?.value == "8888")
            body = #"{"songs":{"list":[\#(track)]}}"#
        case "/plist/index":
            #expect(url.host == "m.kugou.com")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            body = #"{"plist":{"list":{"info":[{"specialid":1001,"specialname":"推荐歌单","songcount":1,"global_specialid":"collection_1001"}]}}}"#
        case "/v2/search/song":
            #expect(query.first(where: { $0.name == "keyword" })?.value == "山海 草东没有派对")
            body = #"{"status":1,"data":{"lists":[\#(track)]}}"#
        case "/v5/url":
            #expect(query.first(where: { $0.name == "hash" })?.value == "00000000000000000000000000000001")
            #expect(query.first(where: { $0.name == "album_audio_id" })?.value == "319")
            body = query.first(where: { $0.name == "appid" })?.value == "3116"
                ? #"{"status":1,"data":{"url":[]}}"#
                : #"{"status":1,"data":{"url":["","https://audio.example/song.mp3"]}}"#
        default:
            throw MusicProviderError.invalidResponse(path)
        }
        return MusicHTTPResponse(status: 200, headers: [:], body: Data(body.utf8))
    }
}

@Test func musicAccountKugouLoginLibraryAndRecommendations() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    #expect(try vault.account(.kugou) == nil)
    let login = try await client.startLogin(.kugou)
    guard case let .address(url) = login.code else { Issue.record("QR code is missing"); return }
    #expect(url.host == "h5.kugou.com")
    guard case let .confirmed(account) = try await login.poll() else { Issue.record("Login did not complete"); return }
    #expect(account.nickname == "测试听众")
    #expect(try vault.account(.kugou) == account)
    #expect(try vault.account(.qq) == nil)

    let library = try await client.playlists(.kugou)
    #expect(library.map(\.name) == ["自建歌单", "收藏歌单"])
    let created = try #require(library.first)
    let createdTracks = try await client.tracks(.playlist(created), platform: .kugou)
    #expect(createdTracks.count == 601)
    #expect(createdTracks.last?.title == "Song 601")
    let match = library.first(where: \.collected)
    let saved = try #require(match)
    let charts = try await client.kugouCharts()
    let chart = try #require(charts.first)
    #expect(chart.name == "TOP500")
    for feed in [.playlist(saved), .daily, .radio, .kugou(.forYou), .kugou(.newSongs),
                 .kugou(.hiddenGems), .kugou(.chart(chart))] as [MusicAccountFeed] {
        let songs = try await client.tracks(feed, platform: .kugou)
        let song = try #require(songs.first)
        #expect(song.title == "山海" && song.duration == 247)
        #expect(song.artistLine == "草东没有派对")
        #expect(song.accountMedia?.secondaryID == "319")
        #expect(song.accountMedia?.owner != "123")
    }
    let recommendations = try await client.recommendedPlaylists(.kugou)
    let recommendation = try #require(recommendations.first)
    #expect(recommendation.name == "推荐歌单")
    let recommendedTracks = try await client.tracks(.playlist(recommendation), platform: .kugou)
    #expect(recommendedTracks.map(\.title) == ["山海"])
    let track = try #require(recommendedTracks.first)
    let stream = try await client.stream("319", platform: .kugou, media: track.accountMedia, quality: .standard, track: track)
    #expect(stream.url.absoluteString == "https://audio.example/song.mp3")
    let emptyRadioClient = MusicAccountClient(transport: MusicAccountFixture(emptyRadio: true), vault: vault)
    let fallbackTracks = try await emptyRadioClient.tracks(.radio, platform: .kugou)
    #expect(fallbackTracks.map(\.title) == ["山海"])
    try vault.signOut(.kugou)
    #expect(try vault.account(.kugou) == nil)
    await #expect(throws: MusicProviderError.authRequired) { try await client.playlists(.kugou) }
}

@Test func musicAccountKugouNewAlbumsAndArtistsOpenTheirTracks() async throws {
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: MusicAccountVault(store: MemorySecretStore()))
    _ = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let albums = try await client.kugouNewAlbums()
    #expect(albums.map(\.collectionID) == ["35", "37", "36"])
    let album = try #require(albums.first)
    #expect(album.artwork?.absoluteString == "https://album.example/400/ep.png")
    #expect(album.subtitle == "草东没有派对" && album.trackCount == 1)
    let artists = try await client.kugouRecommendedArtists()
    #expect(artists.map(\.id) == ["88"])
    let artist = try #require(artists.first)
    #expect(artist.artwork?.absoluteString == "https://artist.example/400/picture.png")

    for feed in [MusicKugouFeed.album(album), .artist(artist)] {
        let songs = try await client.tracks(.kugou(feed), platform: .kugou)
        #expect(songs.map(\.title) == ["山海"])
        let song = try #require(songs.first)
        #expect(song.album == "山海 EP" && song.artistLine == "草东没有派对" && song.duration == 247)
        #expect(song.accountMedia?.albumID == "35" && song.accountMedia?.secondaryID == "319")
    }
}

private struct NeteaseSMSFixture: MusicTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        #expect(url.host == "music.163.com")
        #expect(request.httpMethod == "POST")
        let data = try #require(request.httpBody)
        let form = String(decoding: data, as: UTF8.self)
        switch url.path {
        case "/api/sms/captcha/sent":
            #expect(form.contains("cellphone=00000000000") && form.contains("ctcode=86"))
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            return MusicHTTPResponse(status: 200, headers: ["set-cookie": "NMTID=attempt; Path=/; Secure"], body: Data(#"{"code":200}"#.utf8))
        case "/api/w/login/cellphone":
            #expect(form.contains("phone=00000000000") && form.contains("countrycode=86"))
            #expect(request.value(forHTTPHeaderField: "Cookie") == "NMTID=attempt")
            if form.contains("captcha=000000") {
                return MusicHTTPResponse(status: 200, headers: [:], body: Data(#"{"code":503}"#.utf8))
            }
            #expect(form.contains("captcha=123456"))
            return MusicHTTPResponse(status: 200, headers: ["set-cookie": "MUSIC_U=authenticated; Path=/; Secure"],
                                     body: Data(#"{"code":200,"profile":{"userId":456,"nickname":"SMS listener"}}"#.utf8))
        default:
            throw MusicProviderError.invalidResponse(url.path)
        }
    }
}

@Test func musicAccountNeteaseSMSConfirmsAndPersistsOnlyTheSession() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: NeteaseSMSFixture(), vault: vault)
    await #expect(throws: NeteaseSMSError.invalidPhone) { try await client.sendNeteaseSMS(to: "text", countryCode: "+86") }
    let attempt = try await client.sendNeteaseSMS(to: "000 0000 0000", countryCode: "+86")
    #expect(try vault.account(.netease) == nil)
    await #expect(throws: NeteaseSMSError.invalidCode) { try await attempt.confirm(code: "000000") }
    #expect(try vault.account(.netease) == nil)
    let account = try await attempt.confirm(code: "123456")
    #expect(account.nickname == "SMS listener")
    #expect(try vault.account(.netease) == account)
    let stored = try vault.session(.netease)
    #expect(stored?.fields == ["userid": "456", "nickname": "SMS listener", "MUSIC_U": "authenticated"])
}

private actor KugouSMSFixture: MusicTransport {
    private var mid: String?

    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        let payloadData = try #require(request.httpBody)
        let json = try JSONDecoder().decode(JSONValue.self, from: payloadData)
        let response: String
        #expect(request.httpMethod == "POST")
        switch url.path {
        case "/v7/send_mobile_code":
            #expect(url.host == "login-user.kugou.com")
            #expect(url.scheme == "https")
            #expect(json["mobile"]?.string == "10000000000")
            #expect(json["businessid"]?.int == 5)
            mid = request.value(forHTTPHeaderField: "mid")
            #expect(mid != nil)
            response = #"{"status":1}"#
        case "/v7/login_by_verifycode":
            #expect(url.host == "loginserviceretry.kugou.com")
            #expect(url.scheme == "https")
            #expect(request.value(forHTTPHeaderField: "mid") == mid)
            #expect(json["mobile"]?.string == "10*****0")
            #expect(json["code"] == nil)
            #expect(json["pk"]?.string?.utf8.count == 256)
            #expect(json["params"]?.string.flatMap(Data.init(hex:))?.isEmpty == false)
            switch json["userid"]?.string {
            case "222": response = #"{"status":1,"data":{"userid":222,"token":"confirmed-session","nickname":"Second listener","dfid":"server-device"}}"#
            case "111": response = #"{"status":1,"data":{"userid":222,"token":"wrong-account"}}"#
            default: response = #"{"status":0,"data":{"info_list":[{"userid":111,"nickname":"First listener"},{"userid":222,"nickname":"Second listener"}]}}"#
            }
        case "/v7/get_all_list":
            #expect(url.host == "gateway.kugou.com")
            #expect(json["userid"]?.int == 222)
            #expect(json["token"]?.string == "confirmed-session")
            #expect(request.value(forHTTPHeaderField: "mid") == mid)
            #expect(request.value(forHTTPHeaderField: "dfid") == "server-device")
            response = #"{"status":1,"data":{"lists":[{"listid":92,"listname":"Saved playlist","type":1}]}}"#
        default:
            throw MusicProviderError.invalidResponse(url.path)
        }
        return MusicHTTPResponse(status: 200, headers: [:], body: Data(response.utf8))
    }
}

@Test func musicAccountKugouSMSSelectsTheAccountAndKeepsItsPlaylists() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: KugouSMSFixture(), vault: vault)
    await #expect(throws: KugouSMSError.invalidPhone) { try await client.sendKugouSMS(to: "+1 555 0100") }
    let attempt = try await client.sendKugouSMS(to: "100 0000 0000")
    await #expect(throws: KugouSMSError.invalidCode) { try await attempt.confirm(code: "text") }
    let result = try await attempt.confirm(code: "123456")
    guard case .chooseAccount(let options) = result else { Issue.record("Expected account selection"); return }
    #expect(options.map(\.id) == ["111", "222"])
    #expect(try vault.account(.kugou) == nil)
    let first = try #require(options.first)
    await #expect(throws: KugouSMSError.accountMismatch) { try await attempt.confirm(code: "123456", account: first) }
    #expect(try vault.account(.kugou) == nil)
    let second = try #require(options.last)
    guard case .signedIn(let account) = try await attempt.confirm(code: "123456", account: second) else {
        Issue.record("Expected the selected account to sign in"); return
    }
    #expect(try vault.account(.kugou) == account)
    #expect(account.nickname == "Second listener")
    let playlists = try await client.playlists(.kugou)
    #expect(playlists.first?.collected == true)
}

@Test func musicAccountKugouSMSReadsEncryptedCredentials() throws {
    let key = "0123456789abcdef0123456789abcdef"
    let iv = "0123456789abcdef"
    let data = Data(#"{"token":"encrypted-session","userid":222}"#.utf8)
    let sealed = try ScriptCrypto.aes(encrypt: true, ecb: false, padding: true, key: Data(key.utf8), iv: Data(iv.utf8), data: data)
    let hex = sealed.map { String(format: "%02x", $0) }.joined()
    let fields = try MusicAccountClient.kugouSMSCredentials(.object(["nickname": .string("Listener"), "secu_params": .string(hex)]), key: key, iv: iv)
    #expect(fields["userid"]?.int == 222)
    #expect(fields["token"]?.string == "encrypted-session")
    #expect(fields["nickname"]?.string == "Listener")
}

@Test func musicAccountReadsLoginCookiesFromLowercaseHTTPHeaders() {
    let response = MusicHTTPResponse(status: 200, headers: ["set-cookie": "example=first; Path=/; Secure"], body: Data())
    let url = URL(string: "https://music.163.com/")!
    #expect(MusicAccountClient.cookies(response, at: url) == ["example": "first"])
}
