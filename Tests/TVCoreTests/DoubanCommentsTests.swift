import Foundation
import Testing
@testable import TVCore

@Suite struct DoubanCommentsTests {
    @Test func readsShortCommentsAndReviewsFromTheMatchedSubject() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CommentProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let subject = try #require(DoubanComments.Subject("https://movie.douban.com/subject/123/", mediaType: .tv))

        let comments = try await DoubanComments.page(.short, for: subject, session: session)
        let comment = try #require(comments.items.first)
        #expect(comment.author == "豆友")
        #expect(comment.stars == 5)
        #expect(comment.date == "2015-09-19")
        #expect(comment.helpful == 8)
        #expect(comment.text == "一行\n二行")
        #expect(comments.nextStart == 2)
        let next = try await DoubanComments.page(.short, for: subject, start: 2, session: session)
        #expect(next.items.map(\.id) == ["102"])
        #expect(next.nextStart == nil)

        let reviews = try await DoubanComments.page(.reviews, for: subject, session: session)
        let review = try #require(reviews.items.first)
        #expect(review.title == "影评标题")
        #expect(review.helpful == 6)
        #expect(review.text == "影评摘要")
        #expect(try await DoubanComments.reviewText(review.id, session: session) == "第一段\n第二段")
    }

    @Test func rejectsUntrustedSubjectLinks() {
        #expect(DoubanComments.Subject("https://example.com/subject/123/", mediaType: .movie) == nil)
    }
}

private final class CommentProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let start = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "start" }?.value
        let body: String
        switch (url.host(), url.path(), start) {
        case ("m.douban.com", "/rexxar/api/v2/tv/123/interests", "0"):
            body = #"""
            {"start":0,"total":3,"interests":[{"id":"101","comment":"一行<br>二行","user":{"name":"豆友"},
              "create_time":"2015-09-19 19:00:00","rating":{"star_count":5},"vote_count":8}, {}]}
            """#
        case ("m.douban.com", "/rexxar/api/v2/tv/123/interests", "2"):
            body = #"{"start":2,"total":3,"interests":[{"id":"102","comment":"最后一条","rating":null}]}"#
        case ("m.douban.com", "/rexxar/api/v2/tv/123/reviews", "0"):
            body = #"{"start":0,"total":1,"reviews":[{"id":"201","title":"影评标题","abstract":"影评摘要","useful_count":6}]}"#
        case ("m.douban.com", "/rexxar/api/v2/review/201", nil):
            body = #"{"id":"201","content":"<p>第一段</p><p>第二段</p>"}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
