import Foundation

/// Tencent Video's public episode comments, split into 30-second segments by the site.
struct TencentDanmaku: Sendable {
    let http: DanmakuHTTP
    private static let endpoint = URL(string: "https://dm.video.qq.com/barrage/")!
    private static let referer = "https://v.qq.com/"

    func comments(page: URL) async throws -> [CatalogDanmakuComment] {
        guard let episode = OfficialVideoPage.validated(page.absoluteString), episode.host() == "v.qq.com" else {
            throw TVError.invalidConfiguration
        }
        let videoID = episode.deletingPathExtension().lastPathComponent
        let index = try await http.json(Self.endpoint.appending(path: "base/" + videoID), referer: Self.referer, timeout: 8)
        guard let entries = index["segment_index"] as? [String: [String: Any]] else { throw TVError.invalidConfiguration }
        let segments = entries.compactMap { key, entry -> (start: Int, name: String)? in
            guard let start = Int(key), let name = entry["segment_name"] as? String,
                  name.range(of: #"^t/v[0-9]+/[0-9]+/[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            return (start, name)
        }.sorted { $0.start < $1.start }
        guard entries.isEmpty || !segments.isEmpty else { throw TVError.invalidConfiguration }

        return try await withThrowingTaskGroup(of: [CatalogDanmakuComment].self) { group in
            // Limit both concurrent requests and the longest episode we can fetch.
            var remaining = segments.prefix(360).makeIterator()
            for _ in 0..<6 {
                guard let segment = remaining.next() else { break }
                group.addTask { try await self.comments(videoID: videoID, segment: segment.name) }
            }
            var comments = Set<CatalogDanmakuComment>()
            for try await batch in group {
                try Task.checkCancellation()
                comments.formUnion(batch)
                if let segment = remaining.next() {
                    group.addTask { try await self.comments(videoID: videoID, segment: segment.name) }
                }
            }
            return CatalogDanmakuParser.spread(Array(comments))
        }
    }

    private func comments(videoID: String, segment: String) async throws -> [CatalogDanmakuComment] {
        let url = Self.endpoint.appending(path: "segment/" + videoID + "/" + segment)
        let answer = try await http.json(url, referer: Self.referer, timeout: 8)
        guard let rows = answer["barrage_list"] as? [[String: Any]] else { throw TVError.invalidConfiguration }
        return rows.compactMap { row in
            let milliseconds = (row["time_offset"] as? String).flatMap(Double.init) ?? (row["time_offset"] as? NSNumber)?.doubleValue
            guard let milliseconds, let text = row["content"] as? String else { return nil }
            let color: UInt32
            if let style = row["content_style"] as? String, !style.isEmpty,
               let fields = try? JSONSerialization.jsonObject(with: Data(style.utf8)) as? [String: Any],
               let hex = fields["color"] as? String {
                color = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xffffff
            } else {
                color = 0xffffff
            }
            return CatalogDanmakuComment(time: milliseconds / 1000, mode: CatalogDanmakuComment.Mode.scroll.rawValue, color: color, text: text)
        }
    }
}
