import Foundation
import Testing
@testable import TVCore

private final class MockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if path == "/x/v2/dm/web/seg.so", query.contains(URLQueryItem(name: "oid", value: "137649199")),
           let index = query.first(where: { $0.name == "segment_index" })?.value {
            let text = Array("segment \(index)".utf8)
            // DmSegMobileReply with one DanmakuElem at 1 second.
            let body = Data([0x0A, UInt8(text.count + 5), 0x10, 0xE8, 0x07, 0x3A, UInt8(text.count)] + text)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if ["/480.m4s", "/360.m4s"].contains(path) {
            // One two-second fragment of 100 bytes, immediately after its 44-byte index.
            let words: [UInt32] = [44, 0x73696478, 0, 1, 1000, 0, 0, 1, 100, 2000, 0x9000_0000]
            let box = Data(words.flatMap { word in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> $0) } })
            let file = Data(count: 100) + box + Data(count: 100)
            guard let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes="),
                  let separator = range.firstIndex(of: "-"),
                  let start = Int(range[..<separator].dropFirst(6)), let end = Int(range[range.index(after: separator)...]),
                  start >= 0, start <= end, end < file.count else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Range": "bytes \(start)-\(end)/\(file.count)"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: file[start...end])
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let status: Int
        let body: String
        if path == "/failure" { status = 503; body = "Unavailable" }
        else if path == "/subscription" {
            status = 200
            body = request.value(forHTTPHeaderField: "User-Agent") == HTTPClient.subscriptionUserAgent
                ? #"{"sites":[{"key":"中文","type":4,"api":"./api"}]}"#
                : "<!doctype html><html>Landing page</html>"
        } else if path == "/short-links" {
            status = 200
            body = #"{"sites":[{"key":"py","type":3,"api":"https://example.com/s/py"},{"key":"jar","type":3,"api":"https://example.com/s/jar"},{"key":"gone","type":3,"api":"https://example.com/failure"},{"key":"csp","type":3,"api":"csp_Test"},{"key":"js","type":3,"api":"https://example.com/s/js?id=7"},{"key":"bare","type":3,"api":"https://example.com/s/bare"}]}"#
        } else if path == "/s/py" {
            status = 200; body = "# -*- coding: utf-8 -*-\nimport sys\nsys.path.append('..')\nfrom base.spider import Spider as BaseSpider\n"
        } else if path == "/s/js" {
            status = 200; body = "import { Crypto } from 'assets://js/lib/cat.js';\nexport default { init, home, category, detail, play, search };\n"
        } else if path == "/s/bare" {
            status = 200; body = "import json\n\nclass Spider:\n    def homeContent(self, filter):\n        return {}\n"
        } else if path == "/s/jar" {
            status = 200; body = "PK\u{03}\u{04}from base.spider import Spider"
        } else if path == "/headers" {
            status = request.value(forHTTPHeaderField: "User-Agent") == "Custom" ? 200 : 403
            body = "#EXTM3U\n#EXTINF:-1,Channel\nhttps://example.com/live.m3u8"
        } else if path == "/missing-id" {
            status = 200; body = #"{"list":[{"vod_play_from":"自动","vod_play_url":"1$opaque-episode"}]}"#
        } else if path == "/x/player/playurl" {
            status = 200
            let quality = query.first { $0.name == "qn" }?.value ?? ""
            body = #"{"code":0,"data":{"format":"mp4","durl":[{"url":"https://cdn.example.com/\#(quality).mp4"}]}}"#
        } else if path == "/login" {
            status = 200; body = #"{"parse":0,"url":"","errMsg":"未扫码登录无法观看"}"#
        } else if path == "/qualities" {
            status = 200
            let highest = query.contains { $0.name == "play" && $0.value == "broken-high" }
                ? "magnet:?xt=urn:btih:example" : "https://example.com/480.mp4"
            body = #"{"parse":0,"url":["360P","https://example.com/360.mp4","480P","\#(highest)"]}"#
        } else if path == "/dash-only" {
            status = 200; body = #"""
            {"dash":{"video":[
              {"id":16,"codecs":"avc1.42001e","width":640,"height":360,"urls":["https://example.com/360.m4s"],"initialization":"0-99","indexRange":"100-143"},
              {"id":32,"codecs":"avc1.42001e","width":854,"height":480,"urls":["https://example.com/480.m4s"],"initialization":"0-99","indexRange":"100-143"}
            ]}}
            """#
        } else if path == "/playback-modes" {
            status = 200
            let proxy = query.contains(where: { $0.name == "play" && $0.value == "unsupported-proxy" })
                ? "http://127.0.0.1:-1/proxy?do=quark" : "https://example.com/proxy.mp4"
            body = #"{"parse":0,"url":["原画","https://example.com/original.mp4","代理","\#(proxy)","流畅","https://example.com/smooth.m3u8"]}"#
        } else if path == "/subs" {
            status = 200
            body = #"{"parse":0,"url":"https://cdn.example.com/film.mkv","subs":[{"name":"film.chs.srt","url":"http://127.0.0.1:9978/proxy?do=quark&type=sub","lang":"chs","format":"application/x-subrip"}]}"#
        } else if path == "/paged" {
            // Three pages of search results; the last page repeats, as some sources do.
            let page = min(3, Int(query.first(where: { $0.name == "pg" })?.value ?? "1") ?? 1)
            status = 200; body = #"{"pagecount":4,"list":[{"vod_id":"p\#(page)a","vod_name":"A"},{"vod_id":"p\#(page)b","vod_name":"B"}]}"#
        } else if path == "/cms" || path == "/cms-recommendations" {
            // A CMS API: its home answer has no posters; `ac=detail` for those ids has them, in another order.
            status = 200
            if query.contains(where: { $0.name == "ac" && $0.value == "detail" }) {
                let ids = query.first(where: { $0.name == "ids" })?.value ?? ""
                body = ids == "7,8"
                    ? #"{"list":[{"vod_id":8,"vod_name":"B","vod_pic":"https://img.example.com/b.jpg"},{"vod_id":7,"vod_name":"A","vod_pic":"https://img.example.com/a.jpg"}]}"#
                    : #"{"list":[]}"#
            } else {
                let category = path == "/cms" ? "Movie" : "推荐"
                body = #"{"class":[{"type_id":1,"type_name":"\#(category)"}],"list":[{"vod_id":7,"vod_name":"A","vod_remarks":"HD"},{"vod_id":8,"vod_name":"B"},{"vod_id":9,"vod_name":"C","vod_pic":"https://img.example.com/c.jpg"}]}"#
            }
        } else if path == "/bili" {
            status = 200; body = #"{"parse":1,"url":["360P","http://127.0.0.1:-1/proxy?do=bili&aid=123&cid=456&qn=16&type=mpd","480P","http://127.0.0.1:-1/proxy?do=bili&aid=123&cid=456&qn=32&type=mpd"]}"#
        } else if query.contains(where: { $0.name == "play" }) {
            status = 200
            body = path == "/parse" ? #"{"parse":1,"url":"https://example.com/watch/1"}"# : #"{"parse":0,"url":"https://example.com/video.m3u8","header":"{\"Referer\":\"https://example.com/\"}"}"#
        } else { status = 200; body = #"{"class":[{"type_id":1,"type_name":"Movie"}],"list":[{"vod_id":12,"vod_name":"Test"}],"pagecount":"3"}"# }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private func client() -> HTTPClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockProtocol.self]
    return HTTPClient(session: URLSession(configuration: config))
}
@Test func httpErrorsSurfaceStatus() async {
    await #expect(throws: (any Error).self) { try await client().get(URL(string: "https://example.com/failure")!) }
}
@Test func subscriptionUserAgentIsSentToPlaylist() async throws {
    let source = LiveSource(name: "Live", url: URL(string: "https://example.com/headers")!, headers: ["User-Agent": "Custom"])
    let channels = try await client().channels(source)
    #expect(channels.count == 1)
    #expect(channels[0].headers["User-Agent"] == "Custom")
}
@Test func standardCatalogAndPlaybackContract() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api","header":{"User-Agent":"SiteAgent"}},{"key":"b","type":4,"api":"/parse"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let home = try await api.home()
    #expect(home.categories.first?.id == "1")
    #expect(home.videos.first?.id == "12")
    #expect(home.pageCount == 3)
    let episode = Episode(id: "1", name: "Episode", address: "opaque-value", flag: "A")
    let play = try await api.playback(episode)
    #expect(play.url.absoluteString == "https://example.com/video.m3u8")
    #expect(play.headers["Referer"] == "https://example.com/")
    #expect(play.headers["User-Agent"] == "SiteAgent")
    let parseAPI = CatalogClient(site: sub.sites[1], origin: base, http: client())
    await #expect(throws: (any Error).self) { try await parseAPI.playback(episode) }
}

@Test func cmsHomeTakesPostersFromDetails() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"cms","type":1,"api":"/cms"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let home = try await api.home()
    #expect(home.videos.map(\.id) == ["7", "8", "9"])
    #expect(home.videos.map { $0.poster?.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg", "https://img.example.com/c.jpg"])
    #expect(home.videos.first?.remarks == "HD")
    #expect(home.categories.first?.id == "1")
    let recommended = try await api.recommendationPage().items
    #expect(recommended.map { $0.poster?.url.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg", "https://img.example.com/c.jpg"])
}

@Test func cmsHomeCanShowNamesBeforeFillingPosters() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"cms","type":1,"api":"/cms"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())

    let home = try await api.home(waitForPosters: false)
    #expect(home.videos.map(\.name) == ["A", "B", "C"])
    #expect(home.videos.map { $0.poster?.absoluteString } == [nil, nil, "https://img.example.com/c.jpg"])
    let filledHome = await api.fillingPosters(in: home)
    #expect(filledHome.videos.map(\.name) == ["A", "B", "C"])
    #expect(filledHome.videos.map { $0.poster?.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg", "https://img.example.com/c.jpg"])

    let page = try await api.recommendationPage(waitForPosters: false)
    #expect(page.items.map { $0.poster?.url.absoluteString } == [nil, nil, "https://img.example.com/c.jpg"])
    let filled = await api.fillingPosters(in: page.items)
    #expect(filled.map { $0.poster?.url.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg", "https://img.example.com/c.jpg"])
    if case .detail(let video) = filled.first?.destination {
        #expect(video.poster?.absoluteString == "https://img.example.com/a.jpg")
    } else {
        Issue.record("Expected a detail recommendation")
    }
}

@Test @MainActor func watchNowCMSLoadsPostersOnlyWhenItShowsRecommendations() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"category","type":1,"api":"/cms"},{"key":"recommendations","type":1,"api":"/cms-recommendations"}]}"#.utf8), origin: base)
    let http = client()
    let model = RecommendationModel()

    await model.load(client: CatalogClient(site: config.sites[0], origin: base, http: http), subscriptionDate: config.importedAt)
    #expect(model.categories.first?.name == "Movie")
    #expect(model.items.map { $0.poster?.url.absoluteString } == [nil, nil, "https://img.example.com/c.jpg"])

    await model.load(client: CatalogClient(site: config.sites[1], origin: base, http: http), subscriptionDate: config.importedAt)
    #expect(model.categories.first?.isRecommendations == true)
    #expect(model.items.map(\.name) == ["A", "B", "C"])
    #expect(model.items.map { $0.poster?.url.absoluteString } == [nil, nil, "https://img.example.com/c.jpg"])
    for _ in 0..<100 {
        if model.items.first?.poster != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.items.map { $0.poster?.url.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg", "https://img.example.com/c.jpg"])
}

@Test func pluginStyleDetailMayOmitRequestedID() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/missing-id"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let detail = try await api.detail("requested-id")
    #expect(detail.id == "requested-id")
    #expect(detail.episodes.first?.address == "opaque-episode")
    #expect(detail.episodes.first?.videoID == "requested-id")
}

@Test func playbackSurfacesProviderLoginReason() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/login"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    do {
        _ = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
        Issue.record("Expected the provider's login error")
    } catch { #expect(error.localizedDescription == "未扫码登录无法观看") }
}

/// #3521: a line that won't play (a drive account full or signed out) doesn't pause its source in Global Search; the
/// source's own failures still do.
@Test @MainActor func failingLinesDoNotPauseTheSourceInSearch() async throws {
    // `SourceHealth.shared` keeps its records on disk: a fresh origin each run.
    let base = URL(string: "https://lines-\(UUID().uuidString).example/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"lines","type":4,"api":"https://example.com/failure"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    for _ in 0..<3 { _ = try? await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: "")) }
    #expect(!SourceHealth.shared.paused(sub.sites[0], origin: base))
    for _ in 0..<2 { _ = try? await api.list(category: nil, query: "movie", page: 1) }
    #expect(SourceHealth.shared.paused(sub.sites[0], origin: base))
}

@Test func qualitySelectionResolvesTheChosenEntry() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/qualities"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let episode = Episode(id: "a", name: "Episode", address: "id", flag: "")
    let plan = try await api.preparePlayback(episode)
    #expect(plan.rankedQualities?.map(\.name) == ["480P", "360P"])
    let highest = try await api.playback(episode)
    #expect(highest.url.absoluteString == "https://example.com/480.mp4")
    #expect(highest.playbackModes?.isQuality == true)
    #expect(highest.playbackModes?.options.map(\.name) == ["480P", "360P"])
    #expect(highest.playbackModes?.currentName == "480P")
    let channel = try await api.resolvePlayback(plan, choice: plan.choices[0])
    #expect(channel.url.absoluteString == "https://example.com/360.mp4")
    // The other qualities travel with it, for the player's Quality menu (#2371).
    #expect(channel.qualities == ["480P", "360P"])
    #expect(channel.quality == "360P")
    let fallback = try await api.playback(Episode(id: "a", name: "Episode", address: "broken-high", flag: ""))
    #expect(fallback.url == channel.url)
    #expect(fallback.playbackModes?.currentName == "360P")
}

@Test func dashOnlyPlaybackStartsAtHighestQuality() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/dash-only"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let channel = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
    let qualities = DashStreams.qualities(for: channel.url)
    #expect(qualities.map(\.id) == [32, 16])
    #expect(channel.url == qualities.first?.url)
    let adaptive = try #require(DashStreams.adaptiveURL(for: channel.url))
    #expect(adaptive.lastPathComponent == "master.m3u8")
    #expect(DashStreams.qualities(for: adaptive) == qualities)
}

@Test func bilibiliPartLoadsDanmakuWithoutAFeedURL() async throws {
    let part = try #require(BilibiliAPI.Part(address: "80433022_137649199"))
    let media = try #require(URL(string: "https://example.com/bili-danmaku-regression.mp4"))
    DanmakuSource.register(media, bilibiliPart: part)
    let fallback = await DanmakuSource.comments(for: media, session: client().session)
    #expect(fallback?.count == 10)
    #expect(fallback?.contains { $0.time == 1 && $0.text == "segment 1" } == true)

    DanmakuSource.register(media, bilibiliCID: String(part.cid), duration: 60)
    for _ in 0..<9 { DanmakuSource.register(media, bilibiliPart: part) }
    let knownDuration = await DanmakuSource.comments(for: media, session: client().session)
    #expect(knownDuration?.map(\.text) == ["segment 1"])
}

@Test func biliProxyResolvesEachQualityWithoutARecommendedSource() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/bili"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let episode = Episode(id: "a", name: "Episode", address: "id", flag: "")
    let channel = try await api.playback(episode)
    #expect(channel.url.absoluteString == "https://cdn.example.com/32.mp4")
    #expect(channel.headers["Referer"] == Bilibili.mediaHeaders["Referer"])
    #expect(DanmakuSource.has(channel.url))
    let plan = try await api.preparePlayback(episode)
    let lower = try await api.resolvePlayback(plan, choice: plan.choices[0])
    #expect(lower.url.absoluteString == "https://cdn.example.com/16.mp4")
    #expect(lower.playbackModes?.currentName == "360P")
}

@Test func playResultSubtitleFilesReachThePlayer() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/subs"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let channel = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
    #expect(channel.url.absoluteString == "https://cdn.example.com/film.mkv")
    #expect(channel.subtitles == [ExternalSubtitle(name: "film.chs.srt", url: URL(string: "http://127.0.0.1:9978/proxy?do=quark&type=sub")!,
                                                   language: "chs", format: "application/x-subrip")])
    // Saved channels leave them out: a plugin's addresses last one session.
    let saved = try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(channel))
    #expect(saved.subtitles.isEmpty && saved.url == channel.url)
}

@Test func quarkPlaybackModesPreferProxyAndStillResolveOriginal() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/playback-modes"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let quark = Episode(id: "a", name: "Episode", address: "id", flag: "夸父原1")
    let plan = try await api.preparePlayback(quark)
    #expect(api.preferredPlaybackChoice(in: plan)?.name == "代理")
    let proxy = try await api.playback(quark)
    #expect(proxy.url.absoluteString == "https://example.com/proxy.mp4")
    #expect(proxy.playbackModes?.selected == 1)
    #expect(proxy.playbackModes?.options.map(\.name) == ["原画", "代理", "流畅"])

    let original = try await api.resolvePlayback(plan, choice: plan.choices[0])
    #expect(original.url.absoluteString == "https://example.com/original.mp4")
    #expect(original.playbackModes?.selected == 0)
    let saved = try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(proxy))
    #expect(saved.playbackModes == nil)

    let unavailable = Episode(id: "a", name: "Episode", address: "unsupported-proxy", flag: "其他")
    let unavailablePlan = try await api.preparePlayback(unavailable)
    #expect(api.preferredPlaybackChoice(in: unavailablePlan)?.name == "代理")
    let fallback = try await api.playback(unavailable)
    #expect(fallback.url == original.url)
    #expect(fallback.playbackModes?.selected == 0)

    let other = Episode(id: "a", name: "Episode", address: "id", flag: "其他网盘")
    let otherPlan = try await api.preparePlayback(other)
    #expect(api.preferredPlaybackChoice(in: otherPlan) == nil)
    let otherChannel = try await api.playback(other)
    #expect(otherChannel.url == original.url)
    #expect(otherChannel.playbackModes == nil)
}

@Test func resolvedMediaWithStaleParseFlagCanPlay() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let choice = PlaybackChoice(id: 0, name: "Video", address: "https://cdn.example.com/video.mp4?token=1")
    let plan = PlaybackPlan(choices: [choice], headers: [:], group: "", requiresWebDetection: true)
    let channel = try await api.resolvePlayback(plan, choice: choice)
    #expect(channel.url.absoluteString == choice.address)
    #expect(!CatalogClient.isDirectMedia("https://example.com/watch?url=video.mp4"))
}

@Test func screenplayActionMetadataDoesNotHideVideoDetails() throws {
    let origin = URL(string: "https://example.com/")!
    let data = Data(#"{"vod_id":"play/ch4lua32z","vod_name":"我不是大师","action":"编剧姓名","vod_play_from":"默认","vod_play_url":"第1集$https://example.com/1.mp4"}"#.utf8)
    let json = try JSONDecoder().decode([String: JSONValue].self, from: data)
    let video = try #require(Video(json: json, origin: origin))
    #expect(video.name == "我不是大师")
    #expect(video.episodes.count == 1)
}

private actor SearchCollector {
    var results: [SearchSourceResult] = []
    func append(_ result: SearchSourceResult) { results.append(result) }
}

@Test func globalSearchPreservesSourceIdentityAndIsolatesFailure() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"first","type":1,"api":"/api"},{"key":"second","type":4,"api":"/api"},{"key":"broken","type":4,"api":"/failure"},{"key":"disabled","type":1,"api":"/api","searchable":0},{"key":"excluded","type":1,"api":"/api","searchable":2},{"key":"unsupported","type":0,"api":"/api"}]}"#.utf8), origin: base)
    let collector = SearchCollector()
    await GlobalSearch.search(sites: sub.sites, origin: base, jarURL: nil, query: "  movie  ", http: client(), concurrency: 2) {
        await collector.append($0)
    }
    let results = await collector.results
    #expect(Set(results.map(\.id)) == ["first", "second", "broken"])
    #expect(results.filter { $0.page?.videos.first?.id == "12" }.count == 2)
    #expect(results.first { $0.id == "broken" }?.error != nil)
    #expect(results.first { $0.id == "first" }?.page?.pageCount == 3)
}

@Test func blankAndCancelledSearchDoNotPublishResults() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let collector = SearchCollector()
    await GlobalSearch.search(sites: sub.sites, origin: base, jarURL: nil, query: " \n ", http: client()) { await collector.append($0) }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        await GlobalSearch.search(sites: sub.sites, origin: base, jarURL: nil, query: "movie", http: client()) { await collector.append($0) }
    }
    await task.value
    #expect(await collector.results.isEmpty)
}

@Test @MainActor func searchSessionRetainsResultsAndReusesRecentSearch() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("first", config: sub)
    await model.task?.value
    #expect(model.videoCount == 1)
    #expect(!model.busy)
    #expect(model.activeSources.isEmpty)
    model.search("second", config: sub)
    await model.task?.value
    model.search("first", config: sub)
    #expect(!model.busy) // Cached results are available synchronously.
    #expect(model.keyword == "first")
    #expect(model.videoCount == 1)
    #expect(model.completed == model.total)
    model.reset()
    #expect(model.results.isEmpty)
    #expect(model.keyword.isEmpty)
}

@Test @MainActor func searchDoesNotAskBuiltInsTheViewerHid() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base).withCloudFiles()
    let model = SearchModel(http: client())
    model.search("movie", config: sub) { $0.isBuiltIn }
    // The search page shows a chip for each built-in it is still asking; hidden ones get none.
    #expect(model.busy)
    #expect(model.asking == ["a"])
    await model.task?.value
    #expect(model.results.map(\.id) == ["a"])
    model.reset()
    #expect(model.asking.isEmpty)
}

@Test @MainActor func replacingSearchDiscardsOldCompletion() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"},{"key":"b","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("old", config: sub)
    let old = model.task
    model.search("new", config: sub)
    #expect(old?.isCancelled == true)
    await old?.value
    await model.task?.value
    #expect(model.keyword == "new")
    #expect(model.results.count == 2)
    #expect(model.completed == 2)
    #expect(!model.busy)
}

@Test @MainActor func stoppedSearchResumesAndSubscriptionChangeInvalidatesCache() async throws {
    let base = URL(string: "https://example.com/config")!
    let json = Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8)
    let sub = try Subscription.parse(json, origin: base)
    let model = SearchModel(http: client())
    model.search("first", config: sub)
    let stopped = model.task
    model.stop()
    await stopped?.value
    #expect(model.stopped)
    #expect(model.results.isEmpty)
    model.resume(config: sub)
    await model.task?.value
    #expect(model.videoCount == 1)
    let changed = try Subscription.parse(json, origin: URL(string: "https://other.example/config")!)
    model.search("first", config: changed)
    #expect(model.busy)
    await model.task?.value
    #expect(model.videoCount == 1)
}

/// #3522: Retry failed sources works while the search is still running; it asks the failed sources and the ones still
/// to answer.
@Test @MainActor func failedSourcesRetryWhileTheSearchRuns() async throws {
    let base = URL(string: "https://retry-\(UUID().uuidString).example/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"bad","type":4,"api":"https://example.com/failure"},{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("movie", config: sub)
    await model.task?.value
    #expect(model.failures.map(\.id) == ["bad"])
    // As if the failure had come in while the other source was still searching.
    model.results.removeAll { $0.id == "a" }; model.completed = 1; model.busy = true
    model.resume(config: sub, retryFailures: true)
    #expect(model.busy)
    await model.task?.value
    #expect(!model.busy)
    #expect(model.completed == model.total)
    #expect(model.results.map(\.id).sorted() == ["a", "bad"])
    #expect(model.videoCount == 1)
}

@Test func recommendationRequestSurvivesUnchangedLaunchUpdate() throws {
    let base = URL(string: "https://example.com/config")!
    func request(_ api: String, date: Date, account: Int? = nil, resets: Int = 0) throws -> RecommendationRequestID {
        let data = Data(#"{"sites":[{"key":"a","type":4,"api":"\#(api)"}]}"#.utf8)
        let parsed = try Subscription.parse(data, origin: base)
        let config = Subscription(origin: base, importedAt: date, sites: parsed.sites, lives: [], raw: parsed.raw)
        return RecommendationRequestID(site: config.sites[0], subscription: config, accountID: account, resets: resets)
    }
    let initial = try request("/api", date: .distantPast)
    #expect(try request("/api", date: .now) == initial)
    #expect(try request("/changed", date: .now) != initial)
    #expect(try request("/api", date: .now, account: 1) != initial)
    #expect(try request("/api", date: .now, resets: 1) != initial)
}

@Test @MainActor func retryProgressCountsOnlyTheSourcesItAsks() async throws {
    // The failed source is gone from the subscription by the time Retry is tapped, so the retry
    // asks nobody: progress is complete, not stuck at one of two.
    let base = URL(string: "https://retry-\(UUID().uuidString).example/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"bad","type":4,"api":"https://example.com/failure"},{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("movie", config: sub)
    await model.task?.value
    #expect(model.failures.map(\.id) == ["bad"])
    let withoutBad = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    model.resume(config: withoutBad, retryFailures: true)
    #expect(!model.busy)
    #expect(model.completed == 1)
    #expect(model.completed == model.total)
    #expect(model.results.map(\.id) == ["a"])
}

@Test @MainActor func recommendationCacheSurvivesNavigationAndFailedRefresh() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api","indexs":1}]}"#.utf8), origin: base)
    let http = client()
    let api = CatalogClient(site: sub.sites[0], origin: base, http: http)
    let model = RecommendationModel()
    await model.load(client: api, subscriptionDate: sub.importedAt)
    #expect(model.items.count == 1)
    #expect(model.items[0].destination == .search("Test"))
    let offlineConfig = URLSessionConfiguration.ephemeral
    offlineConfig.protocolClasses = [OfflineProtocol.self]
    let offline = CatalogClient(site: sub.sites[0], origin: base, http: HTTPClient(session: URLSession(configuration: offlineConfig)))
    await model.load(client: offline, subscriptionDate: sub.importedAt)
    #expect(model.items.count == 1)
    #expect(model.error == nil)
    #expect(!model.busy)
    await model.load(client: offline, subscriptionDate: sub.importedAt, force: true)
    #expect(model.error != nil)
    #expect(model.items.count == 1)
    #expect(!model.busy)
    model.reset()
    #expect(model.items.isEmpty)
}

/// #810: the store rebuilds the subscription (and resets this model) when the built-in sources arrive after launch. The
/// load in flight is dropped, so the count the view keys its load on must move, or Watch Now stays blank.
@Test @MainActor func recommendationResetDroppingALoadAsksForAnotherLoad() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api","indexs":1}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let model = RecommendationModel()
    // Nothing to drop: a view that resets an empty model for want of a source doesn't load again.
    model.reset()
    #expect(model.resets == 0)
    let load = Task { await model.load(client: api, subscriptionDate: sub.importedAt) }
    for _ in 0..<100 where !model.busy { await Task.yield() }
    #expect(model.busy)
    model.reset()
    await load.value
    #expect(model.resets == 1)
    #expect(model.items.isEmpty && model.site == nil && !model.busy)
    // A shown home dropped by a reset counts too.
    await model.load(client: api, subscriptionDate: sub.importedAt)
    #expect(model.items.count == 1)
    model.reset()
    #expect(model.resets == 2)
    model.reset()
    #expect(model.resets == 2)
}

private final class OfflineProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@Test func subscriptionUsesTVBoxIdentityWithChineseDomain() async throws {
    let url = try WebAddress.resolve("http://肥猫.net/subscription")
    let config = try await client().subscription(url)
    #expect(config.sites.first?.key == "中文")
    #expect(config.origin.host == "xn--z7x900a.net")
    let (browserData, _) = try await client().get(url)
    #expect(String(decoding: browserData, as: UTF8.self).contains("Landing page"))
}
/// Mursor's iptv.m3u answers, and its channels play, only for the user agent `qqlive`; a bare playlist has no `ua` field,
/// so people write it after the address as TVBox does after a channel's.
@Test func addressHeadersReachABarePlaylistAndItsChannels() async throws {
    let address = try WebAddress.resolve(typed: "https://example.com/headers?id=1&sign=a|User-Agent=Custom")
    guard case .subscription(let config) = try await client().subscriptionImport(address) else { Issue.record("not a subscription"); return }
    let live = try #require(config.lives.first)
    #expect(live.url.absoluteString == "https://example.com/headers?id=1&sign=a")
    #expect(live.headers == ["User-Agent": "Custom"])
    #expect(try await client().channels(live).first?.headers["User-Agent"] == "Custom")
    // The address keeps its suffix, so a refresh from the stored address sends it again.
    guard case .subscription(let again) = try await client().subscriptionImport(WebAddress.resolve(address.absoluteString)) else {
        Issue.record("refresh lost the headers"); return
    }
    #expect(again.lives.first?.headers == ["User-Agent": "Custom"])
    #expect(Subscription.headerSuffix(URL(string: "https://example.com/a.m3u?b=Mozilla%7Cua=Mozilla%2F5.0%20(X)&Referer=https://r.example/")!).headers
            == ["User-Agent": "Mozilla/5.0 (X)", "Referer": "https://r.example/"])
    // A `|` that belongs to the query is left alone.
    for text in ["https://example.com/a.m3u?ids=1%7C2", "https://example.com/a.m3u?q=a%7Cb=c", "https://example.com/headers"] {
        let url = URL(string: text)!
        let (same, headers) = Subscription.headerSuffix(url)
        #expect(same == url && headers.isEmpty)
    }
    await #expect(throws: (any Error).self) { try await client().subscriptionImport(URL(string: "https://example.com/headers")!) }
}
@Test func pythonSpidersBehindShortLinksRunAsPython() async throws {
    guard case .subscription(let config) = try await client().subscriptionImport(URL(string: "https://example.com/short-links")!) else {
        Issue.record("not a subscription"); return
    }
    let runtimes = Dictionary(uniqueKeysWithValues: config.sites.map { ($0.key, $0.runtime) })
    #expect(runtimes == ["py": .python, "jar": .jar, "gone": .jar, "csp": .jar, "js": .javascript, "bare": .python])
    // What was learned survives the saved copy, and a merge that renames a clashing key.
    let saved = try JSONDecoder().decode(Subscription.self, from: JSONEncoder().encode(config))
    #expect(saved.sites[0].runtime == .python)
    var other = Site(key: "py", name: "py", type: 3, api: "https://example.org/s/py", raw: [:])
    other.detectedRuntime = .python
    let merged = try #require(Subscription.merge([saved, Subscription(origin: URL(string: "https://example.org/tv.json")!, importedAt: Date(), sites: [other], lives: [], raw: [:])]))
    #expect(merged.sites.filter { $0.runtime == .python }.count == 3)
}
@Test func onlySpiderScriptsSniffAsPythonOrJavaScript() {
    #expect(Site.sniffedRuntime(Data("from base.spider import Spider\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("\t from base import spider\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("# from base.spider import Spider\n".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("var rule = {}; // from base.spider import".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("<html>from base.spider import Spider</html>".utf8)) == nil)
    // A spider of its own: a bare CatVod class, or a JavaScript spider object. A drpy rule needs an engine beside it.
    #expect(Site.sniffedRuntime(Data("class Spider(object):\n    def detailContent(self, ids):\n        pass\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("class Spider:\n    pass\n".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("<pre>\nclass Spider:\n    def homeContent(self):\n</pre>".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("globalThis.__JS_SPIDER__ = { homeContent() {}, detailContent() {} }".utf8)) == .javascript)
    #expect(Site.sniffedRuntime(Data("var rule = { title: 'x', detail: 1 }".utf8)) == nil)
}

@MainActor @Test func searchResultsLoadLaterPagesUntilASourceRunsDry() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    func settle() async throws { for _ in 0..<200 where model.busy || model.loadingMore { try await Task.sleep(for: .milliseconds(20)) } }
    model.search("x", config: config)
    try await settle()
    #expect(model.videos(for: "p").map(\.id) == ["p1a", "p1b"])
    #expect(model.canLoadMore(nil))
    model.loadMore(nil, config: config); try await settle()
    model.loadMore("p", config: config); try await settle()
    #expect(model.videos(for: "p").map(\.id) == ["p1a", "p1b", "p2a", "p2b", "p3a", "p3b"])
    // Page 4 repeats page 3: nothing new, so the source is done although it claimed four pages.
    model.loadMore("p", config: config); try await settle()
    #expect(!model.canLoadMore("p") && model.batches.count == 2)
}

@Test @MainActor func leavingCompletedSearchCancelsPaginationWithoutLosingItsCursor() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("x", config: sub)
    await model.task?.value
    model.loadMore(nil, config: sub)
    let oldPage = model.moreTask
    model.suspend()
    await oldPage?.value
    #expect(!model.loadingMore)
    #expect(model.batches.isEmpty)
    #expect(model.canLoadMore(nil))
    model.loadMore(nil, config: sub)
    #expect(model.moreTask == nil) // A hidden scroll sentinel cannot restart pagination.
    model.resumeSuspended(config: sub)
    model.loadMore(nil, config: sub)
    await model.moreTask?.value
    #expect(model.batches.map(\.page) == [2])
}

@Test @MainActor func repeatedPageCancellationPreservesSearchForReturn() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"},{"key":"b","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("x", config: sub)
    let old = model.task
    model.suspend() // Search page disappears.
    model.suspend() // New page starts its request.
    await old?.value
    #expect(model.suspended && !model.busy)
    model.resumeSuspended(config: sub)
    await model.task?.value
    #expect(model.completed == 2 && model.results.count == 2)
}

@Test @MainActor func explicitStopDoesNotResumeWhenEnteringDetail() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("x", config: sub)
    let old = model.task
    model.stop()
    await old?.value
    model.suspend()
    model.resumeSuspended(config: sub)
    #expect(!model.busy && model.results.isEmpty)
}

@Test @MainActor func confirmedNewSearchCancelsOldPaginationAndKeepsNewPageState() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("old", config: sub)
    await model.task?.value
    model.loadMore(nil, config: sub)
    let oldPage = model.moreTask
    // Draft edits leave the confirmed search alone until the user submits.
    model.draft = "new"
    #expect(model.keyword == "old" && oldPage?.isCancelled == false)
    model.search(model.draft, config: sub)
    #expect(oldPage?.isCancelled == true)
    #expect(!model.loadingMore && model.batches.isEmpty)
    await model.task?.value
    model.loadMore(nil, config: sub)
    let newPage = model.moreTask
    await oldPage?.value
    await newPage?.value
    #expect(model.keyword == "new")
    #expect(model.batches.map(\.page) == [2])
    #expect(model.videos(for: "p").map(\.id) == ["p1a", "p1b", "p2a", "p2b"])
    #expect(!model.loadingMore)
}

@Test @MainActor func searchFollowsTheViewersSourceOrderWhileItIsOn() async throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"},{"key":"b","type":4,"api":"/api"},{"key":"c","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let order = SourceOrder(defaults: defaults)
    order.save([sub.sites[2], sub.sites[0]], origin: base)
    let model = SearchModel(http: client())
    model.order = order
    model.search("movie", config: sub)
    await model.task?.value
    #expect(model.matches.map(\.site.key) == ["a", "b", "c"]) // Off: the automatic order.
    order.enabled = true
    model.search("film", config: sub)
    await model.task?.value
    #expect(model.matches.map(\.site.key) == ["c", "a", "b"]) // Sources the order doesn't list yet follow.
    order.enabled = false
    model.search("film", config: sub)
    #expect(model.matches.map(\.site.key) == ["a", "b", "c"]) // Cached results are listed in the current order.
}

/// Holds requests open so activity can be inspected independently of response timing.
private final class SearchActivityProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

@Test @MainActor func searchActivityIncludesNonPluginSourcesFromEverySubscriptionAndClearsOnStop() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SearchActivityProtocol.self]
    let model = SearchModel(http: HTTPClient(session: URLSession(configuration: configuration)))
    let first = try Subscription.parse(Data(#"{"sites":[{"key":"activity-first","type":4,"api":"/api"}]}"#.utf8),
                                       origin: URL(string: "https://activity-first.example/sub.json")!)
    let second = try Subscription.parse(Data(#"{"sites":[{"key":"activity-second","type":4,"api":"/api"}]}"#.utf8),
                                        origin: URL(string: "https://activity-second.example/sub.json")!)
    let merged = try #require(Subscription.merge([first, second]))
    model.search("activity", config: merged)
    let task = model.task
    for _ in 0..<100 where model.activeSources.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(Set(model.activeSources.map(\.id)) == ["activity-first", "activity-second"])
    #expect(Set(model.activeSources.map { $0.site.origin(or: merged.origin) }) == [first.origin, second.origin])
    #expect(model.completed == 0)
    model.stop()
    #expect(model.activeSources.isEmpty)
    await task?.value
    #expect(model.activeSources.isEmpty && model.results.isEmpty)
}

@Test @MainActor func searchListsTheSourcesStillWaitingUntilTheyStart() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SearchActivityProtocol.self]
    let model = SearchModel(http: HTTPClient(session: URLSession(configuration: configuration)))
    let sites = (1...6).map { #"{"key":"waiting-\#($0)","type":4,"api":"/api"}"# }.joined(separator: ",")
    let config = try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: "https://waiting.example/sub.json")!)
    model.search("waiting", config: config)
    let task = model.task
    for _ in 0..<100 where model.activeSources.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
    // Four at a time; the other two wait in line, and none is in both lists.
    #expect(model.activeSources.count == 4)
    #expect(model.waitingSources.count == 2)
    #expect(Set(model.activeSources.map(\.id)).union(model.waitingSources.map(\.id)) == Set(config.sites.map(\.id)))
    model.stop()
    #expect(model.waitingSources.isEmpty && model.activeSources.isEmpty)
    await task?.value
}
