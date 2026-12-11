import Foundation
import Testing
@testable import TVCore

@Test func dandanplaySignatureUsesPathWithoutQueryAndNeverSendsSecret() {
    let credentials = DandanplayCredentials(appId: "test-app", appSecret: "test-secret")
    var request = URLRequest(url: URL(string: "https://api.dandanplay.net/api/v2/search/anime?keyword=test")!)
    credentials.sign(&request, timestamp: 1_735_660_800)
    #expect(request.value(forHTTPHeaderField: "X-AppId") == "test-app")
    #expect(request.value(forHTTPHeaderField: "X-Timestamp") == "1735660800")
    #expect(request.value(forHTTPHeaderField: "X-Signature") == "by3qBixv6/Q+lA3PE55Mys/52PRs2qWDD+OWwQlm7Ac=")
    #expect(request.value(forHTTPHeaderField: "X-AppSecret") == nil)
    for address in ["http://api.dandanplay.net/api/v2/search/anime", "https://example.com/api/v2/search/anime",
                    "https://api.dandanplay.net.example.com/api/v2/search/anime", "https://api.dandanplay.net:8443/api/v2/search/anime"] {
        var custom = URLRequest(url: URL(string: address)!)
        credentials.sign(&custom)
        #expect(custom.value(forHTTPHeaderField: "X-AppId") == nil)
        #expect(custom.value(forHTTPHeaderField: "X-Signature") == nil)
    }
}

@Test func dandanplayClientSignsOfficialRequestsButKeepsCustomServersIndependent() async throws {
    let credentials = DandanplayCredentials(appId: "test-app", appSecret: "test-secret")
    let transport = DanmakuHTTP { request in
        let official = request.url?.host == "api.dandanplay.net"
        #expect((request.value(forHTTPHeaderField: "X-AppId") != nil) == official)
        #expect((request.value(forHTTPHeaderField: "X-Signature") != nil) == official)
        return Data(#"{"success":true,"animes":[{"animeId":17617,"animeTitle":"葬送的芙莉莲"}]}"#.utf8)
    }
    for address in [CatalogDanmakuClient.defaultServer, CatalogDanmakuClient.legacyDefaultServer, "https://custom.test/prefix"] {
        let client = try CatalogDanmakuClient(address: address, transport: transport, credentials: credentials)
        #expect(try await client.search("葬送的芙莉莲").first?.id == "17617")
    }
    // A build without the private app id still reaches Dandanplay through the public relay, which predates the
    // official endpoint and rejects its `format` hint.
    let relay = try CatalogDanmakuClient(transport: DanmakuHTTP { request in
        #expect(request.url?.host == "danmaku-api.152468.xyz")
        #expect(request.url?.path == "/api/v2/search/anime")
        #expect((request.url?.query ?? "").contains("format=") == false)
        #expect(request.value(forHTTPHeaderField: "X-AppId") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Signature") == nil)
        return Data(#"{"success":true,"animes":[{"animeId":17617,"animeTitle":"葬送的芙莉莲"}]}"#.utf8)
    }, credentials: nil)
    #expect(try await relay.search("葬送的芙莉莲").first?.id == "17617")
}

@Test func dandanplayClientWithoutCredentialsFetchesCommentsThroughThePublicRelay() async throws {
    let relay = try CatalogDanmakuClient(transport: DanmakuHTTP { request in
        #expect(request.url?.host == "danmaku-api.152468.xyz")
        #expect(request.url?.path == "/api/v2/comment/176170001")
        #expect((request.url?.query ?? "").contains("format=") == false)
        return Data(#"{"count":1,"comments":[{"cid":1,"p":"12.5,1,16777215,[qq]","m":"测试弹幕","t":12}]}"#.utf8)
    }, credentials: nil)
    let comments = try await relay.comments(CatalogDanmakuEpisode(id: "176170001", title: "第1集"))
    #expect(comments.count == 1)
    #expect(comments.first?.text == "测试弹幕")
}

@Test func dandanplayCommentRedirectsOnlyToItsCDNWithoutAPIHeaders() throws {
    var request = URLRequest(url: URL(string: "https://cas2.dandanplay.net/api/comment/176170001?sign=server-token")!)
    request.setValue("signature", forHTTPHeaderField: "X-Signature")
    request.setValue("test-app", forHTTPHeaderField: "X-AppId")
    let redirected = try #require(DandanplayRedirectPolicy.sanitized(request))
    #expect(redirected.value(forHTTPHeaderField: "X-Signature") == nil)
    #expect(redirected.value(forHTTPHeaderField: "X-AppId") == nil)
    #expect(redirected.url?.query == "sign=server-token")
    for address in ["https://evil.test/comment", "http://cas2.dandanplay.net/comment", "https://cas2.dandanplay.net.evil.test/comment"] {
        request.url = URL(string: address)
        #expect(DandanplayRedirectPolicy.sanitized(request) == nil)
    }
}

/// Explicit opt-in: never consumes API quota during ordinary test runs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DANDANPLAY_LIVE_CONFIG"] != nil))
func dandanplayLiveSearchEpisodesAndComments() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["DANDANPLAY_LIVE_CONFIG"])
    let credentials = try JSONDecoder().decode(DandanplayCredentials.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let client = try CatalogDanmakuClient(transport: .init(), credentials: credentials)
    let anime = try #require(try await client.search("葬送的芙莉莲").first { $0.title == "葬送的芙莉莲" })
    let episodes = try await client.episodes(anime)
    let episode = try #require(CatalogDanmakuMatcher.episode(name: "第1集", in: episodes))
    let comments = try await client.comments(episode)
    #expect(!comments.isEmpty)
    print("Dandanplay live: \(episodes.count) episodes, \(comments.count) parsed comments")
}
