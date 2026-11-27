import Foundation

/// Huya's category directory. The existing subscription script accepts its game IDs for room lists.
enum HuyaLiveAreas {
    static func groups() async -> [LiveAreaGroup] {
        async let online = group("1", name: L10n.text("Online Games"))
        async let singlePlayer = group("2", name: L10n.text("Single-Player Games"))
        async let entertainment = group("8", name: L10n.text("Entertainment"))
        async let mobile = group("3", name: L10n.text("Mobile Games"))
        return await [online, singlePlayer, entertainment, mobile].compactMap { $0 }
    }

    private static func group(_ id: String, name: String) async -> LiveAreaGroup? {
        let url = LiveHTTP.url("https://live.cdn.huya.com/liveconfig/game/bussLive", [("bussType", id)])
        guard let reply = try? await LiveHTTP.json(url) else { return nil }
        let areas = games(reply)
        return areas.isEmpty ? nil : LiveAreaGroup(id: id, name: name, areas: areas)
    }

    static func games(_ reply: [String: JSONValue]) -> [LiveArea] {
        var seen = Set<String>()
        return (reply["data"]?.array ?? []).compactMap { game in
            guard let fields = game.object, let id = fields["gid"]?.string, Int(id).map({ $0 > 0 }) == true,
                  let name = fields["gameFullName"]?.string, !name.isEmpty, seen.insert(id).inserted else { return nil }
            return LiveArea(id: id, name: name)
        }
    }
}
