import Foundation
import CryptoKit
import Testing
@testable import TVCore

private struct MusicAccountFixture: MusicTransport {
    enum Playback { case tracker, web, baseHash }

    var emptyRadio = false
    var rejectsWrite = false
    var hasFavorites = false
    var playback: Playback = .tracker
    var emptyCloud = false
    var hasPlaylistPositions = false

    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let path = url.path
        let track = #"{"FileHash":"00000000000000000000000000000001","HQFileHash":"0000000000000000000000000000000a","SQFileHash":"0000000000000000000000000000000b","AlbumAudioID":"319","SongName":"山海","SingerName":"草东没有派对","Duration":247000}"#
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
            let favoriteLists = hasFavorites ? #",{"listid":93,"listname":"默认收藏","type":0},{"listid":94,"listname":"我喜歡的歌單","type":0},{"listid":95,"listname":"我喜欢","type":1}"# : ""
            body = #"{"status":1,"data":{"lists":[{"listid":91,"listname":"自建歌单","type":0},{"listid":92,"listname":"收藏歌单","type":"1","global_collection_id":"collection_saved_copy","list_create_gid":"collection_999","count":1}\#(favoriteLists)]}}"#
        case "/v4/follow_list":
            #expect(url.host == "gateway.kugou.com")
            #expect(request.value(forHTTPHeaderField: "x-router") == "relationuser.kugou.com")
            #expect(query.first(where: { $0.name == "plat" })?.value == "1")
            let bytes = try #require(request.httpBody)
            let payload = try JSONDecoder().decode(JSONValue.self, from: bytes)
            #expect(payload["userid"]?.string == "123")
            #expect(payload["p"]?.string?.count == 256)
            body = #"{"status":1,"data":{"info":[{"singerid":88,"nickname":"草东没有派对","k_pic":"//artist.example/{size}/picture.png"},{"singer_id":"88","singername":"Duplicate"},{"singer_id":"89","singername":"Another Singer"}]}}"#
        case "/v1/get_list":
            #expect(url.host == "mcloudservice.kugou.com")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            #expect(query.first(where: { $0.name == "p" })?.value?.count == 256)
            #expect(query.allSatisfy { !["userid", "token", "signature"].contains($0.name) })
            let ciphertext = try #require(request.httpBody)
            #expect(!ciphertext.isEmpty && ciphertext.count.isMultiple(of: 16))
            body = emptyCloud ? #"{"status":1,"data":{"list_count":0,"list":""}}"#
                : #"{"status":1,"data":{"list_count":2,"list":[{"hash_std":"00000000000000000000000000000001","name":"草东没有派对 - 山海.flac","audio_id":100,"album_audio_id":200,"timelen":247000},{"hash":"00000000000000000000000000000002","audio_name":"Private 2.flac","audio_id":101}]}}"#
        case "/bsstrackercdngz/v2/query_musicclound_url":
            #expect(query.first(where: { $0.name == "album_audio_id" })?.value == "200")
            #expect(query.first(where: { $0.name == "audio_id" })?.value == "100")
            #expect(query.first(where: { $0.name == "name" })?.value == "草东没有派对 - 山海.flac")
            body = #"{"status":1,"data":{"url":"https://audio.example/private.flac"}}"#
        case "/risk/v2/r_register_dev", "/v6/add_song":
            let registration = path == "/risk/v2/r_register_dev"
            #expect(url.host == (registration ? "userservice.kugou.com" : "gateway.kugou.com"))
            #expect(request.value(forHTTPHeaderField: "x-router") == (registration ? "userservice.kugou.com" : "cloudlist.service.kugou.com"))
            #expect(request.httpMethod == "POST")
            var signed = Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } })
            let signature = signed.removeValue(forKey: "signature")
            #expect(signed["appid"] == "3116" && signed["clientver"] == "11440")
            #expect(signed["dfid"] == (registration ? "-" : "fixture-dfid"))
            #expect(signed["mid"] == "fixture-mid" && signed["userid"] == "123")
            let bytes = try #require(request.httpBody)
            let salt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
            let fields = signed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined()
            let digest = Insecure.MD5.hash(data: Data((salt + fields + String(decoding: bytes, as: UTF8.self) + salt).utf8))
            #expect(signature == digest.map { String(format: "%02x", $0) }.joined())
            if registration {
                let encrypted = try #require(Data(base64Encoded: bytes))
                #expect(!encrypted.isEmpty && encrypted.count.isMultiple(of: 16))
                #expect(signed["p"]?.count == 256)
                body = #"{"status":1,"data":{"dfid":"fixture-dfid"}}"#
            } else {
                let payload = try JSONDecoder().decode(JSONValue.self, from: bytes)
                #expect(payload["listid"]?.int == (hasFavorites ? 94 : 91) && payload["userid"]?.int == 123)
                let songs = try #require(payload["data"]?.array)
                #expect(songs.count == 1)
                #expect(songs.first?["hash"]?.string == "00000000000000000000000000000001")
                #expect(songs.first?["mixsongid"]?.int == 319)
                body = rejectsWrite ? #"{"status":0,"error_code":20018}"# : #"{"status":1,"error_code":0}"#
            }
        case "/pubsongs/v2/get_other_list_file_nofilt":
            let reference = query.first(where: { $0.name == "global_collection_id" })?.value
            #expect(reference == "collection_999" || reference == "collection_1001")
            body = #"{"status":1,"data":{"songs":[\#(cloudTrack)]}}"#
        case "/v4/get_list_all_file":
            if hasFavorites {
                #expect(query.first(where: { $0.name == "listid" })?.value == "94")
                body = #"{"status":1,"data":{"songs":[\#(cloudTrack)]}}"#
                break
            }
            let page = try #require(query.first(where: { $0.name == "page" })?.value.flatMap(Int.init))
            let first = (page - 1) * 200 + 1
            let songs = (first..<(first + (page < 4 ? 200 : 1))).map { number in
                let hash = String(format: "%032x", number)
                let name = switch number {
                case 1: #""FileName":"歌手 - Song.1.MP3","AlbumAudioID":319,"Duration":247000,"hash_128":"0000000000000000000000000000000a""#
                case 2: #""SongName":"Song 2.flac""#
                case 3: #""SongName":"Song 3.2026""#
                default: #""SongName":"Song \#(number)""#
                }
                let position = switch number {
                case 1: #","fsort":"40","sort":1"#
                case 2: #","sort":30"#
                case 3: #","position":30"#
                case 201: #","position":10"#
                case 202: #","fsort":20"#
                default: ""
                }
                return #"{"FileHash":"\#(hash)",\#(name)\#(hasPlaylistPositions ? position : "")}"#
            }
            body = #"{"status":1,"data":{"count":601,"songs":[\#(songs.joined(separator: ","))]}}"#
        case "/search":
            #expect(url.host == "lyrics.kugou.com")
            let params = Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } })
            #expect(params["album_audio_id"] == "319")
            #expect(params["duration"] == "247000")
            if params["hash"] == "" {
                #expect(params["keyword"] == "歌手 - Song.1")
                body = #"{"candidates":[{"id":1,"accesskey":"wrong","song":"Song.1","singer":"另一位歌手","duration":247000},{"id":2,"accesskey":"wrong","song":"Song.1","singer":"歌手","duration":300000},{"id":101,"accesskey":"fixture-access","song":"Song.1","singer":"歌手","duration":247000}]}"#
            } else {
                #expect(params["hash"] == "0000000000000000000000000000000A")
                #expect(params["keyword"] == "")
                body = #"{"data":{"candidates":[{"id":101,"accesskey":"fixture-access"}]}}"#
            }
        case "/download":
            #expect(url.host == "lyrics.kugou.com")
            let params = Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } })
            #expect(params["id"] == "101" && params["accesskey"] == "fixture-access" && params["fmt"] == "lrc")
            let content = Data("\u{FEFF}[00:02.50]第一句\n[00:05.00]第二句".utf8).base64EncodedString()
            body = #"{"content":"\#(content)"}"#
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
        case "/kmr/v1/author/albums":
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "x-router") == "openapi.kugou.com")
            let payload = try JSONDecoder().decode(JSONValue.self, from: #require(request.httpBody))
            #expect(payload["author_id"]?.int == 88 && payload["sort"]?.int == 1)
            #expect(payload["pagesize"]?.int == 30)
            switch payload["page"]?.int {
            case 1:
                body = #"{"status":1,"total":31,"data":[{"album_id":35,"album_name":"山海 EP","author_name":"草东没有派对","sizable_cover":"http://album.example/{size}/ep.png","publish_date":"2025-04-10"}]}"#
            case 2:
                body = #"{"status":1,"total":31,"data":[{"album_id":"35","album_name":"重复专辑"},{"album_id":"39","album_name":"另一张专辑"}]}"#
            default:
                throw MusicProviderError.invalidResponse("Unexpected Kugou artist albums page")
            }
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
            #expect(request.value(forHTTPHeaderField: "x-router") == "complexsearch.kugou.com")
            #expect(query.first(where: { $0.name == "userid" })?.value == "123")
            let keyword = query.first(where: { $0.name == "keyword" })?.value
            let page = query.first(where: { $0.name == "page" })?.value
            switch (keyword, page) {
            case ("山海 草东没有派对", "1"):
                body = #"{"status":1,"data":{"lists":[\#(track)]}}"#
            case ("山海", "1"):
                #expect(query.first(where: { $0.name == "pagesize" })?.value == "15")
                body = #"{"status":1,"data":{"total":16,"lists":[\#(track)]}}"#
            case ("山海", "2"):
                let next = #"{"FileHash":"00000000000000000000000000000002","SongName":"山海 (现场)"}"#
                body = #"{"status":1,"data":{"total":16,"lists":[\#(next)]}}"#
            case ("分类", "1"):
                #expect(query.first(where: { $0.name == "pagesize" })?.value == "100")
                body = #"{"status":1,"data":{"total":102,"lists":[{"FileHash":"00000000000000000000000000000001","SongName":"第一首","HeatLevel":3,"OwnerCount":1000},{"FileHash":"00000000000000000000000000000002","SongName":"第二首","HeatLevel":6,"OwnerCount":50}]}}"#
            case ("分类", "2"):
                body = #"{"status":1,"data":{"total":102,"lists":[{"FileHash":"00000000000000000000000000000003","SongName":"第三首","HeatLevel":6,"OwnerCount":90},{"FileHash":"00000000000000000000000000000002","SongName":"第二首","HeatLevel":6,"OwnerCount":50}]}}"#
            default:
                throw MusicProviderError.invalidResponse("Unexpected Kugou search")
            }
        case "/v1/search/author":
            #expect(request.value(forHTTPHeaderField: "x-router") == "complexsearch.kugou.com")
            #expect(query.first(where: { $0.name == "keyword" })?.value == "分类")
            body = #"{"status":1,"data":{"total":1,"lists":[{"AuthorId":88,"AuthorName":"草东没有派对","Avatar":"https://artist.example/{size}/picture.png"}]}}"#
        case "/v1/search/album":
            #expect(query.first(where: { $0.name == "keyword" })?.value == "分类")
            body = #"{"status":1,"data":{"total":4,"lists":[{"albumid":36,"albumname":"无日期"},{"albumid":37,"albumname":"早期","publish_time":"2024-01-01"},{"albumid":35,"albumname":"山海 EP","singer":"草东没有派对","publish_time":"2025-04-10","img":"https://album.example/{size}/ep.png","songcount":1},{"albumid":38,"albumname":"年末","publish_time":"2024-12-20 08:00:00"}]}}"#
        case "/v1/search/special":
            #expect(query.first(where: { $0.name == "keyword" })?.value == "分类")
            body = #"{"status":1,"data":{"total":1,"lists":[{"specialid":1001,"gid":"collection_1001","specialname":"找到的歌单","song_count":1}]}}"#
        case "/v5/url":
            let quality = query.first(where: { $0.name == "quality" })?.value
            let hashes = ["128": "00000000000000000000000000000001", "320": "0000000000000000000000000000000a",
                          "flac": "0000000000000000000000000000000b"]
            let hash = query.first(where: { $0.name == "hash" })?.value
            let expectsBase = playback == .baseHash && hash == hashes["128"]
            if !expectsBase { #expect(hash == quality.flatMap { hashes[$0] }) }
            #expect(query.first(where: { $0.name == "album_audio_id" })?.value == "319")
            let unavailable = playback == .web || playback == .baseHash && !expectsBase
            body = unavailable || query.first(where: { $0.name == "appid" })?.value == "3116"
                ? #"{"status":1,"data":{"url":[]}}"#
                : #"{"status":1,"data":{"url":["","https://audio.example/song.mp3"]}}"#
        case "/yy/index.php" where playback == .web:
            #expect(query.first(where: { $0.name == "hash" })?.value == "0000000000000000000000000000000B")
            body = #"{"status":1,"data":{"play_url":"https://audio.example/song.flac"}}"#
        default:
            throw MusicProviderError.invalidResponse(path)
        }
        return MusicHTTPResponse(status: 200, headers: [:], body: Data(body.utf8))
    }
}

@Test func musicAccountKugouCollectedArtistsOpenArtistTracks() async throws {
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: MusicAccountVault(store: MemorySecretStore()))
    let account = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let artists = try await client.kugouCollectedArtists(for: account)
    #expect(artists.map(\.id) == ["88", "89"])
    let artist = try #require(artists.first)
    #expect(artist.name == "草东没有派对" && artist.artwork?.absoluteString == "https://artist.example/240/picture.png")
    let tracks = try await client.tracks(.kugou(.artist(artist)), platform: .kugou)
    #expect(tracks.map(\.title) == ["山海"])
    _ = try client.save(["userid": "456", "token": "fixture-token"], for: .kugou)
    await #expect(throws: MusicProviderError.authRequired) { try await client.kugouCollectedArtists(for: account) }
}

@Test func musicAccountKugouCloudFilesPlayFromTheirOwnAccount() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    _ = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let feed = MusicAccountFeed.kugou(.cloud)
    let tracks = try await client.tracks(feed, platform: .kugou)
    #expect(tracks.map(\.title) == ["山海", "Private 2"])
    let track = try #require(tracks.first)
    #expect(track.isKugouCloudFile && track.artistLine == "草东没有派对" && track.duration == 247)
    let hash = try #require(track.ids[.kugou])
    #expect(track.id != "kugou:\(hash)")
    let saved = try JSONDecoder().decode(MusicTrack.self, from: JSONEncoder().encode(track))
    #expect(saved == track)
    let provider = MusicAccountStreamProvider(platforms: [.kugou], client: client)
    let stream = try await provider.resolve(hash, platform: .kugou, track: saved, quality: .standard)
    #expect(stream.url.absoluteString == "https://audio.example/private.flac")

    let emptyClient = MusicAccountClient(transport: MusicAccountFixture(emptyCloud: true), vault: vault)
    #expect(try await emptyClient.tracks(feed, platform: .kugou).isEmpty)
    _ = try client.save(["userid": "456", "token": "fixture-token"], for: .kugou)
    await #expect(throws: MusicProviderError.authRequired) {
        try await provider.resolve(hash, platform: .kugou, track: saved, quality: .standard)
    }
}

@Test func musicAccountKugouUsesTheRequestedQualityHash() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    let account = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let songs = try await client.searchKugouSongs("山海", account: account)
    let track = try #require(songs.tracks.first)
    let hash = try #require(track.ids[.kugou])
    #expect(hash == "00000000000000000000000000000001")

    let provider = MusicAccountStreamProvider(platforms: [.kugou], client: client)
    for quality in MusicAudioQuality.allCases {
        _ = try await provider.resolve(hash, platform: .kugou, track: track, quality: quality)
    }

    let webClient = MusicAccountClient(transport: MusicAccountFixture(playback: .web), vault: vault)
    let stream = try await webClient.stream(hash, platform: .kugou, media: track.accountMedia, quality: .lossless, track: track)
    #expect(stream.url.absoluteString == "https://audio.example/song.flac")

    let fallbackClient = MusicAccountClient(transport: MusicAccountFixture(playback: .baseHash), vault: vault)
    let fallback = try await fallbackClient.stream(hash, platform: .kugou, media: track.accountMedia, quality: .high, track: track)
    #expect(fallback.url.absoluteString == "https://audio.example/song.mp3")
}

@Test func musicAccountKugouSongSearchPagesWithinTheSelectedAccount() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    let credentials = ["userid": "123", "token": "fixture-token"]
    let account = try client.save(credentials, for: .kugou)

    let first = try await client.searchKugouSongs(" 山海 ", account: account)
    let track = try #require(first.tracks.first)
    #expect(track.title == "山海")
    #expect(Set(track.ids.keys) == [.kugou])
    #expect(track.accountMedia?.platform == .kugou)
    #expect(track.accountMedia?.secondaryID == "319")
    #expect(first.hasMore)

    let second = try await client.searchKugouSongs("山海", account: account, page: 2)
    #expect(second.tracks.map(\.title) == ["山海 (现场)"])
    #expect(!second.hasMore)

    _ = try client.save(credentials, for: .kugou)
    await #expect(throws: MusicProviderError.authRequired) {
        try await client.searchKugouSongs("山海", account: account)
    }
}

@Test func musicAccountKugouCategorizedSearchRanksAndOpensResults() async throws {
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: MusicAccountVault(store: MemorySecretStore()))
    let credentials = ["userid": "123", "token": "fixture-token"]
    let account = try client.save(credentials, for: .kugou)
    guard case .songs(let songs) = try await client.searchKugou(" 分类 ", kind: .songs, account: account),
          case .artists(let artists) = try await client.searchKugou("分类", kind: .artists, account: account),
          case .albums(let albums) = try await client.searchKugou("分类", kind: .albums, account: account),
          case .playlists(let playlists) = try await client.searchKugou("分类", kind: .playlists, account: account) else {
        Issue.record("Kugou search returned the wrong result category")
        return
    }
    #expect(songs.map(\.title) == ["第三首", "第二首", "第一首"])
    #expect(songs.first?.accountMedia?.platform == .kugou)
    #expect(albums.map(\.collectionID) == ["35", "38", "37", "36"])
    #expect(albums.first?.year == "2025" && albums.last?.year == nil)
    let album = try #require(albums.first)
    let artist = try #require(artists.first)
    let playlist = try #require(playlists.first)
    #expect(playlist.name == "找到的歌单" && playlist.reference == "collection_1001")
    for feed in [MusicAccountFeed.kugou(.album(album)), .kugou(.artist(artist)), .playlist(playlist)] {
        let tracks = try await client.tracks(feed, platform: .kugou)
        #expect(tracks.map(\.title) == ["山海"])
    }
}

@Test func musicAccountKugouArtistAlbumsFromSearchOpenAlbumTracks() async throws {
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: MusicAccountVault(store: MemorySecretStore()))
    let credentials = ["userid": "123", "token": "fixture-token"]
    let account = try client.save(credentials, for: .kugou)
    guard case .artists(let artists) = try await client.searchKugou("分类", kind: .artists, account: account) else {
        Issue.record("Kugou search returned the wrong result category")
        return
    }
    let artist = try #require(artists.first)
    let albums = try await client.kugouArtistAlbums(artist, account: account)
    #expect(albums.map(\.collectionID) == ["35", "39"])
    let album = try #require(albums.first)
    #expect(album.title == "山海 EP" && album.subtitle == artist.name && album.year == "2025")
    #expect(album.artwork?.absoluteString == "https://album.example/400/ep.png")
    let tracks = try await client.tracks(.kugou(.album(album)), platform: .kugou)
    #expect(tracks.map(\.title) == ["山海"])

    _ = try client.save(credentials, for: .kugou)
    await #expect(throws: MusicProviderError.authRequired) { try await client.kugouArtistAlbums(artist, account: account) }
}

@Test func musicAccountKugouFavoritesUseTheOwnedLikedSongsPlaylist() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(hasFavorites: true), vault: vault)
    let account = try client.save(["userid": "123", "token": "fixture-token", "KUGOU_API_MID": "fixture-mid"], for: .kugou)
    let tracks = try await client.tracks(.radio, platform: .kugou)
    let track = try #require(tracks.first)
    try await client.addToKugouFavorites(track, account: account)
    let favorites = try await client.kugouFavoriteTracks(for: account)
    #expect(favorites.map(\.title) == ["山海"])
    #expect(favorites.first?.kugouFavoriteIDs.isDisjoint(with: track.kugouFavoriteIDs) == false)

    let withoutFavorites = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    await #expect(throws: KugouFavoriteError.missingPlaylist) {
        try await withoutFavorites.addToKugouFavorites(track, account: account)
    }
}

@Test func musicAccountKugouAddsToAnOwnedCloudPlaylist() async throws {
    let vault = MusicAccountVault(store: MemorySecretStore())
    let client = MusicAccountClient(transport: MusicAccountFixture(), vault: vault)
    let credentials = ["userid": "123", "token": "fixture-token", "KUGOU_API_MID": "fixture-mid", "dfid": String(repeating: "A", count: 24)]
    let account = try client.save(credentials, for: .kugou)
    let writable = try await client.writableKugouPlaylists(for: account)
    #expect(writable.map(\.id) == ["91"])
    let destination = try #require(writable.first)
    let library = try await client.playlists(.kugou)
    let collectedList = library.first(where: \.collected)
    let collected = try #require(collectedList)
    let tracks = try await client.tracks(.radio, platform: .kugou)
    try await client.addToKugouPlaylist(tracks + tracks, playlist: destination, account: account)
    await #expect(throws: MusicProviderError.noResource) {
        try await client.addToKugouPlaylist(tracks, playlist: collected, account: account)
    }

    let rejecting = MusicAccountClient(transport: MusicAccountFixture(rejectsWrite: true), vault: vault)
    await #expect(throws: MusicProviderError.authRequired) {
        try await rejecting.addToKugouPlaylist(tracks, playlist: destination, account: account)
    }
    let replacement = try client.save(credentials, for: .kugou)
    await #expect(throws: MusicProviderError.authRequired) {
        try await client.addToKugouPlaylist(tracks, playlist: destination, account: account)
    }
    await #expect(throws: MusicProviderError.noResource) {
        try await client.addToKugouPlaylist(tracks, playlist: destination, account: replacement)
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
    #expect(createdTracks.prefix(3).map(\.title) == ["Song.1", "Song 2", "Song 3.2026"])
    #expect(createdTracks.first?.artistLine == "歌手")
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

@Test func musicAccountKugouSortsOwnedPlaylistAcrossPages() async throws {
    let client = MusicAccountClient(transport: MusicAccountFixture(hasPlaylistPositions: true),
                                    vault: MusicAccountVault(store: MemorySecretStore()))
    _ = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let playlists = try await client.playlists(.kugou)
    let owned = try #require(playlists.first { !$0.collected })
    let tracks = try await client.tracks(.playlist(owned), platform: .kugou)

    #expect(tracks.count == 601)
    #expect(tracks.prefix(4).map(\.title) == ["Song 201", "Song 202", "Song 2", "Song 4"])
    #expect(tracks.dropFirst(199).prefix(4).map(\.title) == ["Song 200", "Song 3.2026", "Song.1", "Song 203"])
}

@Test func musicAccountKugouLoadsLyricsForAnOwnedPlaylistSong() async throws {
    let transport = MusicAccountFixture()
    let client = MusicAccountClient(transport: transport, vault: MusicAccountVault(store: MemorySecretStore()))
    _ = try client.save(["userid": "123", "token": "fixture-token"], for: .kugou)
    let playlists = try await client.playlists(.kugou)
    let owned = try #require(playlists.first { !$0.collected })
    let tracks = try await client.tracks(.playlist(owned), platform: .kugou)
    let track = try #require(tracks.first)
    let loader = MusicLyricsLoader(transport: transport)

    let lyrics = try #require(await loader.lyrics(for: track, playing: .kugou))
    #expect(lyrics.platform == .kugou && lyrics.synced)
    #expect(lyrics.lines.map(\.text) == ["第一句", "第二句"])
    #expect(lyrics.lines.map(\.time) == [2.5, 5])

    let byTitle = MusicTrack(platform: .kugou, songID: "319", title: track.title, artists: track.artists, duration: track.duration)
    #expect(await loader.lyrics(for: byTitle, playing: .kugou) == lyrics)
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
