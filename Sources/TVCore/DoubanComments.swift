import Foundation

/// Public comments and reviews for a specific Douban film or TV subject.
public enum DoubanComments {
    public struct Subject: Hashable, Sendable {
        public let id: String
        public let mediaType: TMDBMatch.MediaType

        public init?(_ value: String?, mediaType: TMDBMatch.MediaType) {
            guard let value, let id = DoubanRating.subjectID(value) else { return nil }
            self.id = id
            self.mediaType = mediaType
        }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case short = "interests"
        case reviews
    }

    public struct Item: Identifiable, Sendable {
        public let id: String
        public let author: String?
        public let stars: Int?
        public let date: String?
        public let helpful: Int?
        public let title: String?
        public let text: String
    }

    public struct Page: Sendable {
        public let items: [Item]
        public let nextStart: Int?
    }

    public static func page(_ kind: Kind, for subject: Subject, start: Int = 0, session: URLSession = .shared) async throws -> Page {
        let count = 20
        let data = try await fetch("\(subject.mediaType.rawValue)/\(subject.id)/\(kind.rawValue)", query: [
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "order_by", value: "hot")
        ], session: session)
        let page = try JSONDecoder().decode(Response.self, from: data)
        guard page.start == nil || page.start == start, let entries = kind == .short ? page.interests : page.reviews else {
            throw TVError.invalidConfiguration
        }
        let next = start + entries.count
        let hasMore = !entries.isEmpty && (page.total.map { next < $0 } ?? (entries.count >= count))
        return Page(items: entries.compactMap(\.item), nextStart: hasMore ? next : nil)
    }

    public static func reviewText(_ id: String, session: URLSession = .shared) async throws -> String {
        guard DoubanRating.subjectID(id) == id else { throw TVError.invalidConfiguration }
        let data = try await fetch("review/\(id)", session: session)
        let review = try JSONDecoder().decode(Review.self, from: data)
        let text = HTMLText.plain(review.content)
        guard review.id == id, !text.isEmpty else { throw TVError.invalidConfiguration }
        return text
    }

    private static func fetch(_ path: String, query: [URLQueryItem] = [], session: URLSession) async throws -> Data {
        var parts = URLComponents(string: "https://m.douban.com/rexxar/api/v2/\(path)")!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!, timeoutInterval: 12)
        request.setValue(DoubanCatalog.referer, forHTTPHeaderField: "Referer")
        let (data, status) = try await DoubanRating.doubanData(request, session: session)
        try Task.checkCancellation()
        guard status == 200 else { throw TVError.http(status) }
        return data
    }

    private struct Response: Decodable {
        let start: Int?
        let total: Int?
        let interests: [Entry]?
        let reviews: [Entry]?
    }

    private struct Entry: Decodable {
        struct User: Decodable { let name: String? }
        struct Rating: Decodable { let star_count: Int? }
        let id: String?
        let user: User?
        let rating: Rating?
        let create_time: String?
        let vote_count: Int?
        let useful_count: Int?
        let title: String?
        let comment: String?
        let abstract: String?

        var item: Item? {
            guard let id, !id.isEmpty else { return nil }
            let text = HTMLText.plain(comment ?? abstract ?? "")
            let name = title.map(HTMLText.name)
            guard !text.isEmpty || name?.isEmpty == false else { return nil }
            let stars = rating?.star_count.flatMap { (1...5).contains($0) ? $0 : nil }
            return Item(id: id, author: user?.name.map(HTMLText.name), stars: stars,
                        date: create_time.map { String($0.prefix(10)) }, helpful: vote_count ?? useful_count,
                        title: name, text: text)
        }
    }

    private struct Review: Decodable {
        let id: String
        let content: String
    }
}
