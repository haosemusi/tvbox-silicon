import Foundation
import Testing
@testable import TVCore

private func page(_ name: String) -> CatalogPage {
    CatalogPage(json: ["list": .array([.object(["vod_id": .string(name), "vod_name": .string(name)])])], origin: URL(string: "https://example.com")!)
}

private func page(_ names: [String], pageCount: Int) -> CatalogPage {
    CatalogPage(json: ["pagecount": .number(Double(pageCount)),
                       "list": .array(names.map { .object(["vod_id": .string($0), "vod_name": .string($0)]) })],
                origin: URL(string: "https://example.com")!)
}

private actor PosterFillGate {
    private var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    var started: Bool { entered }
    func wait() async {
        entered = true
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor @Test func newestCatalogRequestWins() async {
    let model = CatalogBrowser()
    let older = Task {
        await model.load(.list(category: nil, query: "old", page: 1)) { _ in
            try await Task.sleep(for: .milliseconds(100))
            return page("old")
        }
    }
    while !model.busy { await Task.yield() }
    await model.load(.list(category: nil, query: "new", page: 1)) { _ in page("new") }
    await older.value
    #expect(model.query == "new")
    #expect(model.videos.first?.name == "new")
    #expect(!model.busy)
}

@MainActor @Test func catalogShowsNamesBeforePostersArrive() async {
    let base = URL(string: "https://example.com")!
    let home = CatalogPage(json: [
        "class": .array([.object(["type_id": .string("movies"), "type_name": .string("Movies")])]),
        "list": .array([
            .object(["vod_id": .string("a"), "vod_name": .string("A")]),
            .object(["vod_id": .string("b"), "vod_name": .string("B")]),
        ]),
    ], origin: base)
    let covered = CatalogPage(json: [
        "list": .array([
            .object(["vod_id": .string("a"), "vod_name": .string("A"), "vod_pic": .string("https://img.example.com/a.jpg")]),
            .object(["vod_id": .string("b"), "vod_name": .string("B"), "vod_pic": .string("https://img.example.com/b.jpg")]),
        ]),
    ], origin: base)
    let gate = PosterFillGate()
    let model = CatalogBrowser()
    let loading = Task {
        await model.load(.home, posters: { _ in
            await gate.wait()
            return covered
        }) { _ in home }
    }
    for _ in 0..<100 {
        if model.loaded { break }
        await Task.yield()
    }
    #expect(model.loaded && !model.busy)
    #expect(model.videos.map(\.name) == ["A", "B"])
    #expect(model.videos.allSatisfy { $0.poster == nil })
    for _ in 0..<100 {
        if await gate.started { break }
        await Task.yield()
    }
    #expect(await gate.started)
    await gate.release()
    await loading.value
    for _ in 0..<100 {
        if model.videos.first?.poster != nil { break }
        await Task.yield()
    }
    #expect(model.videos.map { $0.poster?.absoluteString } == ["https://img.example.com/a.jpg", "https://img.example.com/b.jpg"])
}

@MainActor @Test func changingCatalogRequestDropsLatePosters() async {
    let base = URL(string: "https://example.com")!
    let old = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("old"), "vod_name": .string("Old")]),
    ])], origin: base)
    let oldCovered = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("old"), "vod_name": .string("Old"), "vod_pic": .string("https://img.example.com/old.jpg")]),
    ])], origin: base)
    let gate = PosterFillGate()
    let model = CatalogBrowser()
    let loadingOld = Task {
        await model.load(.home, posters: { _ in
            await gate.wait()
            return oldCovered
        }) { _ in old }
    }
    for _ in 0..<100 {
        if await gate.started { break }
        await Task.yield()
    }
    #expect(await gate.started)
    await model.load(.list(category: nil, query: "new", page: 1)) { _ in
        CatalogPage(json: ["list": .array([
            .object(["vod_id": .string("new"), "vod_name": .string("New"), "vod_pic": .string("https://img.example.com/new.jpg")]),
        ])], origin: base)
    }
    await gate.release()
    await loadingOld.value
    #expect(model.videos.map(\.id) == ["new"])
    #expect(model.videos.first?.poster?.absoluteString == "https://img.example.com/new.jpg")
}

@MainActor @Test func refreshingCatalogKeepsKnownPosters() async {
    let base = URL(string: "https://example.com")!
    let seeded = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("a"), "vod_name": .string("A"), "vod_pic": .string("https://img.example.com/a.jpg")]),
    ])], origin: base)
    let refreshed = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("a"), "vod_name": .string("A")]),
    ])], origin: base)
    let gate = PosterFillGate()
    let model = CatalogBrowser()
    model.seed(videos: seeded.videos, categories: [])
    await model.load(.home, posters: { page in
        await gate.wait()
        return page
    }) { _ in refreshed }
    #expect(model.videos.first?.poster?.absoluteString == "https://img.example.com/a.jpg")
    #expect(!(await gate.started))
}

@MainActor @Test func catalogFailureKeepsExactRetryRequest() async {
    let model = CatalogBrowser()
    let request = CatalogBrowser.Request.list(category: nil, query: "query", page: 2)
    await model.load(request) { _ in throw URLError(.timedOut) }
    #expect(model.request == request)
    #expect(model.error != nil)
    await model.load(model.request) { requested in
        #expect(requested == request)
        return page("recovered")
    }
    #expect(model.error == nil)
    #expect(model.page == 2)
    #expect(model.videos.first?.name == "recovered")
}

/// Issue #513: scrolling past the last cover appends the category's next page instead of stopping at a pager.
@MainActor @Test func catalogLoadMoreAppendsPagesUntilTheSourceRunsOut() async {
    let model = CatalogBrowser()
    await model.load(.list(category: "movies", query: "q", page: 1, filters: ["year": "2024"])) { _ in
        page(["a"], pageCount: 4)
    }
    #expect(model.hasMore)
    await model.loadMore { request in
        #expect(request == .list(category: "movies", query: "q", page: 2, filters: ["year": "2024"]))
        return page(["b", "a"], pageCount: 4)
    }
    #expect(model.videos.map(\.id) == ["a", "b"])
    #expect(model.page == 2)
    #expect(model.hasMore)
    await model.loadMore { _ in page([], pageCount: 4) }
    #expect(model.page == 3)
    #expect(!model.hasMore)
    #expect(model.videos.map(\.id) == ["a", "b"])
}

/// A source that sends `pagecount` only with the first page keeps appending: page 2's missing count (read as 1)
/// doesn't end the list.
@MainActor @Test func catalogLoadMoreKeepsTheFirstPageCount() async {
    let model = CatalogBrowser()
    await model.load(.list(category: "movies", query: "", page: 1)) { _ in page(["a"], pageCount: 4) }
    await model.loadMore { _ in page("b") }
    #expect(model.page == 2)
    #expect(model.pageCount == 4)
    #expect(model.hasMore)
    await model.loadMore { _ in page("c") }
    #expect(model.videos.map(\.id) == ["a", "b", "c"])
}

@MainActor @Test func aNewCatalogRequestCancelsLoadingMore() async {
    let model = CatalogBrowser()
    await model.load(.list(category: "movies", query: "", page: 1)) { _ in page(["a"], pageCount: 5) }
    let probe = FetchCancellationProbe()
    let older = Task {
        await model.loadMore { _ in
            await probe.start()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { await probe.cancel(); throw error }
            return page(["b"], pageCount: 5)
        }
    }
    while !(await probe.started) { await Task.yield() }
    await model.load(.list(category: "other", query: "", page: 1)) { _ in page(["c"], pageCount: 5) }
    await older.value
    #expect(await probe.cancelled)
    #expect(!model.loadingMore)
    #expect(model.videos.map(\.id) == ["c"])
}

@MainActor @Test func catalogHomeClearsSearchAndLoadsFirstCategory() async {
    let model = CatalogBrowser()
    await model.load(.list(category: nil, query: "query", page: 1)) { _ in page("search") }
    await model.load(.home) { request in
        if request == .home {
            return CatalogPage(json: ["class": .array([.object(["type_id": .string("movies"), "type_name": .string("Movies")])])], origin: URL(string: "https://example.com")!)
        }
        #expect(request == .list(category: "movies", query: "", page: 1))
        return page("browse")
    }
    #expect(model.query.isEmpty)
    #expect(model.category == "movies")
    #expect(model.videos.first?.name == "browse")
}

private actor FetchCancellationProbe {
    var started = false
    var cancelled = false
    func start() { started = true }
    func cancel() { cancelled = true }
}

@MainActor @Test func supersededCatalogRequestCancelsItsFetch() async throws {
    let model = CatalogBrowser()
    let probe = FetchCancellationProbe()
    let older = Task {
        await model.load(.list(category: nil, query: "old", page: 1)) { _ in
            await probe.start()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { await probe.cancel(); throw error }
            return page("old")
        }
    }
    while !(await probe.started) { await Task.yield() }
    let started = ContinuousClock.now
    await model.load(.list(category: nil, query: "new", page: 1)) { _ in page("new") }
    await older.value
    #expect(await probe.cancelled)
    #expect(started.duration(to: .now) < .seconds(1))
    #expect(model.videos.first?.name == "new")
    #expect(model.error == nil)
}

@MainActor @Test func leavingCatalogPageCancelsUnstructuredRequestAndAllowsReturn() async {
    let model = CatalogBrowser()
    let probe = FetchCancellationProbe()
    let request = CatalogBrowser.Request.list(category: "movies", query: "", page: 2)
    let old = Task {
        await model.load(request) { _ in
            await probe.start()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { await probe.cancel(); throw error }
            return page("old")
        }
    }
    while !(await probe.started) { await Task.yield() }
    model.cancel()
    await old.value
    #expect(await probe.cancelled)
    #expect(!model.busy && !model.loaded && model.error == nil)
    #expect(model.videos.isEmpty && model.request == request)
    await model.load(model.request) { _ in page("returned") }
    model.cancel()
    #expect(model.loaded && model.videos.first?.name == "returned")
}

/// Issue #1267: a Watch Now category heading opens the source on that category, with the chips Watch Now already has.
@MainActor @Test func catalogOpenedOnACategoryKeepsSeededChips() async {
    let model = CatalogBrowser()
    model.seed(categories: [Category(id: "1", name: "真人剧"), Category(id: "2", name: "漫剧")])
    await model.load(.list(category: "2", query: "", page: 1)) { request in
        #expect(request == .list(category: "2", query: "", page: 1))
        return page("comic")
    }
    #expect(model.category == "2")
    #expect(model.categories.map(\.id) == ["1", "2"])
    #expect(model.videos.first?.name == "comic")
    // A loaded page keeps its own chips.
    model.seed(categories: [])
    #expect(model.categories.count == 2)
}

/// The catalog can distinguish home picks from a fallback category even when the UI hides the recommendation chips.
@MainActor @Test func catalogHomeTracksWhetherRecommendationsExist() async {
    let origin = URL(string: "https://example.com")!
    let categories: JSONValue = .array([
        .object(["type_id": .string("rec"), "type_name": .string("推荐")]),
        .object(["type_id": .string("dramas"), "type_name": .string("韩剧")]),
    ])

    let recommendationNames = ["推荐", "推薦", "おすすめ", " Recommendations "]
    #expect(recommendationNames.allSatisfy { Category(id: "rec", name: $0).isRecommendations })
    #expect(!Category(id: "dramas", name: "韩剧").isRecommendations)

    // A category-only home falls into the first category.
    let categoryOnly = CatalogBrowser()
    await categoryOnly.load(.home) { request in
        if request == .home { return CatalogPage(json: ["class": categories], origin: origin) }
        return page("first-category")
    }
    #expect(!categoryOnly.hasRecommendations)
    #expect(categoryOnly.category == "rec")
    await categoryOnly.load(.list(category: "dramas", query: "", page: 1)) { _ in page("drama") }
    #expect(!categoryOnly.hasRecommendations)

    // Home picks remain available when browsing a category or searching.
    let withHome = CatalogBrowser()
    await withHome.load(.home) { _ in
        CatalogPage(json: ["class": categories,
                           "list": .array([.object(["vod_id": .string("h1"), "vod_name": .string("Home Pick")])])],
                    origin: origin)
    }
    #expect(withHome.hasRecommendations)
    #expect(withHome.category.isEmpty)
    await withHome.load(.list(category: "dramas", query: "", page: 1)) { _ in page("drama") }
    #expect(withHome.hasRecommendations)
    await withHome.load(.list(category: nil, query: "test", page: 1)) { _ in page("found") }
    #expect(withHome.hasRecommendations)

    // Seeded from Watch Now and loaded from search.
    let seededHome = CatalogBrowser()
    seededHome.seed(videos: page("pick").videos, categories: [Category(id: "dramas", name: "韩剧")])
    #expect(seededHome.hasRecommendations)

    let seededCategory = CatalogBrowser()
    seededCategory.seed(categories: [Category(id: "dramas", name: "韩剧")], hasRecommendations: true)
    #expect(seededCategory.hasRecommendations)

    let fromSearchNoHome = CatalogBrowser()
    await fromSearchNoHome.loadCategories { CatalogPage(json: ["class": categories], origin: origin) }
    #expect(!fromSearchNoHome.hasRecommendations)
    #expect(fromSearchNoHome.categories.count == 2)

    let fromSearchWithHome = CatalogBrowser()
    await fromSearchWithHome.loadCategories {
        CatalogPage(json: ["class": categories,
                           "list": .array([.object(["vod_id": .string("h1"), "vod_name": .string("Home Pick")])])],
                    origin: origin)
    }
    #expect(fromSearchWithHome.hasRecommendations)
}

private let catalogAnswerOrigin = URL(string: "https://example.com")!

private func catalogListPage(_ entries: [(id: String, poster: String?)] = [], pageCount: Int = 1) -> CatalogPage {
    CatalogPage(json: [
        "pagecount": .number(Double(pageCount)),
        "list": .array(entries.map { entry in
            var fields: [String: JSONValue] = ["vod_id": .string(entry.id), "vod_name": .string(entry.id)]
            if let poster = entry.poster { fields["vod_pic"] = .string(poster) }
            return .object(fields)
        }),
    ], origin: catalogAnswerOrigin)
}

/// A kept category draws at once and refreshes behind it; the refreshed page is what the next visit opens on.
@MainActor @Test func keptCategoryDrawsAtOnceThenRefreshes() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let answers = AnswerCache(media: MediaCache(root: root))
    let cached = catalogListPage([("a", "https://img.example/a.jpg"), ("b", "https://img.example/b.jpg")])
    let refreshed = catalogListPage([("a", nil), ("c", "https://img.example/c.jpg")])
    let gate = PosterFillGate()
    let model = CatalogBrowser()
    let loading = Task {
        await model.load(.list(category: "movies", query: "", page: 1), cached: cached, revalidate: true,
                         persist: { _, page in _ = answers.store(page, for: "category") }) { _ in
            await gate.wait()
            return refreshed
        }
    }
    for _ in 0..<100 {
        if model.loaded && model.videos.count == 2 { break }
        await Task.yield()
    }
    #expect(model.loaded && !model.busy && model.error == nil)
    #expect(model.videos.map(\.id) == ["a", "b"])
    for _ in 0..<100 {
        if await gate.started { break }
        await Task.yield()
    }
    #expect(await gate.started)
    await gate.release()
    await loading.value
    #expect(model.videos.map(\.id) == ["a", "c"])
    // The refreshed entry has no cover of its own: the one already shown stays instead of going blank.
    #expect(model.videos.first?.poster?.absoluteString == "https://img.example/a.jpg")
    let kept = try #require(answers.kept(CatalogPage.self, for: "category"))
    #expect(kept.value.videos.map(\.id) == ["a", "c"])
}

/// A fresh kept category asks the source for nothing; an older one still draws at once, then asks once and keeps the
/// new answer. Searches, later pages and account-bound listings are never kept.
@MainActor @Test func freshKeptCategorySkipsTheSourceAndExpiredOneReplacesIt() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let answers = AnswerCache(media: MediaCache(root: root))
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CatalogCategoryProbe.self]
    let site = Site(key: "catalog-test", name: "Catalog", type: 1, api: "https://catalog.test/api", raw: [:])
    let client = CatalogClient(site: site, origin: URL(string: "https://catalog.test/sub")!,
                               http: HTTPClient(session: URLSession(configuration: config)))
    let request = CatalogBrowser.Request.list(category: "movies", query: "", page: 1)
    let key = try #require(CatalogBrowser.answerKey(for: request, client: client))

    #expect(CatalogBrowser.answerKey(for: .list(category: "movies", query: "q", page: 1), client: client) == nil)
    #expect(CatalogBrowser.answerKey(for: .list(category: "movies", query: "", page: 2), client: client) == nil)
    let bilibili = Site(key: Bilibili.siteKey, name: "Bilibili", type: 1, api: "https://catalog.test/api", raw: [:])
    #expect(CatalogBrowser.answerKey(for: request, client: CatalogClient(site: bilibili, origin: client.origin)) == nil)

    let cached = catalogListPage([("cached", "https://img.example/cached.jpg")])
    #expect(answers.store(cached, for: key, fetched: Date()))
    CatalogCategoryProbe.serve(Data(#"{"list":[{"vod_id":"fresh","vod_name":"Fresh","vod_pic":"https://img.example/fresh.jpg"}]}"#.utf8))
    let first = CatalogBrowser(answers: answers)
    await first.load(request, client: client)
    #expect(first.videos.map(\.id) == ["cached"])
    #expect(first.loaded && !first.busy && first.error == nil)
    #expect(CatalogCategoryProbe.requests == 0)
    await first.load(request, client: client, forceRefresh: true)
    #expect(first.videos.map(\.id) == ["fresh"])
    #expect(CatalogCategoryProbe.requests == 1)
    for _ in 0..<200 {
        if answers.kept(CatalogPage.self, for: key)?.value.videos.first?.id == "fresh" { break }
        try await Task.sleep(for: .milliseconds(10))
    }

    #expect(answers.store(cached, for: key, fetched: Date(timeIntervalSinceNow: -120)))
    CatalogCategoryProbe.serve(Data(#"{"list":[{"vod_id":"fresh","vod_name":"Fresh","vod_pic":"https://img.example/fresh.jpg"}]}"#.utf8))
    let second = CatalogBrowser(answers: answers)
    await second.load(request, client: client)
    #expect(second.videos.map(\.id) == ["fresh"])
    #expect(CatalogCategoryProbe.requests == 1)
    for _ in 0..<200 {
        if answers.kept(CatalogPage.self, for: key)?.value.videos.map(\.id) == ["fresh"] { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(answers.kept(CatalogPage.self, for: key)?.value.videos.map(\.id) == ["fresh"])
}

private final class CatalogCategoryProbe: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answer = Data()
    nonisolated(unsafe) private static var count = 0
    static func serve(_ data: Data) { lock.withLock { answer = data; count = 0 } }
    static var requests: Int { lock.withLock { count } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body = Self.lock.withLock { () -> Data in Self.count += 1; return Self.answer }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
