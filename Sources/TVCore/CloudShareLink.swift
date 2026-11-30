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
        var result: [CloudShareLink] = []
        for video in videos {
            for address in [video.id] + video.episodes.map(\.address) {
                guard address.range(of: "://") != nil else { continue }
                for match in addresses.matches(in: address, range: NSRange(address.startIndex..., in: address)) {
                    guard let range = Range(match.range, in: address), let url = URL(string: String(address[range])),
                          let provider = provider(for: url), seen.insert(url).inserted else { continue }
                    result.append(CloudShareLink(url: url, provider: provider))
                }
            }
        }
        return result
    }

    /// The first share link in one address, such as the video's own ID. Separate from `links(in:)`, which also reads
    /// every episode: a catalog can give each episode a share of its own, and one of those is not the resource.
    public static func link(in address: String) -> CloudShareLink? {
        guard address.range(of: "://") != nil else { return nil }
        for match in addresses.matches(in: address, range: NSRange(address.startIndex..., in: address)) {
            guard let range = Range(match.range, in: address), let url = URL(string: String(address[range])),
                  let provider = provider(for: url) else { continue }
            return CloudShareLink(url: url, provider: provider)
        }
        return nil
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
