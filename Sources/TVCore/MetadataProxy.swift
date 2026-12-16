import Foundation

/// Settings › "Load Pictures and Info Through Yingxia": TMDB, Douban and Bangumi pictures, and the Douban, Wikidata
/// and IMDb lookups the app makes itself, go through the yingxia-tmdb Worker's /v1/proxy/ instead of straight to
/// those hosts, for networks that block or crawl them (#237). On unless turned off; when the Worker can't answer, the
/// app asks the host itself (`data(for:session:)`, PosterLoader). Only these hosts: video,
/// sources, drives and sign-ins never go through it, and the Worker relays nothing else (Services/tmdb-match/src/proxy.ts).
public enum MetadataProxy {
    public static let key = "metadataProxy"
    /// The header the Worker puts on its relayed answers (proxy.ts `MARK`).
    static let mark = "x-yingxia-proxy"
    public static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// The address to fetch `url` from: the Worker's copy when the setting is on and the Worker relays its host.
    public static func route(_ url: URL) -> URL {
        enabled ? relayed(url) ?? url : url
    }

    public static func route(_ url: URL?) -> URL? { url.map { route($0) } }

    /// `request` sent to `route(_:)`'s address, with its method, headers and body.
    public static func route(_ request: URLRequest) -> URLRequest {
        guard let url = request.url else { return request }
        var request = request
        request.url = route(url)
        return request
    }

    /// `request`'s answer through the Worker when the setting is on, and straight from its host when the Worker gives
    /// none: unreachable, its own failure (5xx or 429), or an answer without its mark (a Worker from before the
    /// relay, a captive portal), so pictures and lookups never depend on it alone. A Worker that has not answered
    /// after a short wait is raced by the host itself, so a distant or loaded Worker doesn't hold up a host that is
    /// reachable; a fast Worker answer still wins.
    public static func data(for request: URLRequest, session: URLSession = .shared) async throws -> (Data, URLResponse) {
        let routed = route(request)
        guard routed.url != request.url else { return try await session.data(for: request) }
        let hedged = HedgedRequest(session: session, worker: routed, direct: request)
        return try await hedged.run()
    }

    static func relays(_ host: String) -> Bool {
        switch host {
        case "images.tmdb.org", "image.tmdb.org", "lain.bgm.tv", "m.douban.com", "www.douban.com", "query.wikidata.org",
             "api.graphql.imdb.com", "raw.githubusercontent.com", "streambridge-studio-markers.vercel.app": return true
        default:
            // img1.doubanio.com … img9.doubanio.com
            guard host.hasSuffix(".doubanio.com") else { return false }
            let name = host.dropLast(".doubanio.com".count)
            return name.hasPrefix("img") && name.count > 3 && name.dropFirst(3).allSatisfy(\.isASCII) && name.dropFirst(3).allSatisfy(\.isNumber)
        }
    }

    /// `url` as `base`'s proxy/<host><path>?<query>, or nil for a host the Worker doesn't relay.
    static func relayed(_ url: URL, base: URL = TMDBMatch.base) -> URL? {
        guard ["https", "http"].contains(url.scheme?.lowercased()), url.port == nil, url.user == nil,
              let host = url.host()?.lowercased(), relays(host),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        // GitHub's raw files: only the badge pack users shared (xijing-club's pppboom) and its pictures.
        guard host != "raw.githubusercontent.com" || path.hasPrefix("/zxxlxj/rex-m/") else { return nil }
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        var root = base.absoluteString
        if !root.hasSuffix("/") { root += "/" }
        return URL(string: root + "proxy/" + host + path + query)
    }

    fileprivate static func acceptableWorker(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.value(forHTTPHeaderField: mark) != nil && http.statusCode < 500 && http.statusCode != 429
    }

    /// A direct answer that shouldn't beat a pending Worker: a block page or rate limit can arrive faster than the
    /// Worker's real answer, so keep waiting for the Worker instead of accepting it early. When the Worker also
    /// fails, the host's own answer is still returned as before.
    fileprivate static func acceptableDirect(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.statusCode < 500 && http.statusCode != 429 && http.statusCode != 403
    }
}

/// One relayed request: the Worker leads, and the host itself is asked when the Worker fails or hasn't answered
/// after `hedgeDelay`. Whichever acceptable answer arrives first wins; the other request is cancelled.
private final class HedgedRequest: @unchecked Sendable {
    private struct Payload: @unchecked Sendable {
        let data: Data
        let response: URLResponse
    }

    private struct Completion {
        let continuation: CheckedContinuation<Payload, any Error>
        let tasks: [Task<Void, Never>]
        let result: Result<Payload, any Error>
    }

    private let lock = NSLock()
    private let session: URLSession
    private let workerRequest: URLRequest
    private let directRequest: URLRequest
    private let hedgeDelay: Duration

    private var continuation: CheckedContinuation<Payload, any Error>?
    private var workerTask: Task<Void, Never>?
    private var directTask: Task<Void, Never>?
    private var hedgeTask: Task<Void, Never>?
    private var workerResult: Result<Payload, any Error>?
    private var directResult: Result<Payload, any Error>?
    private var directStarted = false
    private var finished = false
    private var cancelled = false

    init(session: URLSession, worker: URLRequest, direct: URLRequest, hedgeDelay: Duration = .milliseconds(300)) {
        self.session = session
        self.workerRequest = worker
        self.directRequest = direct
        self.hedgeDelay = hedgeDelay
    }

    func run() async throws -> (Data, URLResponse) {
        let payload = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(continuation)
            }
        } onCancel: {
            cancel()
        }
        return (payload.data, payload.response)
    }

    private func start(_ continuation: CheckedContinuation<Payload, any Error>) {
        lock.lock()
        if cancelled || finished {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let workerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await session.data(for: workerRequest)
                receiveWorker(.success(Payload(data: data, response: response)))
            } catch {
                receiveWorker(.failure(error))
            }
        }
        self.workerTask = workerTask
        let hedgeTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: hedgeDelay)
            } catch {
                return
            }
            hedgeFired()
        }
        self.hedgeTask = hedgeTask
        lock.unlock()
    }

    private func receiveWorker(_ result: Result<Payload, any Error>) {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        workerResult = result
        if case .success(let payload) = result, MetadataProxy.acceptableWorker(payload.response) {
            finishLocked(with: .success(payload))
            return
        }
        if !directStarted { startDirectLocked() }
        if let directResult {
            finishLocked(with: directResult)
            return
        }
        lock.unlock()
    }

    private func receiveDirect(_ result: Result<Payload, any Error>) {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        directResult = result
        if case .success(let payload) = result, MetadataProxy.acceptableDirect(payload.response) {
            finishLocked(with: .success(payload))
            return
        }
        if workerResult != nil {
            finishLocked(with: result)
            return
        }
        lock.unlock()
    }

    private func hedgeFired() {
        lock.lock()
        guard !finished, !cancelled, !directStarted, workerResult == nil else {
            lock.unlock()
            return
        }
        startDirectLocked()
        lock.unlock()
    }

    /// Called with `lock` held.
    private func startDirectLocked() {
        guard !directStarted else { return }
        directStarted = true
        directTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await session.data(for: directRequest)
                receiveDirect(.success(Payload(data: data, response: response)))
            } catch {
                receiveDirect(.failure(error))
            }
        }
    }

    /// Called with `lock` held. Resumes the caller outside the lock with all other requests cancelled.
    private func finishLocked(with result: Result<Payload, any Error>) {
        guard !finished, let continuation else {
            lock.unlock()
            return
        }
        finished = true
        let completion = Completion(continuation: continuation,
                                    tasks: [workerTask, directTask, hedgeTask].compactMap { $0 },
                                    result: result)
        self.continuation = nil
        workerTask = nil
        directTask = nil
        hedgeTask = nil
        lock.unlock()
        for task in completion.tasks { task.cancel() }
        completion.continuation.resume(with: completion.result)
    }

    private func cancel() {
        lock.lock()
        guard !finished, !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        finishLocked(with: .failure(CancellationError()))
    }
}
