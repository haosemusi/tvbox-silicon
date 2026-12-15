import Foundation
import Testing
@testable import TVCore

@MainActor private final class RecommendationCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { true }
}

@Test @MainActor func recommendationSourceFollowsTheICloudChoice() {
    let cloud = RecommendationCloud()
    let phoneSuite = "recommendation.phone." + UUID().uuidString
    let macSuite = "recommendation.mac." + UUID().uuidString
    let phoneDefaults = UserDefaults(suiteName: phoneSuite)!
    let macDefaults = UserDefaults(suiteName: macSuite)!
    let phoneDirectory = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: UUID().uuidString)
    let macDirectory = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: UUID().uuidString)
    defer {
        phoneDefaults.removePersistentDomain(forName: phoneSuite)
        macDefaults.removePersistentDomain(forName: macSuite)
        try? FileManager.default.removeItem(at: phoneDirectory)
        try? FileManager.default.removeItem(at: macDirectory)
    }
    let phone = CloudSync(cloud: cloud, directory: phoneDirectory, defaults: phoneDefaults)
    let mac = CloudSync(cloud: cloud, directory: macDirectory, defaults: macDefaults)
    for (defaults, sync) in [(phoneDefaults, phone), (macDefaults, mac)] {
        sync.register("recommendationSource", current: { RecommendationSourceChoice.syncValues(defaults: defaults) },
                      apply: { RecommendationSourceChoice.adopt($0, defaults: defaults) })
    }

    phoneDefaults.set("source-b", forKey: RecommendationSourceChoice.defaultsKey)
    phone.flush()
    mac.flush()
    #expect(macDefaults.string(forKey: RecommendationSourceChoice.defaultsKey) == "source-b")

    macDefaults.removeObject(forKey: RecommendationSourceChoice.defaultsKey)
    mac.flush()
    phone.flush()
    #expect(phoneDefaults.string(forKey: RecommendationSourceChoice.defaultsKey) ?? "" == "")
}
