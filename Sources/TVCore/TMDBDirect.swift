import Foundation

/// A viewer's own TMDB API key (v3 API Key or v4 Read Access Token). It is kept in this device's Keychain and is
/// never synced. When it is set, TMDB data is asked of TMDB directly first, falling back to the Worker only when the
/// direct request fails.
public enum TMDBKeyStore {
    static let account = "tmdb-api-key"
    static let vault = SecretVault(store: SecretStores.app, account: account, legacyFile: nil)

    public static var apiKey: String? {
        guard let data = try? vault.read() else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    public static var hasKey: Bool { apiKey != nil }

    /// Saves `key` on this device; nil or empty removes it.
    public static func save(_ key: String?) throws {
        let value = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try vault.write(value.isEmpty ? nil : Data(value.utf8))
    }

    /// Asks TMDB whether it accepts `key` as a v3 API Key or a v4 Read Access Token.
    public static func verify(_ key: String, session: URLSession = .shared) async throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw TMDBMatch.Failure(code: "empty", message: L10n.text("Paste your TMDB API key")) }
        let client = TMDBDirectClient(key: value, session: session)
        do {
            _ = try await client.get("configuration")
        } catch let failure as TMDBMatch.Failure where failure.code == "unauthorized" {
            throw TMDBMatch.Failure(code: "unauthorized", message: L10n.text("TMDB didn't accept this API key. Check that you pasted a v3 API Key or v4 Read Access Token."))
        } catch let error as TMDBMatch.Failure {
            throw error
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            throw TMDBMatch.Failure(code: "network", message: L10n.text("Couldn't reach TMDB. Check your network and try again."))
        }
    }
}

/// The TMDB v3 API, spoken directly with the viewer's own key: v4 Read Access Tokens go in the Authorization header,
/// v3 API Keys in the `api_key` query item.
struct TMDBDirectClient: Sendable {
    static let defaultBase = URL(string: "https://api.themoviedb.org/3/")!
    let key: String
    let base: URL
    let session: URLSession
    var reload = false

    init(key: String, base: URL = TMDBDirectClient.defaultBase, session: URLSession = .shared) {
        self.key = key
        self.base = base
        self.session = session
    }

    var usesBearer: Bool {
        key.hasPrefix("eyJ") || (key.count > 60 && key.filter { $0 == "." }.count == 2)
    }

    /// `nil` when TMDB answers 404.
    func get(_ path: String, query: [String: String] = [:]) async throws -> JSONValue? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var parts = URLComponents(url: base.appending(path: trimmed), resolvingAgainstBaseURL: false) else {
            throw TMDBMatch.Failure(code: "url", message: "Invalid TMDB address")
        }
        var items = query.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        if !usesBearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        parts.queryItems = items
        guard let url = parts.url else { throw TMDBMatch.Failure(code: "url", message: "Invalid TMDB address") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        if reload { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if usesBearer { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        for attempt in 0...2 {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 429, attempt < 2 {
                let seconds = min(max(Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1, 0), 4)
                try await Task.sleep(for: .seconds(max(1, seconds)))
                continue
            }
            if status == 404 { return nil }
            guard status == 200 else {
                throw TMDBMatch.Failure(code: status == 401 || status == 403 ? "unauthorized" : "http", message: "HTTP \(status)")
            }
            return try JSONDecoder().decode(JSONValue.self, from: data)
        }
        throw TMDBMatch.Failure(code: "http", message: "HTTP 429")
    }
}

/// Where the direct client comes from: the viewer's own key, or a test override. QA launches that point `-qaTMDB` at
/// a local Worker keep using that Worker so their fixtures stay in charge.
enum TMDBDirectRuntime {
    #if DEBUG
    struct KeyOverride: Sendable { var key: String? }
    @TaskLocal static var keyOverride: KeyOverride?
    #endif

    static func client(session: URLSession = .shared, reload: Bool = false) -> TMDBDirectClient? {
        func direct(_ key: String) -> TMDBDirectClient {
            var client = TMDBDirectClient(key: key, session: session)
            client.reload = reload
            return client
        }
        if TMDBMatch.base != TMDBMatch.endpoint { return nil }
        #if DEBUG
        if let override = keyOverride {
            guard let key = override.key, !key.isEmpty else { return nil }
            return direct(key)
        }
        #endif
        guard SecretStores.isApp, let key = TMDBKeyStore.apiKey else { return nil }
        return direct(key)
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

extension JSONValue {
    var objectValue: [String: JSONValue] { if case .object(let value) = self { value } else { [:] } }
    var arrayValue: [JSONValue] { if case .array(let value) = self { value } else { [] } }
    var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    var numberValue: Double? { if case .number(let value) = self, value.isFinite { value } else { nil } }
    var intValue: Int? {
        guard case .number(let value) = self, value.isFinite, value.rounded() == value,
              value >= Double(Int.min), value <= Double(Int.max) else { return nil }
        return Int(value)
    }
    var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    func field(_ key: String) -> JSONValue? { objectValue[key] }
    func text(_ key: String) -> String? { field(key)?.stringValue }
    func integer(_ key: String) -> Int? { field(key)?.intValue }
    func double(_ key: String) -> Double? { field(key)?.numberValue }
    func bool(_ key: String) -> Bool? { field(key)?.boolValue }
    func list(_ key: String) -> [JSONValue] { field(key)?.arrayValue ?? [] }
}

extension Dictionary where Key == String, Value == JSONValue {
    func field(_ key: String) -> JSONValue? { self[key] }
    func text(_ key: String) -> String? { self[key]?.stringValue }
    func integer(_ key: String) -> Int? { self[key]?.intValue }
    func double(_ key: String) -> Double? { self[key]?.numberValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }
    func list(_ key: String) -> [JSONValue] { self[key]?.arrayValue ?? [] }
}

/// TMDB's own endpoints, mapped to the app's models. Mirrors the rules Services/tmdb-match applies to the Worker's
/// answers (genres, years, artwork sizes, recommendations, the TV airing calendar and Douban title matching).
enum TMDBDirect {
    static let imageBase = "https://image.tmdb.org/t/p/"
    static let spamPattern = #"(?i)https?://|www\.|[a-z0-9-]+\.(?:com|net|org|cc|top|xyz|vip|me|tv|co|info|io|app|club|site|live|link|shop|fun|icu|pw)\b"#

    // MARK: Primitives

    static func trimmed(_ value: JSONValue?, _ max: Int) -> String {
        guard case .string(let raw)? = value else { return "" }
        return trimmed(raw, max)
    }

    static func trimmed(_ raw: String?, _ max: Int) -> String {
        guard let raw else { return "" }
        return trimmed(raw, max)
    }

    static func trimmed(_ raw: String, _ max: Int) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
    }

    static func clipped(_ value: JSONValue?, _ max: Int) -> String {
        guard case .string(let raw)? = value else { return "" }
        return clipped(raw, max)
    }

    static func clipped(_ raw: String?, _ max: Int) -> String {
        guard let raw else { return "" }
        return clipped(raw, max)
    }

    static func clipped(_ raw: String, _ max: Int) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if value.unicodeScalars.contains(where: { (0x1D400...0x1D7FF).contains($0.value) }) { return "" }
        if value.range(of: spamPattern, options: .regularExpression) != nil { return "" }
        return String(value.prefix(max))
    }

    static func nonEmpty(_ value: String) -> String? {
        value.isEmpty ? nil : value
    }

    static func image(_ path: String?, _ size: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: imageBase + size + path)
    }

    static func year(_ date: String?) -> Int? {
        guard let date, date.count >= 4 else { return nil }
        let prefix = String(date.prefix(4))
        return prefix.allSatisfy(\.isNumber) ? Int(prefix) : nil
    }

    static func dateText(_ value: JSONValue?) -> String? {
        guard case .string(let text)? = value, !text.isEmpty else { return nil }
        return text
    }

    static func isoDate(_ value: String?) -> String? {
        guard let value, value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func failure(_ code: String) -> TMDBMatch.Failure {
        TMDBMatch.Failure(code: code, message: "TMDB request wasn't valid: \(code)")
    }

    /// Runs `operation` over `values` with at most `limit` requests in flight, keeping order.
    static func mapLimited<T: Sendable, R: Sendable>(_ values: [T], limit: Int,
                                                     _ operation: @escaping @Sendable (T) async throws -> R) async -> [Result<R, Error>] {
        guard !values.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Result<R, Error>).self) { group in
            var results = [Result<R, Error>?](repeating: nil, count: values.count)
            var next = 0
            let cap = max(1, min(limit, values.count))
            while next < cap {
                let index = next
                let value = values[index]
                group.addTask {
                    do { return (index, .success(try await operation(value))) }
                    catch { return (index, .failure(error)) }
                }
                next += 1
            }
            while let (index, result) = await group.next() {
                results[index] = result
                if next < values.count {
                    let index = next
                    let value = values[index]
                    group.addTask {
                        do { return (index, .success(try await operation(value))) }
                        catch { return (index, .failure(error)) }
                    }
                    next += 1
                }
            }
            return results.map { $0 ?? .failure(CancellationError()) }
        }
    }

    // MARK: Details

    static func details(_ client: TMDBDirectClient, type: TMDBMatch.MediaType, id: Int, season seasonNumber: Int?,
                        language: String) async throws -> TMDBMatch.Details? {
        let tv = type == .tv
        let lang = language.split(separator: "-").first.map(String.init) ?? language
        let append = tv
            ? "aggregate_credits,alternative_titles,images,translations,recommendations,similar,videos,external_ids"
            : "credits,alternative_titles,images,translations,recommendations,similar,videos"
        guard let value = try await client.get("\(type.rawValue)/\(id)", query: [
            "language": language,
            "append_to_response": append,
            "include_image_language": "\(lang),en,null",
            "include_video_language": "\(lang),en,null",
        ]) else { return nil }
        let item = value.objectValue
        let seasonSummaries = item.list("seasons").compactMap { entry -> TMDBMatch.SeasonSummary? in
            guard let number = entry.integer("season_number") else { return nil }
            return .init(number: number, name: clipped(entry.text("name"), 80), episodeCount: entry.integer("episode_count") ?? 0,
                         year: year(dateText(entry.field("air_date"))), poster: image(entry.text("poster_path"), "w342"))
        }
        var season: TMDBMatch.Season?
        if tv, let seasonNumber, seasonSummaries.contains(where: { $0.number == seasonNumber }) {
            let seasonValue = try await client.get("tv/\(id)/season/\(seasonNumber)", query: ["language": language])
            if let seasonValue {
                let episodes = seasonValue.list("episodes").compactMap { episode -> TMDBMatch.EpisodeInfo? in
                    guard let number = episode.integer("episode_number") else { return nil }
                    let votes = episode.integer("vote_count") ?? 0
                    return .init(number: number, name: clipped(episode.text("name"), 120), overview: clipped(episode.text("overview"), 600),
                                 still: image(episode.text("still_path"), "w300"), airDate: episode.text("air_date"),
                                 runtime: episode.double("runtime"), rating: votes > 0 ? episode.double("vote_average") : nil)
                }
                season = .init(number: seasonNumber, name: clipped(seasonValue.text("name"), 80),
                               overview: clipped(seasonValue.text("overview"), 2000), poster: image(seasonValue.text("poster_path"), "w342"),
                               year: year(dateText(seasonValue.field("air_date"))), episodes: episodes)
            }
        }
        let credits = tv ? item.field("aggregate_credits") : item.field("credits")
        let cast: [TMDBMatch.Person] = credits?.list("cast").prefix(16).map { person in
            let roleRaw: String? = tv ? person.list("roles").first?.text("character") : person.text("character")
            let personID = person.integer("id")
            return .init(id: (personID ?? 0) > 0 ? personID : nil, name: clipped(person.text("name"), 80),
                         role: nonEmpty(clipped(roleRaw, 80)), profile: image(person.text("profile_path"), "w185"))
        } ?? []
        let crew: [TMDBMatch.Person]
        if tv {
            crew = item.list("created_by").prefix(4).map { person in
                let personID = person.integer("id")
                return .init(id: (personID ?? 0) > 0 ? personID : nil, name: clipped(person.text("name"), 80), role: "Creator",
                             profile: image(person.text("profile_path"), "w185"))
            }
        } else {
            crew = (credits?.list("crew") ?? []).filter { $0.text("job") == "Director" }.prefix(3).map { person in
                let personID = person.integer("id")
                return .init(id: (personID ?? 0) > 0 ? personID : nil, name: clipped(person.text("name"), 80), role: "Director",
                             profile: image(person.text("profile_path"), "w185"))
            }
        }
        let brands = tv ? item.list("networks") : item.list("production_companies")
        let studios: [TMDBMatch.Studio] = brands.prefix(8).map { entry in
            let entryID = entry.integer("id")
            return .init(id: (entryID ?? 0) > 0 ? entryID : nil, kind: tv ? "network" : "company",
                         name: clipped(entry.text("name"), 60), logo: image(entry.text("logo_path"), "w300"))
        }
        let networks: [String] = brands.prefix(3).map { clipped($0.text("name"), 60) }
        let genresList = item.list("genres")
        let genreNames = genresList.map { clipped($0.text("name"), 40) }.filter { !$0.isEmpty }
        let genreItems: [TMDBCatalog.Keyword] = genresList.compactMap { genre in
            guard let genreID = genre.integer("id"), genreID > 0 else { return nil }
            let name = clipped(genre.text("name"), 40)
            return name.isEmpty ? nil : TMDBCatalog.Keyword(id: genreID, name: name)
        }
        let date = dateText(tv ? item.field("first_air_date") : item.field("release_date"))
        let rawIMDB = tv ? item.field("external_ids")?.text("imdb_id") : (item.text("imdb_id") ?? item.field("external_ids")?.text("imdb_id"))
        let imdbID: String? = {
            guard let rawIMDB, rawIMDB == rawIMDB.trimmingCharacters(in: .whitespacesAndNewlines),
                  rawIMDB.range(of: #"^tt[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            return rawIMDB
        }()
        let rawName = clipped(tv ? item.text("name") : item.text("title"), 200)
        let name = nonEmpty(rawName) ?? translated(item, language, tv ? "name" : "title")
        let tagline = nonEmpty(clipped(item.text("tagline"), 300)) ?? translated(item, language, "tagline")
        let overview = nonEmpty(clipped(item.text("overview"), 2000)) ?? translated(item, language, "overview")
        let routes = item.field("images")?.objectValue ?? [:]
        let stills: [URL] = {
            var seen = Set<String>()
            var values: [URL] = []
            for entry in routes.list("backdrops") {
                guard let path = entry.text("file_path"), !path.isEmpty, (entry.double("aspect_ratio") ?? 0) > 1 else { continue }
                guard seen.insert(path).inserted, let url = image(path, "w780") else { continue }
                values.append(url)
            }
            return Array(values.prefix(8))
        }()
        return TMDBMatch.Details(
            mediaType: type, id: id, imdbID: imdbID, name: name, originalName: clipped(tv ? item.text("original_name") : item.text("original_title"), 200),
            tagline: tagline, overview: overview, year: year(date), date: date, genres: genreNames, genreItems: genreItems,
            runtime: tv ? item.list("episode_run_time").first?.numberValue : item.double("runtime"),
            rating: (item.integer("vote_count") ?? 0) > 0 ? item.double("vote_average") : nil,
            voteCount: item.integer("vote_count") ?? 0,
            countries: tv ? item.list("origin_country").compactMap(\.stringValue) : item.list("production_countries").compactMap { $0.text("iso_3166_1") },
            status: nonEmpty(clipped(item.text("status"), 40)),
            poster: image(item.text("poster_path"), "w500"), backdrop: image(item.text("backdrop_path"), "w1280"),
            logo: logo(routes, language), heroPoster: heroPoster(routes, fallback: item.text("poster_path")),
            trailer: trailer(item.field("videos")?.objectValue ?? [:], language, imdbID: rawIMDB), stills: stills,
            studios: studios, cast: cast, crew: crew, networks: networks, seasons: seasonSummaries, season: season,
            recommendations: related(item, type: type), link: URL(string: "https://www.themoviedb.org/\(type.rawValue)/\(id)")!,
            otherNames: otherNames(item, tv: tv))
    }

    static func translated(_ item: [String: JSONValue], _ language: String, _ field: String) -> String {
        let entries = item.field("translations")?.list("translations") ?? []
        let zh = ["zh-CN", "zh-SG", "zh-TW", "zh-HK"]
        let first = language.hasPrefix("zh") ? [language] + zh.filter { $0 != language } : [language]
        for code in first + ["en-US"] {
            let parts = code.split(separator: "-", maxSplits: 1).map(String.init)
            let lang = parts.first ?? code
            let region = parts.count > 1 ? parts[1] : nil
            let found = entries.first { $0.text("iso_639_1") == lang && $0.text("iso_3166_1") == region }
                ?? (region == nil ? entries.first { $0.text("iso_639_1") == lang } : nil)
            let text = clipped(found?.field("data")?.field(field), 2000)
            if !text.isEmpty { return text }
        }
        return ""
    }

    static func otherNames(_ item: [String: JSONValue], tv: Bool) -> [String] {
        let titles = tv ? (item.field("alternative_titles")?.list("results") ?? []) : (item.field("alternative_titles")?.list("titles") ?? [])
        var names: [String] = []
        var seen = Set<String>()
        for entry in titles {
            let name = clipped(entry.text("title"), 80)
            if !name.isEmpty, seen.insert(name).inserted { names.append(name) }
        }
        for entry in item.field("translations")?.list("translations") ?? [] {
            let name = clipped(entry.field("data")?.text(tv ? "name" : "title"), 80)
            if !name.isEmpty, seen.insert(name).inserted { names.append(name) }
        }
        return Array(names.prefix(30))
    }

    static func related(_ item: [String: JSONValue], type: TMDBMatch.MediaType, limit: Int = 12) -> [TMDBMatch.Candidate] {
        var seen = Set(["\(type.rawValue):\(item.integer("id") ?? 0)"])
        var values: [TMDBMatch.Candidate] = []
        let results = (item.field("recommendations")?.list("results") ?? [])
            + (item.field("similar")?.list("results") ?? [])
        for result in results {
            if values.count >= limit { break }
            let mediaType = result.text("media_type").flatMap(TMDBMatch.MediaType.init(rawValue:)) ?? type
            let tv = mediaType == .tv
            let name = clipped(tv ? result.text("name") : result.text("title"), 120)
            guard let id = result.integer("id"), id > 0, result.bool("adult") != true, !name.isEmpty,
                  let poster = image(result.text("poster_path"), "w342") else { continue }
            let key = "\(mediaType.rawValue):\(id)"
            guard seen.insert(key).inserted else { continue }
            let original = clipped(tv ? result.text("original_name") : result.text("original_title"), 120)
            let overview = clipped(result.text("overview"), 200)
            values.append(TMDBMatch.Candidate(mediaType: mediaType, id: id, name: name, originalName: nonEmpty(original),
                                              year: year(dateText(tv ? result.field("first_air_date") : result.field("release_date"))),
                                              poster: poster, overview: nonEmpty(overview)))
        }
        return values
    }

    static func logo(_ images: [String: JSONValue], _ language: String) -> URL? {
        let logos = images.list("logos").filter { $0.text("file_path")?.hasSuffix(".png") == true }
        let lang = language.split(separator: "-").first.map(String.init) ?? language
        let pick = logos.first { $0.text("iso_639_1") == lang } ?? logos.first { $0.text("iso_639_1") == "en" }
            ?? logos.first { $0.field("iso_639_1") == nil || $0.field("iso_639_1") == .null }
        return image(pick?.text("file_path"), "w500")
    }

    static func heroPoster(_ images: [String: JSONValue], fallback: String?) -> URL? {
        var posters = images.list("posters").filter { entry in
            guard entry.field("iso_639_1") == nil || entry.field("iso_639_1") == .null,
                  let path = entry.text("file_path"), !path.isEmpty, let ratio = entry.double("aspect_ratio") else { return false }
            return ratio >= 0.5 && ratio <= 0.85
        }
        posters.sort { first, second in
            let left = first.integer("vote_count") ?? 0, right = second.integer("vote_count") ?? 0
            if left != right { return left > right }
            return (first.integer("width") ?? 0) > (second.integer("width") ?? 0)
        }
        return image(posters.first?.text("file_path") ?? fallback, "original")
    }

    static func trailer(_ videos: [String: JSONValue], _ language: String, imdbID: String?) -> TMDBMatch.Trailer? {
        if let imdbID, imdbID.range(of: #"^tt\d{5,12}$"#, options: .regularExpression) != nil {
            return TMDBMatch.Trailer(site: "IMDb", key: imdbID)
        }
        let lang = language.split(separator: "-").first.map(String.init) ?? language
        var best: (key: String, score: Int, published: String)?
        for entry in videos.list("results") {
            guard entry.text("site") == "YouTube", let key = entry.text("key"), key.count == 11,
                  key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
                  let kind = entry.text("type"), kind == "Trailer" || kind == "Teaser" else { continue }
            let score = (entry.bool("official") == true ? 8 : 0) + (kind == "Trailer" ? 4 : 0) + (entry.text("iso_639_1") == lang ? 2 : 0)
            let published = entry.text("published_at") ?? ""
            if best == nil || score > best!.score || (score == best!.score && published > best!.published) {
                best = (key, score, published)
            }
        }
        return best.map { TMDBMatch.Trailer(site: "YouTube", key: $0.key) }
    }

    // MARK: Viewer lookups

    static func search(_ client: TMDBDirectClient, query: String, language: String) async throws -> [TMDBMatch.SearchResult] {
        let body = try await client.get("search/multi", query: ["query": query, "language": language, "page": "1", "include_adult": "false"])
        return searchResults(body)
    }

    static func searchResults(_ body: JSONValue?) -> [TMDBMatch.SearchResult] {
        guard let body else { return [] }
        return body.list("results").compactMap { entry in
            guard let typeText = entry.text("media_type"), let type = TMDBMatch.MediaType(rawValue: typeText),
                  let id = entry.integer("id"), id > 0 else { return nil }
            let tv = type == .tv
            let name = trimmed(tv ? entry.field("name") : entry.field("title"), 200)
            guard !name.isEmpty else { return nil }
            let original = trimmed(tv ? entry.field("original_name") : entry.field("original_title"), 200)
            let date = dateText(tv ? entry.field("first_air_date") : entry.field("release_date"))
            return TMDBMatch.SearchResult(mediaType: type, id: id, name: name, originalName: nonEmpty(original), year: year(date),
                                          poster: image(entry.text("poster_path"), "w342"), backdrop: image(entry.text("backdrop_path"), "w780"),
                                          overview: trimmed(entry.field("overview"), 300), sources: 0)
        }
    }

    static func match(_ client: TMDBDirectClient, request: TMDBMatch.Request,
                      progress: @Sendable (TMDBMatch.Step) -> Void) async throws -> TMDBMatch.Answer {
        progress(.starting)
        let parsed = SeasonTitles.parse(request.title)
        let baseQuery = parsed.core.isEmpty ? request.title : parsed.core
        progress(.searching(baseQuery))
        var body = try await client.get("search/multi", query: ["query": baseQuery, "language": request.language, "page": "1", "include_adult": "false"])
        if rawResults(body).isEmpty, baseQuery != request.title {
            progress(.searching(request.title))
            body = try await client.get("search/multi", query: ["query": request.title, "language": request.language, "page": "1", "include_adult": "false"])
        }
        let results = rawResults(body)
        let requestedYear = request.year.flatMap { Int($0.prefix(4)) }
        let wantedNames = Set([request.title, baseQuery].map(CatalogDanmakuMatcher.normalized).filter { !$0.isEmpty })
        let tvHint = request.episodes.isEmpty == false || request.remarks.contains("集") || request.category?.contains("剧") == true
            || request.category?.contains("综艺") == true || request.category?.contains("动漫") == true || request.category?.contains("番") == true
        let movieHint = request.category?.contains("电影") == true
        struct Ranked {
            let candidate: TMDBMatch.Candidate
            let popularity: Double
            let voteCount: Int
            let year: Int?
            let exact: Bool
            let score: Double
        }
        var ranked: [Ranked] = []
        for entry in results {
            guard let typeText = entry.text("media_type"), let type = TMDBMatch.MediaType(rawValue: typeText),
                  let id = entry.integer("id"), id > 0, entry.bool("adult") != true else { continue }
            let tv = type == .tv
            let name = trimmed(tv ? entry.field("name") : entry.field("title"), 200)
            guard !name.isEmpty else { continue }
            let original = trimmed(tv ? entry.field("original_name") : entry.field("original_title"), 200)
            let date = dateText(tv ? entry.field("first_air_date") : entry.field("release_date"))
            let candidate = TMDBMatch.Candidate(mediaType: type, id: id, name: name, originalName: nonEmpty(original), year: year(date),
                                                poster: image(entry.text("poster_path"), "w342"),
                                                overview: nonEmpty(clipped(entry.field("overview"), 100)))
            let names = [name, original].map(CatalogDanmakuMatcher.normalized).filter { !$0.isEmpty }
            let exact = names.contains { value in wantedNames.contains(value) }
            let partial = !exact && names.contains { value in
                value.count >= 2 && wantedNames.contains { wanted in wanted.count >= 2 && (wanted.contains(value) || value.contains(wanted)) }
            }
            let popularity = max(0, entry.double("popularity") ?? 0)
            let voteCount = entry.integer("vote_count") ?? 0
            var score: Double = exact ? 100 : partial ? 35 : 0
            if let requestedYear {
                if let other = candidate.year {
                    let difference = abs(other - requestedYear)
                    score += difference == 0 ? 30 : difference == 1 ? 20 : difference == 2 ? 5 : -35
                }
            }
            if tvHint && tv { score += 8 }
            if movieHint && type == .movie { score += 8 }
            score += min(20, log10(popularity + 1) * 10)
            if voteCount > 0 { score += 1 }
            ranked.append(Ranked(candidate: candidate, popularity: popularity, voteCount: voteCount, year: candidate.year, exact: exact, score: score))
        }
        ranked.sort { first, second in
            if first.score != second.score { return first.score > second.score }
            if first.popularity != second.popularity { return first.popularity > second.popularity }
            return first.voteCount > second.voteCount
        }
        let exact = ranked.filter(\.exact)
        let candidates = Array(ranked.prefix(8).map(\.candidate))
        var winner: Ranked?
        if let requestedYear {
            let matching = exact.filter { candidate in
                guard let other = candidate.year else { return true }
                return abs(other - requestedYear) <= 1
            }
            if matching.count == 1 { winner = matching[0] }
        } else if exact.count == 1 {
            winner = exact[0]
        }
        guard let winner else {
            return TMDBMatch.Answer(status: ranked.isEmpty ? .notFound : .ambiguous, match: nil, season: parsed.season, numbering: .season,
                                    unmatched: "", candidates: candidates, details: nil)
        }
        let season = winner.candidate.mediaType == .tv ? (parsed.season ?? 1) : nil
        progress(.checking(winner.candidate.name, winner.candidate.year))
        progress(.loading)
        guard let details = try await details(client, type: winner.candidate.mediaType, id: winner.candidate.id, season: season,
                                              language: request.language) else {
            throw TMDBMatch.Failure(code: "http", message: "HTTP 404")
        }
        let yearMatched = requestedYear.flatMap { requested in winner.year.map { abs($0 - requested) <= 1 } } ?? false
        let match = TMDBMatch.Match(mediaType: winner.candidate.mediaType, id: winner.candidate.id, season: season, numbering: .season,
                                    offset: 0, confidence: yearMatched ? 0.95 : 0.85, unmatched: "")
        return TMDBMatch.Answer(status: .matched, match: match, season: season, numbering: .season, unmatched: "",
                                candidates: candidates, details: details)
    }

    private static func rawResults(_ body: JSONValue?) -> [JSONValue] {
        guard let body else { return [] }
        return body.list("results")
    }

    // MARK: Catalog

    struct FeedSpec {
        let path: String
        let type: TMDBMatch.MediaType?
        let params: [String: String]
    }

    static func feedSpec(_ feed: TMDBCatalog.Feed) -> FeedSpec? {
        switch feed {
        case .trending: return FeedSpec(path: "trending/all/week", type: nil, params: [:])
        case .movies: return FeedSpec(path: "movie/popular", type: .movie, params: [:])
        case .television: return FeedSpec(path: "tv/popular", type: .tv, params: [:])
        case .onTheAir: return FeedSpec(path: "tv/on_the_air", type: .tv, params: [:])
        case .nowPlaying: return FeedSpec(path: "movie/now_playing", type: .movie, params: [:])
        case .upcoming: return FeedSpec(path: "movie/upcoming", type: .movie, params: [:])
        case .topMovies: return FeedSpec(path: "movie/top_rated", type: .movie, params: [:])
        case .topTelevision: return FeedSpec(path: "tv/top_rated", type: .tv, params: [:])
        case .animation: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_genres": "16", "sort_by": "popularity.desc"])
        case .chinese: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_original_language": "zh", "without_genres": "10764,10767,16", "sort_by": "popularity.desc"])
        case .korean: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_original_language": "ko", "sort_by": "popularity.desc"])
        case .variety: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_genres": "10764|10767", "with_original_language": "zh", "sort_by": "popularity.desc"])
        case .family: return FeedSpec(path: "discover/movie", type: .movie, params: ["with_genres": "10751", "sort_by": "popularity.desc"])
        case .kids: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_genres": "10762", "sort_by": "popularity.desc"])
        case .netflix: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_networks": "213", "sort_by": "popularity.desc"])
        case .disney: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_networks": "2739", "sort_by": "popularity.desc"])
        case .appleTV: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_networks": "2552", "sort_by": "popularity.desc"])
        case .hbo: return FeedSpec(path: "discover/tv", type: .tv, params: ["with_networks": "49", "sort_by": "popularity.desc"])
        case .warner: return FeedSpec(path: "discover/movie", type: .movie, params: ["with_companies": "174", "sort_by": "popularity.desc"])
        case .universal: return FeedSpec(path: "discover/movie", type: .movie, params: ["with_companies": "33", "sort_by": "popularity.desc"])
        case .paramount: return FeedSpec(path: "discover/movie", type: .movie, params: ["with_companies": "4", "sort_by": "popularity.desc"])
        case .sony: return FeedSpec(path: "discover/movie", type: .movie, params: ["with_companies": "34", "sort_by": "popularity.desc"])
        case .featured: return nil
        }
    }

    static func catalogItems(_ results: [JSONValue], fallbackType: TMDBMatch.MediaType? = nil) -> [TMDBCatalog.Item] {
        var seen = Set<String>()
        var items: [TMDBCatalog.Item] = []
        for entry in results {
            let typeText = entry.text("media_type")
            guard let mediaType = typeText.flatMap(TMDBMatch.MediaType.init(rawValue:)) ?? fallbackType else { continue }
            guard let id = entry.integer("id"), id > 0, entry.bool("adult") != true else { continue }
            let tv = mediaType == .tv
            let rawName = trimmed(tv ? entry.field("name") : entry.field("title"), 200)
            guard !rawName.isEmpty else { continue }
            let key = "\(mediaType.rawValue):\(id)"
            guard seen.insert(key).inserted else { continue }
            let date = dateText(tv ? entry.field("first_air_date") : entry.field("release_date"))
            let votes = entry.integer("vote_count").flatMap { $0 >= 0 ? $0 : nil }
            let rating = (votes ?? 0) > 0 ? entry.double("vote_average") : nil
            items.append(TMDBCatalog.Item(
                id: id, mediaType: mediaType, name: rawName,
                originalName: trimmed(tv ? entry.field("original_name") : entry.field("original_title"), 200),
                year: year(date), overview: trimmed(entry.field("overview"), 2000),
                poster: image(entry.text("poster_path"), "w500"), backdrop: image(entry.text("backdrop_path"), "w1280"),
                rating: rating, genreIDs: entry.list("genre_ids").compactMap(\.intValue), date: date, ratings: nil, votes: votes))
        }
        return items
    }

    static func catalogPage(_ client: TMDBDirectClient, feed: TMDBCatalog.Feed, page: Int, language: String) async throws -> TMDBCatalog.Page? {
        guard let spec = feedSpec(feed) else { return nil }
        guard let body = try await client.get(spec.path, query: spec.params.merging([
            "language": language, "page": String(page), "include_adult": "false",
        ]) { _, new in new }) else { return nil }
        let items = catalogItems(body.list("results"), fallbackType: spec.type)
        let total = body.integer("total_pages") ?? page
        return TMDBCatalog.Page(items: items, page: page, totalPages: min(500, max(page, total)))
    }

    static func collections(_ client: TMDBDirectClient, language: String) async throws -> TMDBCatalog.Collections {
        let brands: [(String, String, TMDBCatalog.Feed)] = [
            ("network", "213", .netflix), ("network", "2739", .disney), ("network", "2552", .appleTV), ("network", "49", .hbo),
            ("company", "174", .warner), ("company", "33", .universal), ("company", "4", .paramount), ("company", "34", .sony),
        ]
        let brandResults = await mapLimited(brands, limit: 4) { brand -> TMDBCatalog.Brand? in
            guard let value = try await client.get("\(brand.0)/\(brand.1)") else { return nil }
            return TMDBCatalog.Brand(feed: brand.2, name: value.text("name") ?? "", logo: image(value.text("logo_path"), "w500"))
        }
        let peopleValue = try await client.get("person/popular", query: ["language": language, "page": "1"])
        let people = (peopleValue?.list("results") ?? []).filter { person in
            guard person.bool("adult") != true, !(person.text("profile_path") ?? "").isEmpty,
                  let id = person.integer("id"), id > 0 else { return false }
            return true
        }.prefix(16).compactMap { person -> TMDBCatalog.Person? in
            guard let id = person.integer("id") else { return nil }
            let works = catalogItems(person.list("known_for"))
            guard !works.isEmpty else { return nil }
            return TMDBCatalog.Person(id: id, name: person.text("name") ?? "", profile: image(person.text("profile_path"), "w185"), works: works)
        }
        var networks: [TMDBCatalog.Brand] = []
        var companies: [TMDBCatalog.Brand] = []
        for result in brandResults {
            guard case .success(let brand?) = result else { continue }
            if networkFeeds.contains(brand.feed) { networks.append(brand) } else { companies.append(brand) }
        }
        return TMDBCatalog.Collections(people: people, networks: networks, companies: companies)
    }

    private static let networkFeeds: Set<TMDBCatalog.Feed> = [.netflix, .disney, .appleTV, .hbo]

    // MARK: Catalog search

    struct DiscoverQuery {
        var kind: TMDBCatalog.SearchKind
        var params: [String: String]
        var genreIDs: [Int]
        var anyGenre: Bool
        var fromDate: String?
        var toDate: String?
        var originalLanguage: String?
        var rating: Double?
        var votes: Int?
        var originCountry: String?
        var companyIDs: [Int]
        var networkIDs: [Int]
        var keywordIDs: [Int]
        var minRuntime: Int?
        var maxRuntime: Int?
        var sortProperty: String
        var sortAscending: Bool
        var needsDetails: Bool
    }

    static func discoverQuery(_ filter: TMDBCatalog.Filter) throws -> DiscoverQuery {
        guard filter.kind == .movie || filter.kind == .tv else { throw failure("kind") }
        let tv = filter.kind == .tv
        let languages: Set<String> = ["zh", "en", "ja", "ko", "fr", "de", "es", "it", "hi", "th"]
        let regions: Set<String> = ["CN", "HK", "TW", "US", "GB", "JP", "KR", "FR", "DE", "IN", "TH"]
        let sorts: Set<String> = ["popularity.desc", "popularity.asc", "vote_average.desc", "vote_average.asc", "date.desc", "date.asc", "revenue.desc", "vote_count.desc"]
        guard sorts.contains(filter.sort), !(tv && filter.sort == "revenue.desc") else { throw failure("sort") }
        let genreIDs = filter.genres.sorted()
        let anyGenre = !filter.matchAllGenres
        var params: [String: String] = [:]
        if !genreIDs.isEmpty { params["with_genres"] = genreIDs.map(String.init).joined(separator: anyGenre ? "|" : ",") }
        if !filter.originalLanguage.isEmpty {
            guard languages.contains(filter.originalLanguage) else { throw failure("originalLanguage") }
            params["with_original_language"] = filter.originalLanguage
        }
        if !filter.region.isEmpty {
            guard regions.contains(filter.region) else { throw failure("region") }
            params["with_origin_country"] = filter.region
        }
        if filter.rating > 0 { params["vote_average.gte"] = String(filter.rating) }
        if filter.votes > 0 { params["vote_count.gte"] = String(filter.votes) }
        func number(_ text: String, _ range: ClosedRange<Int>, _ code: String) throws -> Int? {
            guard !text.isEmpty else { return nil }
            guard let value = Int(text), range.contains(value) else { throw failure(code) }
            return value
        }
        let minRuntime = try number(filter.minRuntime, 0...600, "minRuntime")
        let maxRuntime = try number(filter.maxRuntime, 0...600, "maxRuntime")
        if let minRuntime, let maxRuntime, minRuntime > maxRuntime { throw failure("runtime") }
        if let minRuntime { params["with_runtime.gte"] = String(minRuntime) }
        if let maxRuntime { params["with_runtime.lte"] = String(maxRuntime) }
        func ids(_ raw: String, _ code: String) throws -> [Int] {
            guard !raw.isEmpty else { return [] }
            let values = raw.split(separator: ",").map(String.init)
            guard values.count <= 8 else { throw failure(code) }
            var found: [Int] = []
            for value in values {
                guard value.allSatisfy(\.isNumber), let number = Int(value), (1...999_999_999).contains(number) else { throw failure(code) }
                if !found.contains(number) { found.append(number) }
            }
            return found
        }
        let companyIDs = try ids(filter.company, "company")
        if !companyIDs.isEmpty { params[tv ? "with_networks" : "with_companies"] = companyIDs.map(String.init).joined(separator: ",") }
        let keywordIDs = filter.keywords.map(\.id)
        guard keywordIDs.count <= 8, keywordIDs.allSatisfy({ (1...999_999_999).contains($0) }) else { throw failure("keywords") }
        if !keywordIDs.isEmpty { params["with_keywords"] = keywordIDs.map(String.init).joined(separator: ",") }
        let from = try number(filter.from, 1870...2100, "from")
        let to = try number(filter.to, 1870...2100, "to")
        if let from, let to, from > to { throw failure("years") }
        let fromDate = from.map { String(format: "%04d-01-01", $0) }
        let toDate = to.map { String(format: "%04d-12-31", $0) }
        let datePrefix = tv ? "first_air_date" : "primary_release_date"
        if let fromDate { params["\(datePrefix).gte"] = fromDate }
        if let toDate { params["\(datePrefix).lte"] = toDate }
        let sortParts = filter.sort.split(separator: ".").map(String.init)
        let sortDirection = sortParts.count > 1 ? sortParts[1] : "desc"
        let sortKey = sortParts.first ?? "popularity"
        let mappedSortKey = sortKey == "date" ? (tv ? "first_air_date" : "primary_release_date") : sortKey
        params["sort_by"] = "\(mappedSortKey).\(sortDirection)"
        let sortProperty = mappedSortKey == "primary_release_date" ? "release_date" : mappedSortKey
        let needsDetails = !filter.region.isEmpty || !companyIDs.isEmpty || !keywordIDs.isEmpty
            || minRuntime != nil || maxRuntime != nil || sortKey == "revenue"
        return DiscoverQuery(kind: filter.kind, params: params, genreIDs: genreIDs, anyGenre: anyGenre, fromDate: fromDate, toDate: toDate,
                             originalLanguage: nonEmpty(filter.originalLanguage), rating: filter.rating > 0 ? Double(filter.rating) : nil,
                             votes: filter.votes > 0 ? filter.votes : nil, originCountry: nonEmpty(filter.region), companyIDs: companyIDs,
                             networkIDs: tv ? companyIDs : [], keywordIDs: keywordIDs, minRuntime: minRuntime, maxRuntime: maxRuntime,
                             sortProperty: sortProperty, sortAscending: sortDirection == "asc", needsDetails: needsDetails)
    }

    static func catalogSearch(_ client: TMDBDirectClient, query: String, kind: TMDBCatalog.SearchKind, page: Int,
                              feed: TMDBCatalog.SearchFeed, filter: TMDBCatalog.Filter?, personID: Int?, keywords: Bool,
                              language: String) async throws -> TMDBCatalog.SearchPage {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let personID {
            let body = try await client.get("person/\(personID)/combined_credits", query: ["language": language])
            var credits = (body?.list("cast") ?? []) + (body?.list("crew") ?? [])
            credits = credits.enumerated().sorted { first, second in
                let left = first.element.double("popularity") ?? 0, right = second.element.double("popularity") ?? 0
                return left != right ? left > right : first.offset < second.offset
            }.map(\.element)
            return TMDBCatalog.SearchPage(items: Array(catalogItems(credits).prefix(200)), people: [], keywords: [], page: 1, totalPages: 1)
        }
        if keywords {
            guard !trimmedQuery.isEmpty else { throw failure("q") }
            let body = try await client.get("search/keyword", query: ["query": trimmedQuery, "page": "1"])
            let values: [TMDBCatalog.Keyword] = (body?.list("results") ?? []).compactMap { item in
                guard let id = item.integer("id"), id > 0, let name = item.text("name"), !name.isEmpty else { return nil }
                return TMDBCatalog.Keyword(id: id, name: String(name.prefix(100)))
            }
            return TMDBCatalog.SearchPage(items: [], people: [], keywords: Array(values.prefix(20)), page: 1, totalPages: 1)
        }
        if let filter {
            let discover = try discoverQuery(filter)
            if !trimmedQuery.isEmpty {
                return try await searchWithFilter(client, query: trimmedQuery, discover: discover, page: page, language: language)
            }
            let body = try await client.get("discover/\(discover.kind.rawValue)", query: discover.params.merging([
                "language": language, "page": String(page), "include_adult": "false",
            ]) { _, new in new })
            let items = catalogItems(body?.list("results") ?? [], fallbackType: discover.kind.mediaType)
            let total = body?.integer("total_pages") ?? page
            return TMDBCatalog.SearchPage(items: items, people: [], keywords: [], page: page, totalPages: min(500, max(page, total)))
        }
        if !trimmedQuery.isEmpty {
            let body = try await client.get("search/\(kind.rawValue)", query: [
                "query": trimmedQuery, "language": language, "page": String(page), "include_adult": "false",
            ])
            let results = body?.list("results") ?? []
            let items = kind == .person ? [] : catalogItems(results, fallbackType: kind.mediaType)
            let people = kind == .person ? searchPeople(results) : []
            let total = body?.integer("total_pages") ?? page
            return TMDBCatalog.SearchPage(items: items, people: people, keywords: [], page: page, totalPages: min(500, max(page, total)))
        }
        let path = feed == .popular ? "\(kind.rawValue)/popular" : "trending/\(kind.rawValue)/\(feed.rawValue)"
        let body = try await client.get(path, query: ["language": language, "page": String(page), "include_adult": "false"])
        let results = body?.list("results") ?? []
        let items = kind == .person ? [] : catalogItems(results, fallbackType: kind.mediaType)
        let people = kind == .person ? searchPeople(results) : []
        let total = body?.integer("total_pages") ?? page
        return TMDBCatalog.SearchPage(items: items, people: people, keywords: [], page: page, totalPages: min(500, max(page, total)))
    }

    private static func searchWithFilter(_ client: TMDBDirectClient, query: String, discover: DiscoverQuery, page: Int,
                                         language: String) async throws -> TMDBCatalog.SearchPage {
        let body = try await client.get("search/\(discover.kind.rawValue)", query: [
            "query": query, "language": language, "page": String(page), "include_adult": "false",
        ])
        let kind = discover.kind
        let tv = kind == .tv
        let dateField = tv ? "first_air_date" : "release_date"
        var results = (body?.list("results") ?? []).filter { item in
            if item.bool("adult") == true { return false }
            let date = item.text(dateField) ?? ""
            if !discover.genreIDs.isEmpty {
                let ids = Set(item.list("genre_ids").compactMap(\.intValue))
                if discover.anyGenre {
                    guard discover.genreIDs.contains(where: ids.contains) else { return false }
                } else {
                    guard discover.genreIDs.allSatisfy(ids.contains) else { return false }
                }
            }
            if let language = discover.originalLanguage, item.text("original_language") != language { return false }
            if let lower = discover.fromDate, date < lower { return false }
            if let upper = discover.toDate, date.isEmpty || date > upper { return false }
            if let rating = discover.rating, (item.double("vote_average") ?? 0) < rating { return false }
            if let votes = discover.votes, (item.integer("vote_count") ?? 0) < votes { return false }
            return true
        }
        if discover.needsDetails {
            let details = await mapLimited(results, limit: 4) { item -> JSONValue? in
                guard let id = item.integer("id") else { return nil }
                var params = ["language": language]
                if !discover.keywordIDs.isEmpty { params["append_to_response"] = "keywords" }
                return try await client.get("\(kind.rawValue)/\(id)", query: params)
            }
            var merged: [JSONValue] = []
            for (index, result) in results.enumerated() {
                guard case .success(let value) = details[index], let value else { continue }
                var object = value.objectValue
                for (key, field) in result.objectValue where object[key] == nil { object[key] = field }
                object["genre_ids"] = result.field("genre_ids")
                merged.append(.object(object))
            }
            results = merged.filter { item in
                let countries: [String] = item.field("origin_country") != nil
                    ? item.list("origin_country").compactMap(\.stringValue)
                    : item.list("production_countries").compactMap { $0.text("iso_3166_1") }
                if let origin = discover.originCountry, !countries.contains(origin) { return false }
                if !discover.companyIDs.isEmpty {
                    let ids = Set(item.list("production_companies").compactMap { $0.integer("id") })
                    guard discover.companyIDs.allSatisfy(ids.contains) else { return false }
                }
                if !discover.networkIDs.isEmpty {
                    let ids = Set(item.list("networks").compactMap { $0.integer("id") })
                    guard discover.networkIDs.allSatisfy(ids.contains) else { return false }
                }
                if !discover.keywordIDs.isEmpty {
                    let values = item.field("keywords")?.list("keywords") ?? item.field("keywords")?.list("results") ?? []
                    let ids = Set(values.compactMap { $0.integer("id") })
                    guard discover.keywordIDs.allSatisfy(ids.contains) else { return false }
                }
                let runtime = item.double("runtime") ?? item.list("episode_run_time").first?.numberValue
                if let minRuntime = discover.minRuntime, (runtime ?? -1) < Double(minRuntime) { return false }
                if let maxRuntime = discover.maxRuntime, (runtime ?? .infinity) > Double(maxRuntime) { return false }
                return true
            }
        }
        let sortProperty = discover.sortProperty
        let indexed = results.enumerated().sorted { first, second in
            let left = sortValue(first.element, sortProperty), right = sortValue(second.element, sortProperty)
            let ascending = discover.sortAscending
            if left != right { return ascending ? left < right : left > right }
            return first.offset < second.offset
        }.map(\.element)
        let items = catalogItems(indexed, fallbackType: kind.mediaType)
        let total = body?.integer("total_pages") ?? page
        return TMDBCatalog.SearchPage(items: items, people: [], keywords: [], page: page, totalPages: min(500, max(page, total)))
    }

    private static func sortValue(_ item: JSONValue, _ property: String) -> Double {
        if property == "first_air_date" || property == "release_date" {
            return dateNumber(item.text(property))
        }
        return item.double(property) ?? 0
    }

    private static func dateNumber(_ value: String?) -> Double {
        guard let value, value.count >= 10 else { return 0 }
        let parts = value.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return 0 }
        return Double(year * 10000 + month * 100 + day)
    }

    private static func searchPeople(_ results: [JSONValue]) -> [TMDBCatalog.SearchPerson] {
        var seen = Set<Int>()
        return results.compactMap { person in
            guard person.bool("adult") != true, let id = person.integer("id"), id > 0,
                  let rawName = person.text("name"), !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted else { return nil }
            let works = catalogItems(person.list("known_for"))
            let department = person.text("known_for_department").map { String($0.prefix(80)) }
            return TMDBCatalog.SearchPerson(id: id, name: String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)),
                                            profile: image(person.text("profile_path"), "w185"), department: department, works: works)
        }
    }

    static func personProfile(_ client: TMDBDirectClient, id: Int, language: String) async throws -> TMDBCatalog.PersonProfile {
        let value = try await client.get("person/\(id)", query: ["language": language, "append_to_response": "combined_credits,external_ids,translations"])
        guard let value, value.bool("adult") != true else { throw failure("person") }
        let translations = value.list("translations")
        let lang = language.split(separator: "-").first.map(String.init) ?? language
        let biography = nonEmpty(trimmed(value.field("biography"), 12000))
            ?? nonEmpty(trimmed(translations.first { $0.text("iso_639_1") == lang }?.field("data")?.field("biography"), 12000))
            ?? trimmed(translations.first { $0.text("iso_639_1") == "en" }?.field("data")?.field("biography"), 12000)
        let instagram = trimmed(value.field("external_ids")?.text("instagram_id"), 30)
        let validInstagram = !instagram.isEmpty && instagram.count <= 30 && instagram.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".")
        }
        let works = personWorks(value.field("combined_credits"))
        return TMDBCatalog.PersonProfile(id: id, name: trimmed(value.field("name"), 200), profile: image(value.text("profile_path"), "w500"),
                                         biography: biography, birthday: isoDate(value.text("birthday")),
                                         birthplace: trimmed(value.field("place_of_birth"), 200),
                                         department: trimmed(value.field("known_for_department"), 80),
                                         instagram: validInstagram ? instagram : nil, works: works)
    }

    private static func personWorks(_ credits: JSONValue?) -> [TMDBCatalog.PersonWork] {
        guard let credits else { return [] }
        struct Group {
            var item: TMDBCatalog.Item
            var date: String?
            var roles: [String]
            var departments: [String]
        }
        var order: [String] = []
        var grouped: [String: Group] = [:]
        let entries: [(JSONValue, Bool)] = credits.list("cast").map { ($0, true) } + credits.list("crew").map { ($0, false) }
        for (entry, acting) in entries {
            guard let item = catalogItems([entry]).first else { continue }
            let key = item.key
            let contribution = acting ? "Acting" : (nonEmpty(trimmed(entry.field("department"), 80)) ?? "Production")
            let rawRole = nonEmpty(trimmed(entry.field("character"), 160)) ?? trimmed(entry.field("job"), 160)
            let workDate = isoDate(entry.text(item.mediaType == .tv ? "first_air_date" : "release_date"))
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = Group(item: item, date: workDate, roles: [], departments: [])
            }
            if !rawRole.isEmpty, !(grouped[key]?.roles.contains(rawRole) ?? true) { grouped[key]?.roles.append(rawRole) }
            if !(grouped[key]?.departments.contains(contribution) ?? true) { grouped[key]?.departments.append(contribution) }
        }
        return order.compactMap { grouped[$0] }.sorted { first, second in
            let left = first.date ?? "", right = second.date ?? ""
            if left != right { return left > right }
            return first.item.name.localizedCompare(second.item.name) == .orderedAscending
        }.map { TMDBCatalog.PersonWork(item: $0.item, date: $0.date, roles: $0.roles, departments: $0.departments) }
    }

    // MARK: TV calendar

    static func tvCalendar(_ client: TMDBDirectClient, region: TMDBCalendar.Region, language: String,
                           now: Date = Date()) async throws -> TMDBCalendar.Week {
        let dates = calendarDates(now)
        let lists = calendarLists(region: region, language: language)
        struct Query: Sendable {
            let index: Int
            let list: Int
            let date: String
            let extra: [String: String]
        }
        let queries = dates.enumerated().flatMap { index, date in
            lists.enumerated().map { list, extra in Query(index: index, list: list, date: date, extra: extra) }
        }
        let outcomes = await mapLimited(queries, limit: 4) { query -> JSONValue? in
            var params = query.extra
            params["air_date.gte"] = query.date
            params["air_date.lte"] = query.date
            params["timezone"] = "Asia/Shanghai"
            params["language"] = language
            params["sort_by"] = "popularity.desc"
            params["include_adult"] = "false"
            params["page"] = "1"
            return try await client.get("discover/tv", query: params)
        }
        var failures: [Error] = []
        for outcome in outcomes {
            if case .failure(let error) = outcome { failures.append(error) }
        }
        if failures.count > 2 { throw failures[0] }
        struct Show: Sendable {
            let index: Int
            let list: Int
            let id: Int
            let popularity: Double
            let value: JSONValue
        }
        var shows: [Show] = []
        for (offset, query) in queries.enumerated() {
            guard case .success(let body) = outcomes[offset], let body else { continue }
            for show in body.list("results") {
                guard let id = show.integer("id"), id > 0, let poster = show.text("poster_path"), !poster.isEmpty,
                      !trimmed(show.field("name"), 200).isEmpty, show.bool("adult") != true else { continue }
                shows.append(Show(index: query.index, list: query.list, id: id, popularity: show.double("popularity") ?? 0, value: show))
            }
        }
        var seen = Set<String>()
        let unique = shows.filter { seen.insert("\($0.index):\($0.id)").inserted }
        let sorted = unique.enumerated().sorted { first, second in
            if first.element.list != second.element.list { return first.element.list < second.element.list }
            if first.element.popularity != second.element.popularity { return first.element.popularity > second.element.popularity }
            return first.offset < second.offset
        }.map(\.element)
        let days: [TMDBCalendar.Day] = dates.enumerated().map { index, date in
            let items: [TMDBCalendar.Item] = sorted.filter { $0.index == index }.map { show in
                let value = show.value
                let title = trimmed(value.field("name"), 200)
                let original = trimmed(value.field("original_name"), 200)
                let votes = value.integer("vote_count") ?? 0
                let average = value.double("vote_average") ?? 0
                let rating: Double? = votes > 0 && average > 0 ? (average * 10).rounded() / 10 : nil
                let cleanOverview: String? = {
                    let text = trimmed(value.field("overview"), 200).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return text.count > 120 ? String(text.prefix(119)).trimmingCharacters(in: .whitespaces) + "…" : text
                }()
                return TMDBCalendar.Item(title: title, originalTitle: original.isEmpty ? title : original,
                                         cover: image(value.text("poster_path"), "w342"), airsAt: nil, episode: nil, season: nil,
                                         rating: rating, network: nil, overview: cleanOverview, bangumi: nil,
                                         tmdb: TMDBCalendar.Work(type: .tv, id: show.id, season: nil), links: [])
            }
            return TMDBCalendar.Day(date: date, weekday: index + 1, items: items)
        }
        return TMDBCalendar.Week(kind: .tv, source: "tmdb", fallback: false, stale: false, timeZone: "Asia/Shanghai", days: days,
                                 attribution: [TMDBCalendar.Credit(name: "TMDB", url: URL(string: "https://www.themoviedb.org")!)])
    }

    static func calendarDates(_ now: Date) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let weekday = calendar.component(.weekday, from: now)
        let offset = (weekday + 5) % 7
        let today = calendar.startOfDay(for: now)
        return (0..<7).map { index in
            let date = calendar.date(byAdding: .day, value: index - offset, to: today) ?? today
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
    }

    static func calendarLists(region: TMDBCalendar.Region, language: String) -> [[String: String]] {
        func genres(_ reality: Bool) -> String { reality ? "16,10763,10766,10767" : "16,10763,10764,10766,10767" }
        let chinese = ["with_original_language": "zh", "without_genres": genres(true)]
        let abroad = ["with_origin_country": "US|GB|KR|JP|TW|HK|TH", "without_genres": genres(false)]
        switch region {
        case .all: return language.hasPrefix("zh") ? [chinese, abroad] : [abroad, chinese]
        case .cn: return [["with_origin_country": "CN", "without_genres": genres(true)]]
        case .hktw: return [["with_origin_country": "HK|TW", "without_genres": genres(true)]]
        case .us: return [["with_origin_country": "US", "without_genres": genres(false)]]
        case .jp: return [["with_origin_country": "JP", "without_genres": genres(false)]]
        case .kr: return [["with_origin_country": "KR", "without_genres": genres(true)]]
        case .gb: return [["with_origin_country": "GB", "without_genres": genres(false)]]
        }
    }

    // MARK: Douban title mapping

    static func doubanMatches(_ client: TMDBDirectClient, items: [DoubanCatalog.Item]) async throws -> DoubanCatalog.TMDBMatches {
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }.prefix(DoubanCatalog.matchesPerRequest)
        let outcomes = await mapLimited(Array(unique), limit: 4) { item -> (String, TMDBMatch.SearchResult?) in
            let body = try await client.get("search/multi", query: [
                "query": DoubanCatalog.searchTitle(item), "language": "zh-CN", "page": "1", "include_adult": "false",
            ])
            return (item.id, DoubanCatalog.match(item, in: searchResults(body)))
        }
        var matches: [String: TMDBMatch.SearchResult?] = [:]
        for outcome in outcomes {
            guard case .success(let pair) = outcome else {
                if case .failure(let error) = outcome, TMDBDirectRuntime.isCancellation(error) { throw error }
                throw failure("douban")
            }
            matches.updateValue(pair.1, forKey: pair.0)
        }
        return DoubanCatalog.TMDBMatches(matches: matches, pending: [])
    }
}

private extension TMDBCatalog.SearchKind {
    var mediaType: TMDBMatch.MediaType? {
        switch self {
        case .movie: .movie
        case .tv: .tv
        case .person: nil
        }
    }
}
