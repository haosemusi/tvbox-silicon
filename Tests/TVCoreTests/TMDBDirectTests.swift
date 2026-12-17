import Foundation
import Testing
@testable import TVCore

private enum TMDBMockRoute: Sendable {
    case json(String)
    case status(Int, String)
    case failure(URLError.Code)
}

/// Answers TMDB and the Worker as the tests ask, and records every request.
private final class TMDBMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> TMDBMockRoute)?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let route = Self.handler?(request) ?? .status(404, "")
        switch route {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .json(let body):
            send(status: 200, body: body, for: request)
        case .status(let status, let body):
            send(status: status, body: body, for: request)
        }
    }

    private func send(status: Int, body: String, for request: URLRequest) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [TMDBMockProtocol.self]
    return URLSession(configuration: configuration)
}

@Suite(.serialized) struct TMDBDirectTests {
    private let directBase = URL(string: "https://tmdb.test/3/")!

    @Test func v3KeyUsesQueryParameterAndV4TokenUsesBearerHeader() async throws {
        let session = mockSession()
        TMDBMockProtocol.handler = { _ in .json(#"{"images":{"base_url":"https://image.tmdb.org/t/p/"}}"#) }

        TMDBMockProtocol.requests = []
        let v3 = TMDBDirectClient(key: "v3-secret", base: directBase, session: session)
        _ = try await v3.get("movie/550", query: ["language": "zh-CN"])
        let v3Request = try #require(TMDBMockProtocol.requests.last)
        #expect(v3Request.url?.path == "/3/movie/550")
        let v3Query = URLComponents(url: v3Request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(v3Query.contains(URLQueryItem(name: "api_key", value: "v3-secret")))
        #expect(v3Query.contains(URLQueryItem(name: "language", value: "zh-CN")))
        #expect(v3Request.value(forHTTPHeaderField: "Authorization") == nil)

        TMDBMockProtocol.requests = []
        let token = String(repeating: "a", count: 40) + "." + String(repeating: "b", count: 20) + ".c"
        let v4 = TMDBDirectClient(key: token, base: directBase, session: session)
        _ = try await v4.get("configuration")
        let v4Request = try #require(TMDBMockProtocol.requests.last)
        #expect(v4Request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        let v4Query = URLComponents(url: v4Request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(!v4Query.contains { $0.name == "api_key" })
    }

    @Test func keyStoreKeepsTheKeyOnThisDeviceOnly() throws {
        defer { try? TMDBKeyStore.save(nil) }
        try TMDBKeyStore.save("  abc123  ")
        #expect(TMDBKeyStore.apiKey == "abc123")
        #expect(TMDBKeyStore.hasKey)
        try TMDBKeyStore.save(nil)
        #expect(TMDBKeyStore.apiKey == nil)
        #expect(!TMDBKeyStore.hasKey)
        try TMDBKeyStore.save("   ")
        #expect(TMDBKeyStore.apiKey == nil)
    }

    @Test func verifyChecksTheKeyAgainstTMDB() async throws {
        let session = mockSession()
        TMDBMockProtocol.requests = []
        TMDBMockProtocol.handler = { _ in .json(#"{"images":{}}"#) }
        try await TMDBKeyStore.verify("  good-key ", session: session)
        let request = try #require(TMDBMockProtocol.requests.last)
        #expect(request.url?.host() == "api.themoviedb.org")
        #expect(request.url?.path == "/3/configuration")
        #expect(request.url?.query?.contains("api_key=good-key") == true)

        TMDBMockProtocol.handler = { _ in .status(401, #"{"status_message":"Invalid API key"}"#) }
        do {
            try await TMDBKeyStore.verify("bad-key", session: session)
            Issue.record("A 401 should not verify")
        } catch let failure as TMDBMatch.Failure {
            #expect(failure.code == "unauthorized")
        }
    }

    @Test func directDetailsAndSearchMapTMDBAnswers() async throws {
        let tvDetails = #"""
        {"id":1399,"name":"权力的游戏","original_name":"Game of Thrones","overview":"剧情简介","first_air_date":"2011-04-17",
         "vote_average":8.4,"vote_count":20000,"poster_path":"/poster.jpg","backdrop_path":"/backdrop.jpg",
         "genres":[{"id":18,"name":"剧情"}],"episode_run_time":[60],"origin_country":["US"],"status":"Ended",
         "networks":[{"id":49,"name":"HBO","logo_path":"/hbo.png"}],
         "created_by":[{"id":9813,"name":"David Benioff","profile_path":"/d.jpg"}],
         "aggregate_credits":{"cast":[{"id":2299,"name":"Peter Dinklage","profile_path":"/p.jpg",
           "roles":[{"character":"Tyrion Lannister"}]}]},
         "seasons":[{"season_number":1,"name":"第 1 季","episode_count":10,"air_date":"2011-04-17","poster_path":"/s1.jpg"}],
         "external_ids":{"imdb_id":"tt0944947"},
         "images":{"backdrops":[{"file_path":"/still.jpg","aspect_ratio":1.78}],
           "logos":[{"file_path":"/logo.png","iso_639_1":"en"}],
           "posters":[{"file_path":"/hero.jpg","aspect_ratio":0.67,"vote_count":10,"width":1000}]},
         "recommendations":{"results":[{"media_type":"tv","id":2,"name":"推荐剧","original_name":"Recommended",
           "first_air_date":"2020-01-01","poster_path":"/r.jpg","overview":"推荐"}]},
         "videos":{"results":[{"site":"YouTube","key":"trailer1234","type":"Trailer","official":true,"iso_639_1":"en"}]},
         "translations":{"translations":[]},"alternative_titles":{"results":[]},"similar":{"results":[]}}
        """#
        let season = #"""
        {"name":"第 1 季","overview":"第一季","poster_path":"/s1.jpg","air_date":"2011-04-17","episodes":[
          {"episode_number":1,"name":"凛冬将至","overview":"开头","still_path":"/e1.jpg","air_date":"2011-04-17",
           "runtime":62,"vote_average":8.0,"vote_count":100}]}
        """#
        let search = #"""
        {"page":1,"results":[
          {"media_type":"tv","id":1399,"name":"权力的游戏","original_name":"Game of Thrones","first_air_date":"2011-04-17",
           "poster_path":"/poster.jpg","backdrop_path":"/b.jpg","overview":"剧情","popularity":100,"vote_count":100},
          {"media_type":"person","id":1,"name":"Someone"},
          {"media_type":"movie","id":438631,"title":"沙丘","original_title":"Dune","release_date":"2021-09-15",
           "poster_path":"/dune.jpg","overview":"沙漠"}]}
        """#
        TMDBMockProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/tv/1399/season/1") { return .json(season) }
            if path.hasSuffix("/tv/1399") { return .json(tvDetails) }
            if path.hasSuffix("/search/multi") { return .json(search) }
            return .status(404, "")
        }
        let client = TMDBDirectClient(key: "key", base: directBase, session: mockSession())
        let results = try await TMDBDirect.search(client, query: "权力的游戏", language: "zh-CN")
        #expect(results.count == 2)
        #expect(results[0].id == 1399 && results[0].mediaType == .tv && results[0].year == 2011)
        #expect(results[0].poster?.absoluteString == "https://image.tmdb.org/t/p/w342/poster.jpg")
        #expect(results[1].id == 438631 && results[1].name == "沙丘")

        let details = try #require(try await TMDBDirect.details(client, type: .tv, id: 1399, season: 1, language: "zh-CN"))
        #expect(details.name == "权力的游戏")
        #expect(details.year == 2011 && details.date == "2011-04-17")
        #expect(details.cast.first?.name == "Peter Dinklage" && details.cast.first?.role == "Tyrion Lannister")
        #expect(details.crew.first?.name == "David Benioff" && details.crew.first?.role == "Creator")
        #expect(details.studios?.first?.name == "HBO" && details.studios?.first?.kind == "network")
        #expect(details.trailer == TMDBMatch.Trailer(site: "IMDb", key: "tt0944947"))
        #expect(details.season?.episodes.first?.name == "凛冬将至")
        #expect(details.season?.episodes.first?.runtime == 62)
        #expect(details.recommendations?.first?.id == 2)
        #expect(details.stills?.first?.absoluteString == "https://image.tmdb.org/t/p/w780/still.jpg")
    }

    @Test func catalogFeedsMapDirectTMDBAnswers() async throws {
        let body = #"""
        {"page":1,"total_pages":3,"results":[{"id":550,"title":"搏击俱乐部","original_title":"Fight Club",
          "release_date":"1999-10-15","poster_path":"/p.jpg","vote_average":8.4,"vote_count":100,"genre_ids":[18]}]}
        """#
        TMDBMockProtocol.handler = { request in
            request.url?.path.hasSuffix("/movie/popular") == true ? .json(body) : .status(404, "")
        }
        let client = TMDBDirectClient(key: "key", base: directBase, session: mockSession())
        let page = try #require(try await TMDBDirect.catalogPage(client, feed: .movies, page: 1, language: "zh-CN"))
        #expect(page.items.first?.id == 550)
        #expect(page.items.first?.year == 1999)
        #expect(page.items.first?.rating == 8.4)
        #expect(page.totalPages == 3)
    }

    @Test func lookupUsesTheViewersKeyDirectlyWithoutTheWorker() async throws {
        let search = #"""
        {"page":1,"results":[{"media_type":"movie","id":438631,"title":"Dune","original_title":"Dune",
          "release_date":"2021-10-22","poster_path":"/dune.jpg","overview":"沙漠","popularity":100,"vote_count":5000}]}
        """#
        let details = #"""
        {"id":438631,"title":"Dune","original_title":"Dune","overview":"沙漠","release_date":"2021-10-22",
         "poster_path":"/dune.jpg","vote_average":8.0,"vote_count":5000,"genres":[]}
        """#
        TMDBMockProtocol.requests = []
        TMDBMockProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/search/multi") { return .json(search) }
            if path.hasSuffix("/movie/438631") { return .json(details) }
            return .status(404, "")
        }
        let savedQA = UserDefaults.standard.string(forKey: "qaTMDB")
        UserDefaults.standard.removeObject(forKey: "qaTMDB")
        defer {
            if let savedQA { UserDefaults.standard.set(savedQA, forKey: "qaTMDB") }
            else { UserDefaults.standard.removeObject(forKey: "qaTMDB") }
        }
        let request = try JSONDecoder().decode(TMDBMatch.Request.self, from: Data(#"""
        {"title":"Dune","year":"2021","remarks":"","synopsis":"","episodes":[],"language":"en-US"}
        """#.utf8))
        let answer = try await TMDBDirectRuntime.$keyOverride.withValue(.init(key: "viewer-test-key")) {
            try await TMDBMatch.lookup(request, session: mockSession()) { _ in }
        }
        #expect(answer.status == .matched)
        #expect(answer.match?.mediaType == .movie && answer.match?.id == 438631)
        #expect(answer.details?.name == "Dune")
        let hosts = TMDBMockProtocol.requests.compactMap { $0.url?.host() }
        #expect(hosts.contains("api.themoviedb.org"))
        #expect(!hosts.contains("yingxia-tmdb.getmegaportal.com"))
        let searchRequest = try #require(TMDBMockProtocol.requests.first { $0.url?.path.hasSuffix("/search/multi") == true })
        #expect(searchRequest.url?.query?.contains("api_key=viewer-test-key") == true)
    }

    @Test func lookupFallsBackToTheWorkerWhenTMDBFails() async throws {
        let workerAnswer = #"{"type":"result","status":"matched","match":{"mediaType":"movie","id":42,"season":null,"numbering":"season","offset":0,"confidence":0.9,"unmatched":""},"season":null,"numbering":"season","unmatched":"","candidates":[],"details":null}"#
        TMDBMockProtocol.requests = []
        TMDBMockProtocol.handler = { request in
            if request.url?.host() == "api.themoviedb.org" { return .failure(.timedOut) }
            if request.url?.path.hasSuffix("/match") == true { return .json(workerAnswer) }
            return .status(404, "")
        }
        let savedQA = UserDefaults.standard.string(forKey: "qaTMDB")
        UserDefaults.standard.removeObject(forKey: "qaTMDB")
        defer {
            if let savedQA { UserDefaults.standard.set(savedQA, forKey: "qaTMDB") }
            else { UserDefaults.standard.removeObject(forKey: "qaTMDB") }
        }
        let request = try JSONDecoder().decode(TMDBMatch.Request.self, from: Data(#"""
        {"title":"Dune","year":"2021","remarks":"","synopsis":"","episodes":[],"language":"en-US"}
        """#.utf8))
        let answer = try await TMDBDirectRuntime.$keyOverride.withValue(.init(key: "viewer-test-key")) {
            try await TMDBMatch.lookup(request, session: mockSession()) { _ in }
        }
        #expect(answer.status == .matched && answer.match?.id == 42)
        let hosts = TMDBMockProtocol.requests.compactMap { $0.url?.host() }
        #expect(hosts.contains("api.themoviedb.org"))
        #expect(hosts.contains("yingxia-tmdb.getmegaportal.com"))
    }
}
