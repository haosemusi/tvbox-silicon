import Foundation
import Observation

/// Owns the requested catalog location so retries and overlapping requests stay consistent.
@MainActor @Observable public final class CatalogBrowser {
    public enum Request: Equatable, Sendable {
        case home
        /// `filters`: the category's filter choices, key to value (see `CategoryFilter`).
        case list(category: String?, query: String, page: Int, filters: [String: String] = [:])
    }
    public private(set) var categories: [Category] = []
    public private(set) var videos: [Video] = []
    /// Whether the source's home returned recommendations of its own, rather than falling straight into its first category.
    public private(set) var hasRecommendations = false
    public private(set) var category = ""
    /// The shown category's filter choices; kept when paging.
    public private(set) var filters: [String: String] = [:]
    public private(set) var query = ""
    public private(set) var page = 1
    /// The shape the shown list's answer gives its covers (TVBox `style`), width over height; nil when it gave none.
    public private(set) var coverRatio: Double?
    public private(set) var pageCount = 1
    /// Whether the shown list has another page to append. A home page is never appended.
    public var hasMore: Bool {
        guard case .list = request else { return false }
        return page < pageCount
    }
    public private(set) var busy = false
    public private(set) var loaded = false
    public private(set) var error: String?
    /// Appending a page keeps the shown videos in place, so it has its own state instead of `busy`.
    public private(set) var loadingMore = false
    public private(set) var moreError: String?
    public private(set) var request: Request = .home
    private var generation = 0
    /// Orders loads that read a kept answer before reaching the main request path.
    private var loadSequence = 0
    /// Shown from another page (`seed`) until the first home load answers; that load then refreshes it in place.
    private var seeded = false
    private var pending: Task<CatalogPage, Error>?
    private var pendingCategories: Task<CatalogPage, Error>?
    private var pendingMore: Task<CatalogPage, Error>?
    private var pendingPosters: Task<Void, Never>?
    private let answers: AnswerCache
    public init(answers: AnswerCache = .shared) { self.answers = answers }

    /// A category page kept for at most this long is shown without asking the source again. Older kept pages still
    /// draw at once, then refresh in the background.
    static let categoryFreshFor: TimeInterval = 60
    /// The key a category's first page is kept under, so going back to it draws its covers at once. Searches, later
    /// pages and account-bound Bilibili, Telegram and cloud-drive listings always ask for their own answer.
    nonisolated static func answerKey(for request: Request, client: CatalogClient) -> String? {
        guard case let .list(category, query, page, filters) = request,
              page == 1, query.isEmpty, let category, !category.isEmpty,
              !client.site.isBilibili, !client.site.isTelegram, !client.site.isCloudFiles else { return nil }
        let choices = filters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return AnswerCache.key("catalog.list", client.site.key, client.origin.absoluteString, client.site.api, category, choices)
    }

    /// Release this page's work without discarding already displayed content.
    public func cancel() {
        generation += 1
        loadSequence += 1
        pending?.cancel(); pending = nil
        pendingCategories?.cancel(); pendingCategories = nil
        pendingMore?.cancel(); pendingMore = nil
        pendingPosters?.cancel(); pendingPosters = nil
        loadingMore = false; moreError = nil
        if busy { loaded = false }
        busy = false
    }

    public func load(_ request: Request, client: CatalogClient, forceRefresh: Bool = false) async {
        let fill: @Sendable (CatalogPage) async -> CatalogPage = { page in
            await client.fillingPosters(in: page)
        }
        loadSequence += 1
        let sequence = loadSequence
        let answers = answers
        var cached: AnswerCache.Kept<CatalogPage>?
        if let key = Self.answerKey(for: request, client: client) {
            cached = await Task.detached(priority: .userInitiated) {
                answers.kept(CatalogPage.self, for: key)
            }.value
        }
        guard !Task.isCancelled, sequence == loadSequence else { return }
        let fresh = !forceRefresh && (cached.map { Date().timeIntervalSince($0.fetched) < Self.categoryFreshFor } ?? false)
        let persist: @Sendable (Request, CatalogPage) -> Void = { request, page in
            guard !page.videos.isEmpty, let key = Self.answerKey(for: request, client: client) else { return }
            Task.detached(priority: .utility) { _ = answers.store(page, for: key) }
        }
        await load(request, context: client.reportContext, paginatesHome: client.site.isTelegram,
                   cached: cached?.value, revalidate: !fresh, persist: persist,
                   posters: client.site.type == 1 ? fill : nil) { request in
            switch request {
            case .home: return try await client.home(waitForPosters: false)
            case let .list(category, query, page, filters): return try await client.list(category: category, query: query, page: page, filters: filters)
            }
        }
    }

    /// Appends the next page of the shown list, as scrolling to the end of it does.
    public func loadMore(client: CatalogClient) async {
        await loadMore(context: client.reportContext) { request in
            switch request {
            case .home: return try await client.home(waitForPosters: false)
            case let .list(category, query, page, filters): return try await client.list(category: category, query: query, page: page, filters: filters)
            }
        }
    }

    /// Shows the home another page already has (Watch Now's picks for this source) at once. The next home load runs
    /// without clearing or dimming it and replaces it only if the source answers differently; a failure keeps it.
    public func seed(videos: [Video], categories: [Category]) {
        guard !loaded, !busy, self.videos.isEmpty, !videos.isEmpty else { return }
        var seen = Set<String>()
        self.videos = videos.filter { seen.insert($0.id).inserted }
        self.categories = categories
        hasRecommendations = true
        request = .home; category = ""; query = ""; page = 1; pageCount = 1; filters = [:]
        seeded = true
    }

    /// The category bar another page already has (Watch Now's rows), for a page that opens on one of its categories.
    public func seed(categories: [Category], hasRecommendations: Bool = false) {
        guard !loaded, !busy, self.categories.isEmpty else { return }
        self.categories = categories
        self.hasRecommendations = hasRecommendations
    }

    /// The category bar for a page that opened on a search: categories only come with the home
    /// answer, so fetch it without touching the videos on screen.
    public func loadCategories(client: CatalogClient) async {
        await loadCategories { try await client.home(waitForPosters: false) }
    }

    public func loadCategories(fetch: @escaping @Sendable () async throws -> CatalogPage) async {
        guard !Task.isCancelled, categories.isEmpty, pendingCategories == nil else { return }
        let current = generation
        let task = Task { try await fetch() }
        pendingCategories = task
        defer { if generation == current { pendingCategories = nil } }
        let home = try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard generation == current, !Task.isCancelled, !task.isCancelled, categories.isEmpty, let home else { return }
        categories = home.categories
        hasRecommendations = !home.videos.isEmpty
    }

    public func load(_ request: Request, context: String = "-", paginatesHome: Bool = false,
                     cached: CatalogPage? = nil, revalidate: Bool = true,
                     persist: (@Sendable (Request, CatalogPage) -> Void)? = nil,
                     posters: (@Sendable (CatalogPage) async -> CatalogPage)? = nil,
                     fetch: @escaping @Sendable (Request) async throws -> CatalogPage) async {
        guard !Task.isCancelled else { return }
        pending?.cancel()
        pendingPosters?.cancel(); pendingPosters = nil
        pendingCategories?.cancel(); pendingCategories = nil
        pendingMore?.cancel(); pendingMore = nil
        generation += 1
        let current = generation
        let refreshing = (seeded && request == .home && !videos.isEmpty) || cached != nil
        seeded = false
        self.request = request
        busy = !refreshing; loaded = cached != nil; error = nil
        loadingMore = false; moreError = nil
        switch request {
        case .home: category = ""; query = ""; page = 1; filters = [:]
        case let .list(category, query, page, filters):
            self.category = category ?? ""; self.query = query; self.page = page; self.filters = filters
        }
        if let cached {
            var seen = Set<String>()
            videos = cached.videos.filter { seen.insert($0.id).inserted }
            pageCount = cached.pageCount
            coverRatio = cached.coverRatio
        } else if !refreshing { videos = []; pageCount = 1; coverRatio = nil }
        defer { if generation == current { pending = nil; busy = false; if !Task.isCancelled { loaded = true } } }
        func fillPosters(_ page: CatalogPage) {
            guard let posters, page.videos.contains(where: { $0.poster == nil }) else { return }
            let current = generation
            pendingPosters = Task { @MainActor [weak self] in
                let updated = await posters(page)
                guard !Task.isCancelled, let self, self.generation == current else { return }
                self.mergePosters(from: updated.videos, persist: persist)
                self.pendingPosters = nil
            }
        }
        if let cached, !revalidate {
            fillPosters(cached)
            return
        }
        func perform(_ request: Request) async throws -> CatalogPage {
            let task = Task { try await fetch(request) }
            pending = task
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        do {
            var result = try await perform(request)
            guard generation == current, !Task.isCancelled else { return }
            if request == .home {
                if !refreshing || !result.categories.isEmpty { categories = result.categories }
                hasRecommendations = !result.videos.isEmpty
                if result.videos.isEmpty, let first = categories.first {
                    category = first.id
                    filters = CategoryFilter.initialChoices(first.filters)
                    self.request = .list(category: first.id, query: "", page: 1, filters: filters)
                    result = try await perform(self.request)
                } else if paginatesHome, result.pageCount > 1 {
                    self.request = .list(category: nil, query: "", page: 1)
                }
            }
            guard generation == current, !Task.isCancelled else { return }
            var seen = Set<String>()
            let fresh = result.videos.filter { seen.insert($0.id).inserted }
            let previous = refreshing
                ? Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                : [:]
            let displayed = fresh.map { video in
                guard video.poster == nil, let old = previous[video.id], old.poster != nil else { return video }
                return video.keepingPoster(old.poster, headers: old.posterHeaders)
            }
            // A refresh that answers the same leaves the shown covers untouched.
            if !refreshing || displayed != videos { videos = displayed }
            pageCount = result.pageCount
            coverRatio = result.coverRatio
            persist?(self.request, CatalogPage(categories: [], videos: videos, pageCount: pageCount, coverRatio: coverRatio))
            fillPosters(result.keepingVideos(displayed))
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "\(request == .home ? "home" : "list") \(context)", error)
            if !refreshing { self.error = ErrorPresentation.reason(for: error) }
        }
    }

    /// Merge late covers into whatever the list currently holds, keeping an appended page or a concurrent update.
    private func mergePosters(from updated: [Video], persist: (@Sendable (Request, CatalogPage) -> Void)?) {
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = videos.map { video in
            guard video.poster == nil, let poster = byID[video.id]?.poster else { return video }
            return video.keepingPoster(poster, headers: byID[video.id]?.posterHeaders)
        }
        if merged != videos {
            videos = merged
            persist?(request, CatalogPage(categories: [], videos: merged, pageCount: pageCount, coverRatio: coverRatio))
        }
    }

    /// Appends the next page without emptying what the list shows. The footer offers Retry from `moreError`;
    /// the page's own error state stays reserved for a first page that failed to load.
    public func loadMore(context: String = "-", fetch: @escaping @Sendable (Request) async throws -> CatalogPage) async {
        guard !Task.isCancelled, !busy, !loadingMore, hasMore,
              case let .list(category, query, current, filters) = request else { return }
        let currentGeneration = generation
        let next = current + 1
        loadingMore = true; moreError = nil
        defer { if generation == currentGeneration { pendingMore = nil; loadingMore = false } }
        let task = Task { try await fetch(.list(category: category, query: query, page: next, filters: filters)) }
        pendingMore = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == currentGeneration, !Task.isCancelled, !task.isCancelled else { return }
            var seen = Set(videos.map(\.id))
            let fresh = result.videos.filter { seen.insert($0.id).inserted }
            videos += fresh
            page = next
            // A source that ignores the page number answers every page with the same list. One empty answer
            // ends the list instead of scrolling forever. A later page without `pagecount` reads as 1, so the
            // count only grows: the first page's count still holds.
            pageCount = fresh.isEmpty ? next : max(pageCount, result.pageCount)
            self.request = .list(category: category, query: query, page: next, filters: filters)
        } catch {
            guard generation == currentGeneration, !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "more \(context)", error)
            moreError = error.localizedDescription
        }
    }
}
