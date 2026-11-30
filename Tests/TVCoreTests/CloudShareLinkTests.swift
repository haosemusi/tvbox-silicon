import Foundation
import Testing
@testable import TVCore

@Test func catalogCloudShareLinksKeepAccessCodesAndDeduplicateAcrossLines() throws {
    let quark = "https://pan.quark.cn/s/example?pwd=1234"
    let baidu = "https://pan.baidu.com/share/init?surl=sample&pwd=abcd"
    let listVideo = Video(id: quark, name: "Series")
    let origin = try #require(URL(string: "https://example.com"))
    let detail = try #require(Video(json: [
        "vod_id": .string("series"),
        "vod_play_from": .string("Quark$$$Baidu"),
        "vod_play_url": .string("Episode 1$\(quark)$$file1#Episode 2$\(quark)$$file2$$$Episode 1$\(baidu)$$file3")
    ], origin: origin))

    #expect(CloudShareLink.links(in: [detail, listVideo]).map(\.url.absoluteString) == [quark, baidu])
}

@Test func catalogCloudShareLinksIgnorePlaybackAndLookalikeAddresses() {
    let addresses = [
        "https://pan.baidu.com/api/download?token=private",
        "https://pan.quark.cn.example.com/s/fake",
        "https://pan.quark.cn:8543/s/fake",
        "https://account@pan.quark.cn/s/fake",
        "https://127.0.0.1:5310/stream/video.m3u8",
        "https://pan.baidu.com/share/init?surl=",
        "cloudfiles://quark/private-file-id"
    ]
    let video = Video(id: "series", name: "Series", episodes: addresses.map { Episode(id: $0, name: "Episode", address: $0, flag: "Drive") })

    #expect(CloudShareLink.links(in: [video]).isEmpty)
}

@Test func videoLinkReadsTheResourceWithoutItsEpisodes() throws {
    let resource = "https://pan.quark.cn/s/resource?pwd=1234"
    let episode = "https://pan.quark.cn/s/episode"
    let video = Video(id: resource, name: "Series",
                      episodes: [Episode(id: "0-0", name: "Episode 1", address: episode, flag: "Quark")])

    #expect(CloudShareLink.link(in: video.id)?.url.absoluteString == resource)
    #expect(CloudShareLink.links(in: [video]).map(\.url.absoluteString) == [resource, episode])
}
