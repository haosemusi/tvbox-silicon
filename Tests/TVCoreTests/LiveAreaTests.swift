import Foundation
import Testing
@testable import TVCore

struct LiveAreaTests {
    @Test func huyaGamesKeepTheirIDsAndDirectoryOrder() throws {
        let reply = try JSONDecoder().decode([String: JSONValue].self, from: Data("""
            {"data":[{"gid":1.0,"gameFullName":"英雄联盟"},{"gid":"862","gameFullName":"CS2"},
                     {"gid":1,"gameFullName":"Duplicate"},{"gid":0,"gameFullName":"Invalid"}]}
            """.utf8))
        let games = HuyaLiveAreas.games(reply)
        #expect(games.map(\.id) == ["1", "862"])
        #expect(games.map(\.name) == ["英雄联盟", "CS2"])
    }

    @Test func pluginCategoriesKeepTheirGroupsAndRoomRequestIDs() throws {
        let reply = try JSONDecoder().decode(JSONValue.self, from: Data("""
            {"categories":[
                {"id":1,"title":"网游","subList":[{"id":"all","title":"全部"},{"id":10,"title":"英雄联盟"}]},
                {"id":2,"name":"单机","children":[{"id":"all","name":"全部"},{"id":10,"title":"主机游戏","parentId":22}]},
                {"id":"events","title":"赛事"}
            ]}
            """.utf8))
        let groups = LivePluginCatalog.categoryGroups(reply)
        #expect(groups.map(\.name) == ["网游", "单机", "赛事"])
        #expect(groups.map { $0.areas.map(\.name) } == [["全部", "英雄联盟"], ["全部", "主机游戏"], ["赛事"]])
        #expect(groups.map { $0.areas.map(\.id) } == [["1\u{1F}all", "1\u{1F}10"], ["2\u{1F}all", "22\u{1F}10"], ["events"]])
    }

    @Test @MainActor func categoryFavoritesKeepTheirRoomRequestAndBelongToTheirPlatform() throws {
        let suite = "live-area-favorites." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let huya = try #require(LivePlatform(json: ["id": .string("huya"), "scheme": .string("huya-live"), "api": .string("/huya.js")]))
        let other = try #require(LivePlatform(json: ["id": .string("other"), "scheme": .string("other-live"), "api": .string("/other.js")]))
        let area = LiveArea(id: "1\u{1F}10", name: "英雄联盟")
        let favorite = FavoriteLiveArea(platform: huya, area: area)
        let otherFavorite = FavoriteLiveArea(platform: other, area: area)
        let favorites = Favorites(defaults: defaults)
        favorites.toggle(favorite)
        favorites.toggle(otherFavorite)

        let reopened = Favorites(defaults: defaults)
        #expect(reopened.liveAreas == [otherFavorite, favorite])
        #expect(reopened.kinds.isEmpty)
        #expect(reopened.liveChannels.isEmpty)
        #expect(reopened.liveAreaSyncValues[favorite.id]?.area == area)
        #expect(defaults.data(forKey: "favorites") == nil)

        let renamed = FavoriteLiveArea(platform: huya, area: LiveArea(id: area.id, name: "League of Legends"))
        #expect(reopened.contains(renamed))
        reopened.toggle(renamed)
        #expect(Favorites(defaults: defaults).liveAreas == [otherFavorite])
    }
}
