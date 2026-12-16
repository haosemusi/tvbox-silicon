import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}

@Test @MainActor func batchPinKeepsExistingPinsAndSavesOnce() throws {
    let suite = "pins.batch." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let pins = PinnedSources(defaults: defaults)
    let a = source("a"), b = source("b"), c = source("c")
    pins.toggle(a, origin: origin)
    var changes = 0
    pins.onChange = { changes += 1 }
    pins.pin([c, a, b, c], origin: origin)
    pins.pin([b, c], origin: origin)
    #expect(changes == 1)
    #expect(pins.revision == 2)
    #expect(PinnedSources(defaults: defaults).arrange([b, c, a], origin: origin).map(\.key) == ["a", "c", "b"])
}

@Test @MainActor func hiddenSourcesPersistAndStayQualifiedBySubscription() throws {
    let suite = "hidden." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = source("a")
    let hidden = HiddenSources(defaults: defaults)
    #expect(!hidden.contains(site, origin: origin))
    hidden.toggle(site, origin: origin)
    #expect(hidden.contains(site, origin: origin))
    #expect(HiddenSources(defaults: defaults).contains(site, origin: origin))
    #expect(!hidden.contains(site, origin: URL(string: "https://other.example/a.json")!))
    hidden.toggle(site, origin: origin)
    #expect(!hidden.contains(site, origin: origin))
    hidden.insert(site, origin: origin)
    hidden.insert(site, origin: origin)
    #expect(hidden.contains(site, origin: origin))
}

@Test @MainActor func manySourcesHideAndShowInOneChange() throws {
    let suite = "hidden.many." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    var changes = 0
    hidden.onChange = { changes += 1 }
    let a = source("a"), b = source("b"), c = source("c")
    hidden.insert(a, origin: origin)
    hidden.setHidden([a, b, c], origin: origin, hidden: true)
    #expect([a, b, c].allSatisfy { hidden.contains($0, origin: origin) })
    #expect(hidden.savedKeys.count == 3)
    #expect(changes == 2)
    #expect(HiddenSources(defaults: defaults).contains(c, origin: origin))
    // Nothing to change: no save, no sync.
    let revision = hidden.revision
    hidden.setHidden([b, c], origin: origin, hidden: true)
    #expect(hidden.revision == revision && changes == 2)
    hidden.setHidden([a, c], origin: origin, hidden: false)
    #expect(!hidden.contains(a, origin: origin) && hidden.contains(b, origin: origin) && !hidden.contains(c, origin: origin))
    #expect(changes == 3)
    // Another subscription's copy of a source keeps its own state.
    let other = URL(string: "https://other.example/a.json")!
    hidden.setHidden([b], origin: other, hidden: false)
    #expect(hidden.contains(b, origin: origin))
}

/// `contains` reads a set kept beside the saved list, so a launch with thousands of hidden sources doesn't search the
/// list once per source (report 39eb8ea19c38). Synced and moved lists keep it in step.
@Test @MainActor func hiddenLookupFollowsSyncAndMoves() throws {
    let suite = "hidden.lookup." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let sites = (0..<3000).map { source("s\($0)") }
    hidden.setHidden(Array(sites.prefix(2900)), origin: origin, hidden: true)
    hidden.setHidden(Array(sites.prefix(10)), origin: origin, hidden: true)
    #expect(hidden.savedKeys.count == 2900)
    let visible = sites.filter { !hidden.contains($0, origin: origin) }
    #expect(visible.map(\.key) == sites.suffix(100).map(\.key))
    let synced = hidden.savedKeys
    hidden.setHidden(sites, origin: origin, hidden: false)
    #expect(!hidden.contains(sites[0], origin: origin))
    hidden.adopt(synced)
    #expect(hidden.contains(sites[0], origin: origin) && !hidden.contains(sites[2999], origin: origin))
    let moved = URL(string: "https://two.example/a.json")!
    hidden.moveOrigin(from: origin, to: moved)
    #expect(hidden.contains(sites[0], origin: moved) && !hidden.contains(sites[0], origin: origin))
    #expect(HiddenSources(defaults: defaults).contains(sites[1], origin: moved))
}

private struct Failure: Error {}

/// Sources like those of Yingxia's own subscription.
private let drama = Site(key: "builtin.drama", name: "Drama", type: 3, api: "https://example.com/drama.js", raw: ["yingxia": .object(["builtin": .bool(true)])])
private let builtIns = [Site(key: "builtin.bilibili", name: "Bilibili", type: 3, api: "https://example.com/bili.js", raw: ["yingxia": .object(["builtin": .bool(true)])]), drama]

@Test @MainActor func failingSourcesGoRedWithoutBeingHidden() throws {
    let suite = "hidden.red." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let health = SourceHealth(file: nil)
    let now = Date()
    for site in [source("a")] + builtIns {
        health.record(site, origin: origin, seconds: 1, error: Failure(), now: now)
        health.record(site, origin: origin, seconds: 1, error: Failure(), now: now)
        #expect(health.status(site, origin: origin, now: now) == .failing)
        #expect(!hidden.contains(site, origin: origin))
    }
    hidden.restoreAutoHidden([source("a")] + builtIns, origin: origin, health: health)
    #expect(!hidden.contains(source("a"), origin: origin))
}

@Test @MainActor func sourcesHiddenForFailingShowAgainOnce() throws {
    let suite = "hidden.auto." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let health = SourceHealth(file: nil)
    let failed = source("failed"), once = source("once"), chosen = source("chosen"), later = source("later")
    let now = Date()
    // 1.7.13 hid `failed` when it went red; the viewer hid the others by hand.
    for _ in 0..<2 { health.record(failed, origin: origin, seconds: 1, error: Failure(), now: now) }
    health.record(once, origin: origin, seconds: 1, error: Failure(), now: now)
    health.record(chosen, origin: origin, seconds: 1, error: nil, now: now)
    for site in [failed, once, chosen] { hidden.insert(site, origin: origin) }
    #expect(health.failedRepeatedly(failed, origin: origin))
    #expect(!health.failedRepeatedly(once, origin: origin))
    // An empty list waits for the real subscription.
    hidden.restoreAutoHidden([], origin: origin, health: health)
    #expect(hidden.contains(failed, origin: origin))
    let sites = [failed, once, chosen, later]
    hidden.restoreAutoHidden(sites, origin: origin, health: health)
    #expect(!hidden.contains(failed, origin: origin))
    #expect(hidden.contains(once, origin: origin))
    #expect(hidden.contains(chosen, origin: origin))
    #expect(!HiddenSources(defaults: defaults).contains(failed, origin: origin))
    // Only once: a failing source the viewer hides afterwards stays hidden.
    for _ in 0..<2 { health.record(later, origin: origin, seconds: 1, error: Failure(), now: now) }
    hidden.insert(later, origin: origin)
    hidden.restoreAutoHidden(sites, origin: origin, health: health)
    #expect(hidden.contains(later, origin: origin))
}

@Test @MainActor func builtInsHiddenBeforeShowAgainOnce() throws {
    let suite = "hidden.restore." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let site = source("a")
    hidden.insert(drama, origin: origin)
    hidden.insert(site, origin: origin)
    hidden.restoreBuiltIns([], origin: origin)
    #expect(hidden.contains(drama, origin: origin))
    let sites = [site] + builtIns
    hidden.restoreBuiltIns(sites, origin: origin)
    #expect(!hidden.contains(drama, origin: origin))
    #expect(hidden.contains(site, origin: origin))
    #expect(!HiddenSources(defaults: defaults).contains(drama, origin: origin))
    hidden.toggle(drama, origin: origin)
    hidden.restoreBuiltIns(sites, origin: origin)
    #expect(hidden.contains(drama, origin: origin))
}

@Test func duplicateKeyComparesTheResolvedSource() {
    let one = URL(string: "https://one.example/config.json")!
    let two = URL(string: "https://two.example/config.json")!
    func make(api: String, ext: JSONValue?) -> Site {
        Site(key: "k", name: "n", type: 3, api: api, raw: ext.map { ["ext": $0] } ?? [:])
    }
    let engine = "./lib/drpy2.min.js"
    #expect(make(api: engine, ext: .string("./js/a.js")).duplicateKey(origin: one) != make(api: engine, ext: .string("./js/b.js")).duplicateKey(origin: one))
    #expect(make(api: engine, ext: .string("./js/a.js")).duplicateKey(origin: one) == make(api: engine, ext: .string("./js/a.js")).duplicateKey(origin: one))
    #expect(make(api: engine, ext: .string("./js/a.js")).duplicateKey(origin: one) != make(api: engine, ext: .string("./js/a.js")).duplicateKey(origin: two))
    #expect(make(api: "csp_Emby", ext: .object(["server": .string("https://a.example")])).duplicateKey(origin: one) != make(api: "csp_Emby", ext: .object(["server": .string("https://b.example")])).duplicateKey(origin: one))
    #expect(make(api: "./js/rule.js", ext: nil).duplicateKey(origin: one) == make(api: "./js/rule.js", ext: nil).duplicateKey(origin: one))
    #expect(make(api: "./js/rule.js", ext: nil).duplicateKey(origin: one) != make(api: "./js/rule.js", ext: nil).duplicateKey(origin: two))
    #expect(make(api: "csp_Douban", ext: .string("")).duplicateKey(origin: one) == make(api: "csp_Douban", ext: nil).duplicateKey(origin: two))
    #expect(make(api: " ", ext: nil).duplicateKey(origin: one) == nil)
}

@Test func duplicateKeyDistinguishesEnginesAndSettings() {
    func plugin(_ key: String, jar: String? = nil) -> Site {
        Site(key: key, name: key, type: 3, api: "csp_Shared", raw: jar.map { ["jar": .string($0)] } ?? [:])
    }
    let first = URL(string: "https://one.example/spider.jar")!
    let second = URL(string: "https://two.example/spider.jar")!
    let site = plugin("a")
    let identity = site.duplicateKey(origin: origin, spider: first)
    #expect(identity != nil)
    #expect(identity != site.duplicateKey(origin: origin, spider: second))
    #expect(identity != plugin("b").duplicateKey(origin: origin, spider: first))
    #expect(identity == plugin("a", jar: "./spider.jar").duplicateKey(origin: origin, spider: second))
    let api = source("a").api
    #expect(source("a").duplicateKey(origin: origin) != Site(key: "b", name: "B", type: 4, api: api, raw: [:]).duplicateKey(origin: origin))
    #expect(source("a").duplicateKey(origin: origin) != Site(key: "b", name: "B", type: 1, api: api, raw: ["header": .string("different")]).duplicateKey(origin: origin))
}

@Test @MainActor func duplicatesToHideProtectsSharedScopesAndSkipsHiddenGroups() throws {
    let suite = "hide.duplicates." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let pinned = source("a")
    let copy = Site(key: "copy", name: "Alias", type: 1, api: pinned.api, raw: [:])
    let repeated = (0..<100).map { source("shared-\($0)") }
    let groups: [SourceGroup] = [
        .pinned([pinned]),
        .init(kind: .subscription("first"), title: "First", sites: repeated + [copy]),
        .init(kind: .subscription("second"), title: "Second", sites: repeated),
        .init(kind: .hidden, title: "Hidden", sites: [pinned])
    ]
    let duplicates = SourceGroups.duplicatesToHide(in: groups, origin: origin, spider: nil) { _ in true }
    #expect(duplicates == [copy])
    hidden.setHidden(duplicates, origin: origin, hidden: true)
    #expect(hidden.contains(copy, origin: origin))
    #expect(!hidden.contains(pinned, origin: origin))
    #expect(repeated.allSatisfy { !hidden.contains($0, origin: origin) })
}

@Test @MainActor func duplicatesToHideIgnoresDisabledSourcesInEitherPosition() throws {
    let suite = "duplicates.disabled." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let search = SearchSources(defaults: defaults)
    let active = source("active")
    let off = Site(key: "off", name: "Off", type: 1, api: active.api, raw: [:])
    let hidden = Site(key: "hidden", name: "Hidden", type: 1, api: active.api, raw: [:])
    search.set([off], origin: origin, included: false)
    for sites in [[off, active], [active, off]] {
        let groups: [SourceGroup] = [
            .init(kind: .hidden, title: "Hidden", sites: [hidden]),
            .init(kind: .subscription("enabled"), title: "Enabled", sites: sites)
        ]
        let duplicates = SourceGroups.duplicatesToHide(in: groups, origin: origin, spider: nil) {
            search.includes($0, origin: origin)
        }
        #expect(duplicates.isEmpty)
    }
}
