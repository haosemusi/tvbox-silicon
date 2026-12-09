import Foundation

public enum RecommendationSourceChoice {
    public static let defaultsKey = "recommendationSource"
    static let itemID = "source"

    public static func syncValues(defaults: UserDefaults = .standard) -> [String: String] {
        guard let source = defaults.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !source.isEmpty else { return [:] }
        return [itemID: source]
    }

    public static func adopt(_ items: [CloudSyncItem<String>], defaults: UserDefaults = .standard) {
        let source = items.first { $0.id == itemID }?.value
        guard let source, !source.isEmpty else {
            if defaults.object(forKey: defaultsKey) != nil { defaults.removeObject(forKey: defaultsKey) }
            return
        }
        if defaults.string(forKey: defaultsKey) != source { defaults.set(source, forKey: defaultsKey) }
    }
}
