import Foundation

/// A share page supplied by a catalog, separate from private file IDs and resolved media URLs.
public struct CloudShareLink: Identifiable, Equatable, Sendable {
    public let url: URL
    public let provider: String
    public var id: URL { url }

    private static let addresses = try! NSRegularExpression(pattern: #"https?://[^\s<>\"'()#$|,，。；、！）】]+"#, options: .caseInsensitive)

    /// Some catalogs put the share in the title ID, others in an episode's compound playback ID.
    public static func links(in videos: [Video]) -> [CloudShareLink] {
        var seen = Set<URL>()
        return videos.flatMap { video in
            ([video.id] + video.episodes.map(\.address)).flatMap { links(in: $0) }
        }.filter { seen.insert($0.url).inserted }
    }

    /// The first share link in one address, such as the video's own ID.
    public static func link(in address: String) -> CloudShareLink? { links(in: address).first }

    private static func links(in address: String) -> [CloudShareLink] {
        guard address.contains("://") else { return [] }
        return addresses.matches(in: address, range: NSRange(address.startIndex..., in: address)).compactMap { match in
            guard let range = Range(match.range, in: address), let url = URL(string: String(address[range])),
                  let provider = provider(for: url) else { return nil }
            return CloudShareLink(url: url, provider: provider)
        }
    }

    /// A title's own shares take precedence over any episode addresses on that drive. Otherwise a line
    /// must point to the same share throughout. A single-episode title can supply its share directly.
    public static func resourceLinks(in videos: [Video]) -> [CloudShareLink] {
        var seen = Set<URL>()
        var roots = videos.flatMap { links(in: $0.id) }.compactMap(\.root).filter { seen.insert($0.url).inserted }
        let explicit = Set(roots.map(\.provider))
        for video in videos {
            let lines = Dictionary(grouping: video.episodes, by: \.flag)
            var checked = Set<String>()
            for episode in video.episodes where checked.insert(episode.flag).inserted {
                guard let line = lines[episode.flag], let link = link(in: episode.address),
                      !explicit.contains(link.provider), let root = link.root, !seen.contains(root.url),
                      video.episodes.count == 1 || line.count > 1 || episode.address.contains("$$") || link.hasFileSelector,
                      line.dropFirst().allSatisfy({ Self.link(in: $0.address)?.root == root }) else { continue }
                roots.append(root)
                seen.insert(root.url)
            }
        }
        return roots
    }

    private var hasFileSelector: Bool {
        if url.path().split(separator: "/").count > 2 { return true }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            ["fid", "file_id", "fileid", "fsid", "path"].contains($0.name.lowercased())
        } == true
    }

    /// Keep the share identifier and access code, dropping file paths and playback parameters
    /// such as TelegramSource's per-episode Quark fid.
    private var root: CloudShareLink? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath = "/" + parts.percentEncodedPath.split(separator: "/").prefix(2).joined(separator: "/")
        let access = parts.queryItems?.filter {
            ["surl", "pwd", "password", "passcode", "code", "accesscode", "p"].contains($0.name.lowercased())
        } ?? []
        parts.queryItems = access.isEmpty ? nil : access
        guard let url = parts.url else { return nil }
        return CloudShareLink(url: url, provider: provider)
    }

    private static func provider(for url: URL) -> String? {
        guard let host = url.host()?.lowercased(), url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.path().split(separator: "/")
        guard path.count >= 2 else { return nil }
        let kind = path[0]
        if kind == "s" {
            switch host {
            case "pan.quark.cn": return L10n.text("Quark")
            case "drive.uc.cn": return "UC"
            case "pan.baidu.com": return L10n.text("Baidu Netdisk")
            case "www.alipan.com", "alipan.com", "www.aliyundrive.com", "aliyundrive.com": return L10n.text("Aliyun Drive")
            case "115.com", "www.115.com", "115cdn.com": return "115"
            case "123pan.com", "www.123pan.com", "www.123684.com", "www.123865.com": return L10n.text("123pan")
            case "pan.xunlei.com": return L10n.text("Xunlei Drive")
            default: return nil
            }
        }
        if host == "cloud.189.cn", kind == "t" { return L10n.text("Tianyi Cloud") }
        if host == "pan.baidu.com", path == ["share", "init"],
           URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "surl" && $0.value?.isEmpty == false }) == true {
            return L10n.text("Baidu Netdisk")
        }
        return nil
    }
}
