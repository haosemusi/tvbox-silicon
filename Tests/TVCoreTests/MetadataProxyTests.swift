import Foundation
import Testing
@testable import TVCore

/// Serialized: two tests switch the setting, which every request reads.
@Suite(.serialized) struct MetadataProxyTests {
    let base = URL(string: "https://yingxia-tmdb.getmegaportal.com/v1/")!

    private func relayed(_ address: String) -> String? {
        MetadataProxy.relayed(URL(string: address)!, base: base)?.absoluteString
    }

    @Test func relaysPicturesAndLookupsOfTheListedHosts() {
        #expect(relayed("https://images.tmdb.org/t/p/w500/abc.jpg") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/images.tmdb.org/t/p/w500/abc.jpg")
        #expect(relayed("http://image.tmdb.org/t/p/original/abc.png") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/image.tmdb.org/t/p/original/abc.png")
        #expect(relayed("https://img9.doubanio.com/view/photo/s_ratio_poster/public/p1.webp") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/img9.doubanio.com/view/photo/s_ratio_poster/public/p1.webp")
        #expect(relayed("https://m.douban.com/rexxar/api/v2/subject_collection/tv_hot/items?start=0&count=30")
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/m.douban.com/rexxar/api/v2/subject_collection/tv_hot/items?start=0&count=30")
        // The query keeps its encoding.
        #expect(relayed("https://www.douban.com/j/search_suggest?q=%E5%BA%86%E4%BD%99%E5%B9%B4")
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/www.douban.com/j/search_suggest?q=%E5%BA%86%E4%BD%99%E5%B9%B4")
        #expect(relayed("https://api.graphql.imdb.com/") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/api.graphql.imdb.com/")
        // The default badge pack and its pictures; the other pack users shared.
        #expect(relayed(BadgePack.defaultAddress)
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/streambridge-studio-markers.vercel.app/badges-noframe.json")
        #expect(relayed("https://streambridge-studio-markers.vercel.app/badges/tint19n/stream-001.png") != nil)
        #expect(relayed("https://raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/pppboom.json") != nil)
        #expect(relayed("https://raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/resource-icons/stream-001.png") != nil)
    }

    @Test func leavesEverythingElseAlone() {
        for address in [
            "https://imdb-video.media-imdb.com/vi1/1080p.mp4", "https://example.com/poster.jpg", "https://y.gtimg.cn/music/a.jpg",
            "https://imgx.doubanio.com/a.jpg", "https://img1.doubanio.com.evil.com/a.jpg", "https://images.tmdb.org:8443/t/p/w500/a.jpg",
            "https://api.trakt.tv/sync", "file:///tmp/a.jpg", "https://raw.githubusercontent.com/someone/tvbox/main/config.json",
        ] { #expect(relayed(address) == nil, "\(address)") }
    }

    @Test func isOnUntilTurnedOff() {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(MetadataProxy.enabled)
        UserDefaults.standard.set(false, forKey: key)
        #expect(!MetadataProxy.enabled)
    }

    /// The Worker's own failure, or no Worker at all, falls back to the host itself; its real answers don't.
    @Test func fallsBackToTheHostWhenTheWorkerFails() async throws {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        let worker = MetadataProxy.relayed(URL(string: "https://query.wikidata.org/sparql")!)!.host()!
        AgentStubProtocol.register("query.wikidata.org") { _, _ in .init(text: "direct") }
        let session = AgentStubProtocol.session()
        let request = URLRequest(url: URL(string: "https://query.wikidata.org/sparql?query=x")!)

        for status in [502, 429] {
            AgentStubProtocol.register(worker) { _, _ in .init(status: status, text: "worker") }
            let (data, _) = try await MetadataProxy.data(for: request, session: session)
            #expect(String(decoding: data, as: UTF8.self) == "direct", "\(status)")
        }
        // A Worker from before the relay answers its own 404, unmarked.
        AgentStubProtocol.register(worker) { _, _ in .init(status: 404, text: "worker") }
        let (unmarked, _) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: unmarked, as: UTF8.self) == "direct")
        AgentStubProtocol.register(worker) { request, _ in
            .init(status: request.url?.path().hasSuffix("/proxy/query.wikidata.org/sparql") == true ? 404 : 500,
                  headers: ["x-yingxia-proxy": "1"], text: "worker")
        }
        let (data, response) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: data, as: UTF8.self) == "worker")
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
    }

    /// A slow Worker no longer holds up a host that answers first, while a fast Worker answer still wins.
    @Test func aSlowWorkerIsRacedByTheHost() async throws {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key); DelayedProxyProtocol.clear() }
        UserDefaults.standard.set(true, forKey: key)
        let worker = MetadataProxy.relayed(URL(string: "https://query.wikidata.org/sparql")!)!.host()!
        DelayedProxyProtocol.register(worker, .init(status: 200, headers: ["x-yingxia-proxy": "1"], text: "worker", delay: 1.2))
        DelayedProxyProtocol.register("query.wikidata.org", .init(status: 200, text: "direct"))
        let session = DelayedProxyProtocol.session()
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://query.wikidata.org/sparql?query=x")!)
        let started = Date()
        let (data, _) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: data, as: UTF8.self) == "direct")
        #expect(Date().timeIntervalSince(started) < 1.0)
    }

    /// A block page answering instantly doesn't beat the Worker's real answer.
    @Test func aBlockPageDoesNotBeatASlowWorker() async throws {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key); DelayedProxyProtocol.clear() }
        UserDefaults.standard.set(true, forKey: key)
        let worker = MetadataProxy.relayed(URL(string: "https://query.wikidata.org/sparql")!)!.host()!
        DelayedProxyProtocol.register(worker, .init(status: 200, headers: ["x-yingxia-proxy": "1"], text: "worker", delay: 0.8))
        DelayedProxyProtocol.register("query.wikidata.org", .init(status: 403, text: "blocked"))
        let session = DelayedProxyProtocol.session()
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://query.wikidata.org/sparql?query=x")!)
        let (data, _) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: data, as: UTF8.self) == "worker")
    }

    @Test func requestsKeepTheirMethodHeadersAndBodyAndStayDirectWhenOff() {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        var request = URLRequest(url: URL(string: "https://api.graphql.imdb.com/")!)
        request.httpMethod = "POST"
        request.setValue("imdb-web-next", forHTTPHeaderField: "x-imdb-client-name")
        request.httpBody = Data("{}".utf8)

        UserDefaults.standard.set(false, forKey: key)
        #expect(MetadataProxy.route(request).url == request.url)

        UserDefaults.standard.set(true, forKey: key)
        let routed = MetadataProxy.route(request)
        #expect(routed.url?.path().hasSuffix("/proxy/api.graphql.imdb.com/") == true)
        #expect(routed.httpMethod == "POST")
        #expect(routed.value(forHTTPHeaderField: "x-imdb-client-name") == "imdb-web-next")
        #expect(routed.httpBody == Data("{}".utf8))
        let video = URL(string: "https://imdb-video.media-imdb.com/vi1/1080p.mp4")!
        #expect(MetadataProxy.route(video) == video)
    }
}

private final class DelayedProxyProtocol: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var text: String
        var delay: TimeInterval = 0
    }

    private static let handlers = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]

    private let state = NSLock()
    private var stopped = false
    private var work: DispatchWorkItem?

    static func register(_ host: String, _ answer: Answer) {
        handlers.withLock { answers[host] = answer }
    }

    static func clear() {
        handlers.withLock { answers.removeAll() }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DelayedProxyProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let answer = Self.handlers.withLock({ Self.answers[url.host() ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        guard answer.delay > 0 else { deliver(answer, url: url); return }
        let work = DispatchWorkItem { [weak self] in self?.deliver(answer, url: url) }
        state.withLock { self.work = work }
        DispatchQueue.global().asyncAfter(deadline: .now() + answer.delay, execute: work)
    }

    override func stopLoading() {
        let work = state.withLock { () -> DispatchWorkItem? in
            stopped = true
            let current = self.work
            self.work = nil
            return current
        }
        work?.cancel()
    }

    private func deliver(_ answer: Answer, url: URL) {
        guard state.withLock({ !stopped }) else { return }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
