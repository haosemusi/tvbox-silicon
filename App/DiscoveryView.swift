import SwiftUI
import TVCore

private struct SearchSourceItem: Identifiable {
    let id: String
    let name: String
    var count: Int? = nil
    /// A source that is slow or failing lately; see `SourceHealth`.
    var dot: Color? = nil
    /// Nil for All Sources.
    var site: Site? = nil
}

/// The funnel's menu of the sources a search asks (#3307, #3400). An open SwiftUI menu was rebuilt each time a source
/// answered and jumped back to its top, so a source lower down could not be picked while a search ran (#3759, #3570).
/// On iPhone and iPad it is UIKit's menu, built as it opens and left alone while it is open.
private struct SearchScopeMenu: View, Equatable {
    struct Source: Equatable {
        let id: String
        let name: String
    }
    let sources: [Source]
    /// The one source asked, or nil while every source is.
    let chosen: String?
    let pick: (String?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.sources == rhs.sources && lhs.chosen == rhs.chosen }

    var body: some View {
        let title = L10n.text(chosen != nil ? "Search every source" : "Search the chosen source only")
        #if os(iOS)
        // The pill as drawn; the UIKit button over it takes the taps.
        Button {} label: { icon }
            .searchAction()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay { SourceMenuButton(sources: sources, chosen: chosen, pick: pick, title: title) }
        #else
        Menu {
            Button { pick(nil) } label: {
                Label {
                    Text(L10n.text("All Sources"))
                } icon: {
                    if chosen == nil { MenuIcon.image("checkmark") }
                }
            }
            ForEach(sources, id: \.id) { source in
                Button { pick(source.id) } label: {
                    Label {
                        Text(source.name)
                    } icon: {
                        if chosen == source.id { MenuIcon.image("checkmark") }
                    }
                }
            }
        } label: { icon }
        .searchAction()
        .accessibilityLabel(title).help(title)
        .accessibilityIdentifier("search.restrict")
        #endif
    }

    private var icon: some View {
        Image(systemName: chosen != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .font(.footnote.weight(.semibold))
            .frame(minWidth: 16)
    }
}

#if os(iOS)
/// `SearchScopeMenu`'s button: its menu's items are made each time it opens, from the latest sources, and updates to
/// the page never touch an open menu.
private struct SourceMenuButton: UIViewRepresentable {
    let sources: [SearchScopeMenu.Source]
    let chosen: String?
    let pick: (String?) -> Void
    let title: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak coordinator] done in
            MainActor.assumeIsolated { done(coordinator?.items() ?? []) }
        }])
        button.accessibilityIdentifier = "search.restrict"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.sources = sources
        context.coordinator.chosen = chosen
        context.coordinator.pick = pick
        button.accessibilityLabel = title
    }

    @MainActor final class Coordinator {
        var sources: [SearchScopeMenu.Source] = []
        var chosen: String?
        var pick: (String?) -> Void = { _ in }

        func items() -> [UIMenuElement] {
            let pick = pick
            let all = UIAction(title: L10n.text("All Sources"), state: chosen == nil ? .on : .off) { _ in pick(nil) }
            return [all] + sources.map { source in
                UIAction(title: source.name, state: chosen == source.id ? .on : .off) { _ in pick(source.id) }
            }
        }
    }
}
#endif

struct SearchPoster: Identifiable, Sendable {
    let site: Site
    let video: Video
    var id: String { "\(site.id.utf8.count):\(site.id)\(video.id)" }
}

struct GlobalSearchView: View {
    @Environment(Store.self) private var store
    @FocusState private var inputFocused: Bool
    @State private var showFailures = false
    /// `SearchSourcesEditor`: which sources searches ask (#1552).
    @State private var editingSearchSources = false
    @State private var scopeRevisionAtOpen = 0
    /// The sources being searched right now, under the summary; folded away unless asked for.
    @AppStorage("searchShowsActivity") private var showsActivity = false
    /// With this on, the chosen source chip is the whole search: the other sources are never asked (#3307).
    /// The choice carries over from search to search; it needs a chosen chip, so the button waits until one is.
    @AppStorage(SearchModel.restrictsKey) private var restrictsToSource = false
    /// Whether the end of the results is on screen, so finished pages can ask for the next.
    @State private var endVisible = false
    /// The loosely related results of this search are on the page too, after "Show Other Results".
    @State private var othersShownFor: String?
    private var showsOthers: Bool { othersShownFor == model.keyword }
    /// ✨ AI Sort's order for a keyword (`SearchAIRanking`); a new search leaves it behind.
    @State private var aiRanking: (keyword: String, scope: String, ranking: SearchAIRanking.Ranking)?
    @State private var aiTask: Task<Void, Never>?
    @State private var aiError: (keyword: String, message: String)?
    private var aiSorted: Bool { aiRanking?.keyword == model.keyword && aiRanking?.scope == aiScope }
    /// What AI Sort ordered: the merged cards, or one source's (or every source's) own results. Another view of the
    /// page has other cards, so its order doesn't carry over.
    private var aiScope: String { merged ? "*" : "\(bySource)|\(model.selectedSource ?? "")" }
    /// 按来源: the sources' own results, one chip each and nothing merged, as before cards were merged. Off (按影片),
    /// the page shows one card per work and no source chips: a card already says which sources have it.
    @AppStorage(SearchModel.bySourceKey) private var bySource = false
    /// Exact titles only (`SearchTitleGroups.isExact`): off (fuzzy, the default) shows every result, as before;
    /// on keeps only the titles that are exactly the keyword, the rest behind the same "Show Other Results".
    /// Revealing those others is for that keyword only (`othersShownFor`): it must not turn this off, or the
    /// next search is fuzzy again although the viewer left exact on (#7032).
    @AppStorage(SearchModel.exactKey) private var exactTitles = false
    #if os(tvOS)
    /// The source chip the remote is on (`chipItems`).
    @FocusState private var focusedChip: String?
    #endif
    /// One card per work: by title, over every source.
    private var merged: Bool { !bySource && model.selectedSource == nil }
    /// The cards last built, and what they were built from: the summary, the chips and the grid all read them, and
    /// grouping every result once per redraw is plenty (#910).
    @State private var cardCache = SearchCardCache()
    /// The results' cover shape (#3622): wide covers (one source's, or most results') make the grid landscape.
    @State private var covers = CoverShapes()
    private var coverKey: String { [model.keyword, model.selectedSource ?? "*"].joined(separator: "\u{1}") }
    private var resultShape: Double {
        let chosen = model.selectedSource.flatMap { id in model.matches.first { $0.id == id }?.site.coverRatio }
        // The shape the first covers decide, until the viewer scrolls; from then on the columns stay as they are, as
        // switching from poster columns to wide ones moves every card under the finger (#6433). A repeat search of
        // the keyword starts at the remembered shape. Other grids keep using `sampled`.
        return chosen ?? covers.sessionShape ?? CoverShape.poster
    }
    /// Sort By › Quality (#2841, #2181): the cards whose titles, notes or sources name a sharper picture first
    /// (`VideoQualityHint.tier`), read from what the results already say — no site is asked anything more. Off, the
    /// page keeps the order the sources answered in.
    @AppStorage("searchSortsByQuality") private var sortsByQuality = false
    #if !os(tvOS)
    /// Results as rows of a small cover beside the whole title, instead of the poster grid: long or similar titles
    /// are cut to one line under a poster (#426).
    @AppStorage("searchResultsAsList") private var showsList = false
    #endif
    /// The open profile's searches (#1456).
    @AppStorage("videoSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    /// Titles iQiyi suggests for the draft, and 360kan's chart for an empty field (`SearchSuggestions`).
    @State private var suggested: [String] = []
    @State private var trending: [String] = []
    /// The viewer turned the chart off (#3556). Per profile, like the searches themselves.
    @StoredSetting("discover.search.trending.off", store: Profiles.shared.currentDefaults) private var trendingOff = false
    #if os(tvOS)
    /// The keyboard's own screen, opened from the search field.
    @State private var entering = false
    @State private var loadingTrending = true
    #endif
    private var model: SearchModel { store.searchModel }
    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }
    /// First pages in source order, then later pages as they arrive, so loading more only adds at the end.
    private var posters: [SearchPoster] { listing.posters }
    /// The results on the page, and how many loosely related ones are kept behind "Show Other Results".
    private var listing: (posters: [SearchPoster], others: Int) {
        // One chosen source shows all its cards, also those waiting on disk once the memory window filled (#4932).
        let matches = model.selectedSource.map { id in model.matches.filter { $0.id == id }.map(model.complete) } ?? model.matches
        return Self.resultsList(matches: matches, batches: model.batches, selectedSource: model.selectedSource,
                         keyword: model.keyword, showsOthers: showsOthers, exactTitles: exactTitles, memo: cardCache.titles)
    }

    /// The same, as a function of the model's state alone. `memo` keeps which titles matched the keyword between
    /// the rebuilds a streaming search makes (#3993).
    static func resultsList(matches: [SearchSourceResult], batches: [SearchBatch], selectedSource: String?,
                            keyword: String, showsOthers: Bool, exactTitles: Bool = false,
                            memo: TitleMatch.Memo? = nil) -> (posters: [SearchPoster], others: Int) {
        let shown = matches.filter { selectedSource == nil || $0.id == selectedSource }
        let sites = Dictionary(shown.map { ($0.id, $0.site) }) { first, _ in first }
        var seen = Set<String>()
        // The titles that are what was searched for lead (#374). Later pages still only add at the end, so the grid
        // doesn't move under a scrolling thumb.
        let first = TitleMatch.split(
            shown.flatMap { result in (result.page?.videos ?? []).map { SearchPoster(site: result.site, video: $0) } },
            keyword: keyword, title: { $0.video.name }, memo: memo)
        let later = batches.flatMap { batch in sites[batch.source].map { site in batch.videos.map { SearchPoster(site: site, video: $0) } } ?? [] }
        // Exact titles: only the titles that are exactly the keyword show; everything else counts as the other
        // results, until the viewer reveals them for this keyword (`showsOthers`). Unlike the loosely related
        // fold below, this holds even when nothing is exact — the empty state says so instead of showing what
        // was asked to be hidden.
        if exactTitles, !showsOthers {
            let exact = (first.matching + first.other + later).filter { SearchTitleGroups.isExact(title: $0.video.name, keyword: keyword) }
            let posters = exact.filter { seen.insert($0.id).inserted }
            let all = (first.matching + first.other + later).filter { seen.insert($0.id).inserted }.count
            return (posters, all)
        }
        // Plenty of sources pad their answer with loosely related titles. While some titles do match, only those
        // show and the rest wait behind one button (#770, #773). A search no title matches (an actor's name, say)
        // shows everything, as before.
        if !showsOthers, !first.matching.isEmpty, !first.other.isEmpty {
            let more = TitleMatch.split(later, keyword: keyword, title: { $0.video.name }, memo: memo)
            let posters = (first.matching + more.matching).filter { seen.insert($0.id).inserted }
            return (posters, (first.other + more.other).filter { seen.insert($0.id).inserted }.count)
        }
        return ((first.matching + first.other + later).filter { seen.insert($0.id).inserted }, 0)
    }
    /// The cards on the page: one per work while every source shows (`SearchCard`), in ✨ AI Sort's order once asked,
    /// with the works it called unrelated folded behind "Show Other Results" too. Built on the main thread, once per
    /// batch of answers (`SearchModel`): the cache's memos keep what each title came to, so a rebuild reads only the
    /// titles that are new since the last one (#3993).
    private var displayed: (cards: [SearchCard], others: Int) {
        let key = [model.keyword, model.selectedSource ?? "*", "\(bySource)", "\(exactTitles)", "\(model.videoCount)", "\(model.batches.count)", "\(model.matches.count)",
                   "\(showsOthers)", "\(sortsByQuality)", aiSorted ? "\(aiRanking?.ranking.order.count ?? 0)" : "-"].joined(separator: "|")
        if cardCache.key == key { return cardCache.value }
        let listing = listing
        var cards = SearchCard.cards(listing.posters, merged: merged, sourceRank: sourceRanks, memo: cardCache.works)
        if sortsByQuality { cards = Self.byQuality(cards, tier: cardCache.tier) }
        let value = Self.ordered(cards, others: listing.others, ranking: aiSorted ? aiRanking?.ranking : nil, showsOthers: showsOthers)
        cardCache.key = key; cardCache.value = value
        return value
    }

    /// The cards sharpest first, for Sort By › Quality. A card is as sharp as its sharpest copy; within a tier the
    /// cards keep the order they came in (AI Sort, when asked, still has the last word).
    static func byQuality(_ cards: [SearchCard], tier: (String) -> Int = VideoQualityHint.tier) -> [SearchCard] {
        VideoQualityHint.sorted(cards, titles: { $0.posters.map { $0.video.name + " " + $0.video.remarks } },
                                sources: { $0.posters.map(\.site.name) }, tier: tier)
    }

    /// The rank each answering source's copies sort by within a card (2 failing, 1 unstable, 0 the rest), read once
    /// per source rather than once per result.
    private var sourceRanks: [String: Int] {
        guard let origin = store.subscription?.origin else { return [:] }
        var ranks: [String: Int] = [:]
        for result in model.matches {
            ranks[result.id] = switch SourceHealth.shared.status(result.site, origin: origin) {
            case .failing: 2
            case .unstable: 1
            default: 0
            }
        }
        return ranks
    }

    /// ✨ AI Sort's order applied, with the works it called unrelated folded behind "Show Other Results" too.
    static func ordered(_ cards: [SearchCard], others: Int, ranking: SearchAIRanking.Ranking?,
                        showsOthers: Bool) -> (cards: [SearchCard], others: Int) {
        guard let ranking else { return (cards, others) }
        let place = Dictionary(ranking.order.enumerated().map { ($1, $0) }) { first, _ in first }
        // Cards that arrived after the sort keep their order after the ones it placed.
        let ordered = cards.enumerated().sorted { lhs, rhs in
            let left = (ranking.unrelated.contains(lhs.element.id) ? 1 : 0, place[lhs.element.id] ?? .max, lhs.offset)
            let right = (ranking.unrelated.contains(rhs.element.id) ? 1 : 0, place[rhs.element.id] ?? .max, rhs.offset)
            return left < right
        }.map(\.element)
        if showsOthers { return (ordered, others) }
        let hidden = ordered.filter { ranking.unrelated.contains($0.id) }.count
        // Never fold everything away.
        guard hidden < ordered.count else { return (ordered, others) }
        return (Array(ordered.dropLast(hidden)), others + hidden)
    }

    /// Every source a search can ask, read from the subscription itself: the scope chips and menu are all
    /// there before any answer comes in, so a scope is chosen first instead of chasing a row that grew as
    /// sources answered and was empty again on re-entering the page (#3527). A source's count fills in once
    /// it answers. One the viewer hid is never searched; one paused for failing gets no chip, as the search
    /// itself skips it. One left out of search (Sources to Search, Don't Search This Source) isn't asked either, so
    /// it gets no chip: kept, it sat in the row with no count, as if still being searched, on every later search
    /// (#6705). Only an answer it gave before it was left out keeps its chip, as its results stay on the page.
    private var sourceItems: [SearchSourceItem] {
        let all = SearchSourceItem(id: "", name: L10n.text("All Sources"), count: model.videoCount)
        guard let config = store.subscription else { return [all] }
        let answered = Set(model.results.map(\.id))
        let sites = SearchModel.eligible(config.sites, jarURL: config.spiderURL) {
            store.hiddenSources.contains($0, origin: config.origin)
        }.filter {
            !SourceHealth.shared.paused($0, origin: config.origin, now: Date())
                && (answered.contains($0.id) || store.searchSources.includes($0, origin: config.origin))
        }
        // The viewer's own order, while it is on: the search asks sources in it, so the chips show it too (#3565).
        // Otherwise built-in sources first, as the search asks them; the rest in the subscription's own order.
        let ordered = store.sourceOrder.enabled ? store.sourceOrder.arrange(sites, origin: config.origin)
            : sites.filter(\.isBuiltIn) + sites.filter { !$0.isBuiltIn }
        return [all] + ordered.map { site in
            SearchSourceItem(id: site.id, name: site.name,
                             count: answered.contains(site.id) ? model.videoCount(for: site.id) : nil,
                             dot: store.health(of: site).warning, site: site)
        }
    }

    /// The chips of the source strip: `sourceItems` without the sources that answered with nothing (#5260) —
    /// a row of zero-count chips buries the ones that have results. A source still waiting (`count == nil`) and
    /// the one selected stay; the Sources menu keeps every source, so one can be left out of the search there.
    /// On Apple TV the chip the remote is on stays too until focus moves off it: a chip that left with the focus on it
    /// sent the focus somewhere else on the page.
    private var chipItems: [SearchSourceItem] {
        #if os(tvOS)
        let focused = focusedChip
        #else
        let focused: String? = nil
        #endif
        return sourceItems.filter { item in
            item.id.isEmpty || item.count == nil || (item.count ?? 0) > 0 || item.id == model.selectedSource || item.id == focused
        }
    }

    var body: some View {
        @Bindable var model = model
        #if os(tvOS)
        searchResults.remotePage(.search)
            .safeAreaInset(edge: .top, spacing: 0) {
                TVPageActionRow { searchField }.padding(.horizontal, Layout.gutter)
            }
            .screenTitle(AppSection.search.title)
            .screenBackdrop()
            .fullScreenCover(isPresented: $entering) { searchEntry }
            .sheet(isPresented: $showFailures) { failureDetails }
            .onChange(of: exactTitles) { _, exact in if exact { othersShownFor = nil } }
            .sheet(isPresented: $editingSearchSources, onDismiss: resubmitIfScopeChanged) { searchSourcesSheet }
            .onAppear { if let config = store.subscription { model.resumeSuspended(config: config) } }
            // The keyboard's screen covers the page without leaving it, so a running search goes on under it.
            .onDisappear { if !entering { endVisible = false; model.suspend() } }
            #if DEBUG
            // Yingxia's own sources arrive after the subscription and rebuild it, which clears the search.
            .task(id: store.subscription?.sites.count) { qaSearch() }
            #endif
        #else
        searchResults
            .holdsSearchUpdates(model, as: "results")
            .scrollPosition(id: Binding(get: { model.scrollID }, set: { id in
                model.scrollID = id
                // Past the first row: the grid keeps its cover shape from here on (`CoverShapes.hold`).
                if let id, id != cardCache.value.cards.first?.id { covers.hold() }
            }))
            // Switching sources used to keep the old scroll offset: `select` clears `scrollID`, which scrolls
            // nowhere, so a source with one result showed a blank page after a source with many (#3561).
            .onChange(of: model.selectedSource) { _, _ in model.scrollID = displayed.cards.first?.id }
            // A hard edge: the summary, the activity and the source chips are a tall bar, and results showed through it.
            .topBar(hardEdge: true) {
                VStack(spacing: 0) {
                    #if os(iOS)
                    searchInputRow
                    #endif
                    if let config = store.subscription, showsHeader { searchHeader(config) }
                }
            }
            .screenBackdrop()
            .screenTitle(L10n.text("Global Search"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #elseif os(macOS)
            .toolbar {
                if #available(macOS 26, *) {
                    DefaultToolbarItem(kind: .search, placement: .primaryAction)
                }
            }
            .pageSearchable(text: $model.draft, prompt: L10n.text("Search videos"))
            .searchFieldFocused($inputFocused)
            .onSearchSubmit { if let config = store.subscription { submit(config) } }
            #endif
            .onChange(of: model.draft) { _, draft in if draft.isEmpty && !model.keyword.isEmpty { model.reset() } }
            .task(id: model.draft) { if model.keyword.isEmpty { await suggest(model.draft) } }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .sheet(isPresented: $showFailures) { failureDetails }
            .onChange(of: exactTitles) { _, exact in if exact { othersShownFor = nil } }
            .sheet(isPresented: $editingSearchSources, onDismiss: resubmitIfScopeChanged) { searchSourcesSheet }
            .onAppear {
                #if os(macOS)
                if model.keyword.isEmpty { inputFocused = true }
                #endif
                if let config = store.subscription { model.resumeSuspended(config: config) }
            }
            .onDisappear { endVisible = false; model.suspend() }
            #if DEBUG
            .task(id: store.subscription?.origin) { qaSearch() }
            #endif
        #endif
    }

    private var searchSourcesSheet: some View {
        SearchSourcesEditor(opensGroups: true)
            .onAppear { scopeRevisionAtOpen = store.searchSources.revision }
    }

    #if os(iOS)
    private var searchInputRow: some View {
        searchInputField
            .padding(.horizontal, Layout.gutter)
            .padding(.vertical, 4)
    }

    private var searchInputField: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L10n.text("Search videos"), text: $model.draft)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($inputFocused)
                .onSubmit { if let config = store.subscription { submit(config) } }
                .accessibilityIdentifier("search.field")
            if !model.draft.isEmpty {
                Button { model.draft = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 34, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Clear"))
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }
    #endif

    #if DEBUG
    /// `-qaSection search -qaQuery <text>` searches once the subscription has loaded, for screenshots and UI tests.
    private func qaSearch() {
        guard QALaunch.section == .search, model.keyword.isEmpty, let config = store.subscription else { return }
        // `-qaQueries "a|b|c"` searches each in turn, the next once one has finished: the memory rig of #4932.
        if let queries = UserDefaults.standard.string(forKey: "qaQueries")?.split(separator: "|").map(String.init), !queries.isEmpty {
            Task {
                for query in queries {
                    model.draft = query; submit(config)
                    print("QA_SEARCH_BEGIN \(query) sources=\(model.total)")
                    try? await Task.sleep(for: .seconds(2))
                    while model.busy { try? await Task.sleep(for: .milliseconds(500)) }
                    print("QA_SEARCH_END \(query) completed=\(model.completed) results=\(model.videoCount) failures=\(model.failures.count)")
                    try? await Task.sleep(for: .seconds(5))
                }
                print("QA_SEARCHES_DONE")
            }
            return
        }
        guard let text = UserDefaults.standard.string(forKey: "qaQuery") else { return }
        model.draft = text; submit(config)
        // `-qaAbandonAfter <s> -qaAbandonDetails "key,key"` leaves the search after s seconds, as opening a result does,
        // then times each source's detail: the rig for plugin calls that outlive a search the viewer left.
        let abandonAfter = UserDefaults.standard.double(forKey: "qaAbandonAfter")
        if abandonAfter > 0 {
            let keys = (UserDefaults.standard.string(forKey: "qaAbandonDetails") ?? "").split(separator: ",").map(String.init)
            Task {
                try? await Task.sleep(for: .seconds(abandonAfter))
                print("QA_ABANDON leave completed=\(model.completed) total=\(model.total)")
                model.suspend()
                await withTaskGroup(of: Void.self) { group in
                    for key in keys {
                        guard let site = config.sites.first(where: { $0.key == key }) else { continue }
                        group.addTask {
                            let began = ContinuousClock.now
                            do {
                                let video = try await CatalogClient(site: site, origin: config.origin, http: HTTPClient(), jarURL: config.spiderURL).detail("qa-1")
                                print("QA_ABANDON_DETAIL \(key) ok elapsed=\(began.duration(to: .now)) name=\(video.name)")
                            } catch {
                                print("QA_ABANDON_DETAIL \(key) failed elapsed=\(began.duration(to: .now)) error=\(error)")
                            }
                        }
                    }
                }
                print("QA_ABANDON_DONE")
            }
        }
        // `-qaSearchSources 1` opens Sources to Search over the results.
        // A moment later: on tvOS a sheet asked for while the search is starting never showed.
        if UserDefaults.standard.bool(forKey: "qaSearchSources") {
            Task { try? await Task.sleep(for: .seconds(2)); editingSearchSources = true }
        }
        // `-qaSearchFailures 1` opens Unavailable Sources once the search has finished.
        if UserDefaults.standard.bool(forKey: "qaSearchFailures") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                while model.busy { try? await Task.sleep(for: .milliseconds(500)) }
                showFailures = true
            }
        }
    }
    #endif

    /// The bar below the search field waits for a search.
    private var showsHeader: Bool { !model.keyword.isEmpty }

    private var searchResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                if let config = store.subscription, !model.keyword.isEmpty {
                    searchHeader(config).padding(.horizontal, -Layout.gutter)
                }
                #endif
                if let config = store.subscription {
                    if model.keyword.isEmpty {
                        #if os(tvOS)
                        tvSearchLanding
                        #else
                        idle.frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                        #endif
                    }
                    else {
                        // Once per update: it checks every result's title against the keyword.
                        let display = displayed
                        if model.total == 0 {
                            if !model.paused.isEmpty {
                                // Every source was left out because it is failing: say so and offer the
                                // same retry as the no-results state, instead of claiming the device has
                                // no searchable sources at all (#2864).
                                EmptyResults(symbol: "wifi.exclamationmark",
                                             title: L10n.text("All Sources Paused"),
                                             message: L10n.text("All sources are paused after repeated failures, so nothing was searched."),
                                             hasActions: true) {
                                    Button(L10n.text("Retry failed sources")) { model.resume(config: config, retryFailures: true) }
                                        .controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else if store.searchSources.isLimited {
                                EmptyResults(symbol: "checklist", title: L10n.text("None of the sources you chose can be searched."), hasActions: true) {
                                    Button(L10n.text("Sources to Search")) { editingSearchSources = true }.controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else {
                                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No searchable sources are available on this device."))
                            }
                        } else if display.cards.isEmpty {
                            if model.busy {
                                VStack(spacing: 18) {
                                    ProgressView()
                                    Text(L10n.text("Searching for “%@”…", model.keyword)).font(.title3.weight(.semibold))
                                    Text(L10n.text("Results appear as each source responds.")).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity).padding(.vertical, 70)
                            } else if exactTitles, display.others > 0 {
                                EmptyResults(symbol: "text.magnifyingglass",
                                             title: L10n.text("No Exact Matches"),
                                             message: L10n.text("No result is titled exactly “%@”. Aliases and titles in another language are hidden while exact titles are on.", model.keyword),
                                             hasActions: true) {
                                    Button(L10n.text("Show All Results")) { othersShownFor = model.keyword }
                                        .controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else {
                                emptyResults(config)
                            }
                        } else {
                            LazyVGrid(columns: listed ? Self.rowColumns : Layout.coverColumns(resultShape),
                                      spacing: listed ? Layout.gridSpacing : Layout.gridRowSpacing) {
                                resultLinks(display.cards, config)
                            }.scrollTargetLayout()
                            .levelsPosterTitles()
                            .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
                            // A single row of results leaves nothing under the right of the rows above; as a section the
                            // remote still moves Down onto it (#481).
                            .tvFocusSection()
                            // Scrolling the end into view asks for the next page; while it stays in view each new page asks again.
                            if display.others > 0 {
                                // The sources have started answering with other titles: their further pages wait with them.
                                // A focus section of its own: the results above are one, and without this the remote
                                // has nowhere to move to when the results are folded (#2163).
                                Group {
                                    Button { othersShownFor = model.keyword } label: {
                                        searchActionLabel(L10n.text("Show %lld Other Results", display.others), symbol: "ellipsis")
                                    }
                                    .searchAction()
                                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .accessibilityIdentifier("search.showOthers")
                                }
                                .tvFocusSection()
                            } else if model.canLoadMore(model.selectedSource) || model.loadingMore {
                                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                                    .onScrolledIntoView(threshold: 0.2) { visible in
                                        endVisible = visible
                                        if visible { model.loadMore(model.selectedSource, config: config) }
                                    }
                                    .onChange(of: model.loadingMore) { _, loading in
                                        if !loading, endVisible { model.loadMore(model.selectedSource, config: config) }
                                    }
                            }
                        }
                    }
                } else {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Sources Yet"), message: L10n.text("Add a TVBox subscription in Settings."),
                                 action: L10n.text("Settings"), actionSymbol: "gearshape") { store.section = .settings }
                }
            }
            #if os(iOS)
            .padding(.vertical, Layout.gutter).frame(maxWidth: .infinity)
            #else
            .pageContainer()
            #endif
        }
        #if os(iOS)
        .modifier(GridScrollMargins())
        #endif
    }

    /// Separates "nothing matched" from "most sources never answered" so the empty state does not blame the keyword.
    private func emptyResults(_ config: Subscription) -> some View {
        let mostlyFailed = model.failures.count * 2 > model.completed
        let canRetry = !model.failures.isEmpty || !model.paused.isEmpty
        return EmptyResults(symbol: mostlyFailed ? "wifi.exclamationmark" : "magnifyingglass",
                            title: L10n.text(mostlyFailed ? "Most Sources Unavailable" : "No Videos"),
                            message: mostlyFailed
                                ? L10n.text("%lld of %lld sources didn't respond, so results may be incomplete.", model.failures.count, model.total)
                                : L10n.text("Try another keyword."),
                            hasActions: canRetry) {
            if canRetry {
                Button(L10n.text("Retry failed sources")) { model.resume(config: config, retryFailures: true) }
                    .controlButton(prominent: true)
                Button(L10n.text("Show Details")) { showFailures = true }.controlButton()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }

    #if os(tvOS)
    /// Drawn as a text field showing the draft; selecting it opens `searchEntry`.
    private var searchField: some View {
        Button { entering = true } label: {
            Label {
                Text(model.draft.isEmpty ? L10n.text("Search videos") : model.draft)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(model.draft.isEmpty ? 0.6 : 1)
            } icon: { Image(systemName: "magnifyingglass") }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Keeps its size on focus (it turns white): grown, the full-width field covered the sidebar button.
        .glassPill(lift: 1)
        .accessibilityLabel(L10n.text("Search videos"))
        .accessibilityValue(model.draft)
        .accessibilityIdentifier("search.field")
    }

    /// The full-screen keyboard offers completions for the draft and an explicit action to search.
    private var searchEntry: some View {
        @Bindable var model = model
        return NavigationStack {
            ScrollView {
                VStack {
                    if let config = store.subscription {
                        let query = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !query.isEmpty, query != model.keyword {
                            SearchQueryButton(query: query) { submit(config) }.accessibilityIdentifier("search.submit")
                        }
                    }
                }.pageContainer()
            }
            .searchable(text: $model.draft, prompt: Text(L10n.text("Search videos")))
            .searchFieldWidth()
            .searchSuggestions {
                let draft = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !draft.isEmpty {
                    let past = Array(history.filter { $0.localizedCaseInsensitiveContains(draft) }.prefix(6))
                    ForEach(past + suggested.filter { !past.contains($0) }, id: \.self) { query in
                        Text(query).searchCompletion(query)
                    }
                }
            }
            .task(id: model.draft) { await suggest(model.draft) }
            .onSearchSubmit { if let config = store.subscription { submit(config) } }
            .screenBackdrop()
        }
    }

    private var tvSearchLanding: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(spacing: 24) {
                let recent = tvSearchHistory
                tvSearchPanel(L10n.text("Recent Searches")) {
                    if !recent.isEmpty {
                        Button(L10n.text("Clear")) { historyData = Data() }.controlButton()
                    }
                } content: {
                    tvSearchGrid(recent, ranked: false)
                }
                tvSearchPanel(L10n.text("Trending Searches")) {
                    if !trendingOff, !trending.isEmpty {
                        Button { trendingOff = true } label: { Image(systemName: "eye.slash") }
                            .controlButton()
                            .accessibilityLabel(L10n.text("Hide Trending Searches"))
                    }
                } content: {
                    if trendingOff {
                        Button(L10n.text("Show Trending Searches")) { trendingOff = false }.controlButton()
                    } else if loadingTrending {
                        ProgressView()
                    } else {
                        tvSearchGrid(trending, ranked: true)
                    }
                }
            }
        }
        .padding(.top, 24)
        .task(id: trendingOff) { await loadTVTrending() }
    }

    private func tvSearchPanel<Action: View, Content: View>(_ title: String, @ViewBuilder action: () -> Action,
                                                           @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SectionHeader(title: title).accessibilityAddTraits(.isHeader)
                Spacer()
                action()
            }
            .frame(minHeight: Layout.topControlHeight)
            content()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 24))
        .focusSection()
    }

    @ViewBuilder private func tvSearchGrid(_ items: [String], ranked: Bool) -> some View {
        if items.isEmpty {
            Text(L10n.text("No Results")).foregroundStyle(.secondary)
                .frame(minHeight: Layout.topControlHeight, alignment: .topLeading)
        } else {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 4)
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(Array(items.enumerated()), id: \.element) { index, item in
                    Button { useHistory(item) } label: {
                        Label(item, systemImage: ranked ? "\(index + 1).circle" : "clock.arrow.circlepath")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .glassPill(lift: 1)
                    .accessibilityLabel(item)
                    .accessibilityIdentifier(ranked ? "search.trending.\(index)" : "search.history.\(index)")
                }
            }
        }
    }

    private var tvSearchHistory: [String] {
        #if DEBUG
        if let fixture = qaSearchTitles("qaSearchHistory") { return fixture }
        #endif
        return history
    }

    private func loadTVTrending() async {
        guard !trendingOff, trending.isEmpty else { return }
        loadingTrending = true
        #if DEBUG
        // Screenshot and remote-focus fixtures keep this screen independent of the chart service.
        if let fixture = qaSearchTitles("qaSearchTrending") {
            trending = fixture
            loadingTrending = false
            return
        }
        #endif
        let titles = await SearchSuggestions.trending()
        guard !Task.isCancelled else { return }
        trending = titles
        loadingTrending = false
    }

    #if DEBUG
    private func qaSearchTitles(_ key: String) -> [String]? {
        UserDefaults.standard.string(forKey: key)?.split(separator: "|").map(String.init)
    }
    #endif
    #endif

    private func searchHeader(_ config: Subscription) -> some View {
        @Bindable var model = model
        // Worked out once per pass, not once per use below: it walks every source of the subscription (#3961).
        let chipItems = chipItems
        return VStack(alignment: .leading, spacing: 14) {
            if !model.keyword.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        searchSummary
                        Spacer(minLength: 16)
                        searchActions(config, trailing: true)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        searchSummary
                        // The row itself can be wider than a small phone in English while a search runs (scope,
                        // view options, Stop, the unavailable pill): it scrolls sideways instead of widening the
                        // whole header past the screen and clipping both edges (#7042).
                        #if os(iOS)
                        ScrollView(.horizontal, showsIndicators: false) {
                            searchActions(config, trailing: false)
                        }
                        #else
                        searchActions(config, trailing: false)
                        #endif
                    }
                }
                #if os(tvOS)
                // Stop and the unavailable sources sit at the row's far end, out of line with the suggestions above and
                // the source chips below, so the remote passed them by. As a section, moving onto the row lands on them.
                .focusSection()
                #endif
                if let message = model.resultLimitMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if let aiError, aiError.keyword == model.keyword {
                    Text(aiError.message).font(.footnote).foregroundStyle(Brand.rose).fixedSize(horizontal: false, vertical: true)
                }
                if model.busy {
                    SearchActivityList(origin: config.origin, sources: model.activeSources, waiting: model.waitingSources, completed: model.completed, total: model.total, runStart: model.runStart,
                                       showsSources: showsActivity)
                        .transition(.opacity)
                }
                if bySource, chipItems.count > 1 {
                    #if os(tvOS)
                    ChipRow {
                        // One chip per source still being asked: with several hundred sources a plain stack built every chip
                        // each time sources answered (#6235), so only the ones on screen are. The remote moving along the
                        // row scrolls it, and the next chips are built as they come into view. A lazy stack takes all the
                        // height offered, so it keeps the chips' own.
                        LazyHStack(spacing: 8) {
                            ForEach(chipItems) { item in
                                Chip(title: item.count.map { "\(ContentText.display(item.name)) · \($0)" } ?? ContentText.display(item.name), selected: (model.selectedSource ?? "") == item.id,
                                     mark: item.id == Bilibili.siteKey, dot: item.dot) {
                                    model.select(item.id.isEmpty ? nil : item.id)
                                }
                                .focused($focusedChip, equals: item.id)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    // The chips sit at the left, under the field and the summary row's far end: as a section, Down
                    // from anywhere above lands on them (#481).
                    .focusSection()
                    #else
                    // Every chip's menu is built with the row, each time a source answers: a lookup and two titles
                    // worked out once here, not a pass over every answer per chip (#3961).
                    let sites = Dictionary(chipItems.compactMap { item in item.site.map { (item.id, $0) } }) { first, _ in first }
                    let titles = (leave: L10n.text("Don't Search This Source"), choose: L10n.text("Sources to Search"))
                    SourceStrip(items: chipItems.map { .init(id: $0.id, name: $0.name, count: $0.count, dot: $0.dot) }, selection: model.selectedSource ?? "",
                                select: { id in model.select(id.isEmpty ? nil : id) },
                                actions: { id in AnyView(chipActions(sites[id], config, titles: titles)) }, skipsUnchangedChips: true)
                        .holdsSearchUpdates(model, as: "chips")
                    #endif
                }
            }
        }
        // Leading inside the column: with no source chips (by title) and no progress list (stopped), nothing else
        // spans it, and the summary and its buttons drifted to the middle.
        .frame(maxWidth: model.keyword.isEmpty ? 760 : Layout.maxWidth - Layout.gutter * 2, alignment: .leading)
        .frame(maxWidth: .infinity)
        #if os(iOS)
        // Right under the search bar, which has its own margin.
        .padding(.horizontal, Layout.gutter).padding(.top, 6).padding(.bottom, 12)
        #elseif os(macOS)
        .padding(.horizontal, Layout.gutter).padding(.vertical, 10)
        #else
        .padding(.horizontal, Layout.gutter).padding(.vertical, 16)
        #endif
    }

    private var searchSummary: some View {
        // A spinner has no text baseline, so it centers on the row; only the two labels share a baseline.
        HStack(alignment: .center, spacing: 12) {
            #if !os(iOS)
            if model.busy { ProgressView().appControlSize(.small) }
            #endif
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // What the page shows: one per work across every source (`SearchCard`).
                Text(L10n.text("%lld results", merged || exactTitles ? displayed.cards.count : model.videoCount)).font(.headline).foregroundStyle(.primary)
                Text(summaryDetail)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Failed sources count as "completed", so once the search ends report how many actually answered.
    private var summaryDetail: String {
        if model.stopped { return L10n.text("Search paused") }
        if model.busy || model.failures.isEmpty { return L10n.text("Searched %lld of %lld sources", model.completed, model.total) }
        return L10n.text("%lld of %lld sources responded", model.completed - model.failures.count, model.total)
    }

    /// Always one row. Stacking them here let the summary keep them beside it on a phone, as a lopsided
    /// column; too narrow a row now moves the whole row under the summary instead.
    ///
    /// The steady buttons come first, then the ones a search turns on and off. Right-aligned beside the summary on the
    /// Mac and iPad, the steady ones go last instead and keep the row's trailing edge, so a search that starts or stops
    /// doesn't slide them sideways under the pointer (#5735). iPhone and Apple TV keep the steady ones first.
    private func searchActions(_ config: Subscription, trailing: Bool) -> some View {
        HStack(spacing: 8) {
            if trailing && Self.steadyActionsLast {
                searchMomentaryActions(config)
                searchSteadyActions(config)
            } else {
                searchSteadyActions(config)
                searchMomentaryActions(config)
            }
        }
        .fixedSize()
    }

    /// Where a pointer clicks the row (#5735): the Mac and iPad.
    private static var steadyActionsLast: Bool {
        #if os(macOS)
        true
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// ✨ AI Sort, one toggle: tap to have the model order the cards, tap again for the sources' own order. Its
    /// title never changes, so the row beside the summary doesn't jump while it works; the symbol shows the state.
    private var aiSortButton: some View {
        let working = aiTask != nil
        return Button {
            if working { aiTask?.cancel(); aiTask = nil }
            else if aiSorted { withAnimation(.smooth(duration: 0.45)) { aiRanking = nil } }
            else { startAISort() }
        } label: {
            HStack(spacing: Self.aiSymbolSpacing) {
                Group {
                    if working { ProgressView().appControlSize(.small) }
                    else { Image(systemName: "sparkles").font(.footnote.weight(.semibold)) }
                }
                // One width for the spinner and the symbol, so the title stays put.
                .frame(width: Self.aiSymbolWidth)
                Text(L10n.text("AI Sort"))
            }
        }
        .searchAction(selected: aiSorted)
        .accessibilityAddTraits(aiSorted ? .isSelected : [])
        .accessibilityIdentifier("search.aiSort")
    }

    #if os(tvOS)
    private static let aiSymbolWidth: CGFloat = 36, aiSymbolSpacing: CGFloat = 8
    #else
    private static let aiSymbolWidth: CGFloat = 18, aiSymbolSpacing: CGFloat = 5
    #endif

    /// A source chip's menu: leave the source out of this and later searches (`SearchSources`). The words on screen
    /// run again without it, so its cards leave the page with it (#6705).
    @ViewBuilder private func chipActions(_ site: Site?, _ config: Subscription, titles: (leave: String, choose: String)) -> some View {
        if let site {
            Button {
                store.searchSources.set([site], origin: config.origin, included: false)
                resubmitAfterScopeChange()
            } label: {
                Label(titles.leave, systemImage: "minus.circle")
            }
            Button { editingSearchSources = true } label: { Label(titles.choose, systemImage: "checklist") }
        }
    }

    /// By title drops a picked source: its chip isn't on the page any more.
    private func showBySource(_ on: Bool) {
        // Every card changes, so there's nothing to animate from: animating hundreds of them in and out lagged.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            bySource = on
            if !on { model.select(nil) }
        }
    }

    /// Asks the assistant's model to order the cards on the page; cards arriving later go after them. The order
    /// starts from the cards on show, exactly what the viewer asked to have sorted.
    private func startAISort() {
        let keyword = model.keyword, scope = aiScope
        let cards = displayed.cards
        aiError = nil
        aiTask = Task {
            do {
                let ranking = try await SearchAISort.rank(keyword: keyword, cards: cards)
                if !Task.isCancelled { withAnimation(.smooth(duration: 0.45)) { aiRanking = (keyword, scope, ranking) } }
            } catch {
                if !Task.isCancelled, !(error is CancellationError), (error as? AgentFailure)?.kind != .cancelled {
                    aiError = (keyword, (error as? AgentFailure)?.message ?? error.localizedDescription)
                }
            }
            if !Task.isCancelled { aiTask = nil }
        }
    }

    /// tvOS pills lead with a symbol, as the search pill does; elsewhere the title stands alone.
    @ViewBuilder private func searchActionLabel(_ title: String, symbol: String) -> some View {
        #if os(tvOS)
        Label(title, systemImage: symbol)
        #else
        Text(title)
        #endif
    }

    /// The buttons that come and go while a search runs: Stop while it runs, Continue when it stopped short, AI Sort
    /// once answers are in, and the count of sources that didn't answer.
    @ViewBuilder private func searchMomentaryActions(_ config: Subscription) -> some View {
        if model.busy {
            Button { model.stop() } label: { searchActionLabel(L10n.text("Stop"), symbol: "stop.fill") }.searchAction()
            let title = L10n.text(showsActivity ? "Hide Details" : "Show Details")
            Button { withAnimation(.smooth(duration: 0.25)) { showsActivity.toggle() } } label: {
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(showsActivity ? 180 : 0))
            }
            .searchAction()
            .accessibilityLabel(title).help(title)
        } else if model.completed < model.total {
            Button { model.resume(config: config) } label: { searchActionLabel(L10n.text("Continue search"), symbol: "arrow.clockwise") }.searchAction()
        }
        // Once the sources have answered: sorting half the answers would leave the rest out of order.
        // In every view of the results (by title, by source, one source): the row keeps the same buttons, so the
        // header doesn't change height as the view does.
        if SearchAISort.isAvailable, model.total > 0, !model.busy || aiTask != nil {
            aiSortButton
        }
        if !model.failures.isEmpty || !model.paused.isEmpty {
            Button { showFailures = true } label: {
                Label {
                    Text(L10n.text("%lld unavailable", model.failures.count + model.paused.count))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
                }
            }.searchAction()
        }
    }

    /// The buttons a search always shows: which sources it asks and how the results are drawn — on the TV, its two
    /// toggles instead of the view options.
    @ViewBuilder private func searchSteadyActions(_ config: Subscription) -> some View {
        #if !os(tvOS)
        limitedSourcesButton
        viewOptions
        #else
        // The TV has no list layout: its view choice is this one toggle.
        Button { showBySource(!bySource) } label: { searchActionLabel(L10n.text("By Source"), symbol: "square.stack") }
            .searchAction(selected: bySource)
            .accessibilityAddTraits(bySource ? .isSelected : [])
        Button { exactTitles.toggle() } label: { searchActionLabel(L10n.text("Exact Titles"), symbol: "text.magnifyingglass") }
            .searchAction(selected: exactTitles)
            .accessibilityAddTraits(exactTitles ? .isSelected : [])
        Button { sortsByQuality.toggle() } label: { searchActionLabel(L10n.text("Sort by Quality"), symbol: "arrow.up.arrow.down") }
            .searchAction(selected: sortsByQuality)
            .accessibilityAddTraits(sortsByQuality ? .isSelected : [])
        Button { editingSearchSources = true } label: { searchActionLabel(L10n.text("Sources to Search"), symbol: "checklist") }
            .searchAction(selected: store.searchSources.isLimited)
        #endif
        // #3307: a chosen chip usually only filters the results while every source is asked anyway. This makes
        // the choice the whole search — a page of a few hundred answers in the time of one. Searching again at
        // once applies it; the restriction persists, and every source comes back with one tap of the button.
        // #3400: a funnel that was disabled until a chip was picked looked broken and gave no hint how to filter.
        // Make it a menu that picks the source itself: choose one to ask only that source, or All Sources to ask
        // everyone again. The chip strip stays as the quick filter over the results already on the page.
        // Its own view, redrawn only when its list or its tick changes (#3759, #3570).
        SearchScopeMenu(sources: sourceItems.compactMap { item in
            guard let site = item.site, store.searchSources.includes(site, origin: config.origin) else { return nil }
            return .init(id: item.id, name: item.name)
        },
                        chosen: restrictsToSource && !model.searchesAcrossSources ? model.selectedSource : nil) { id in
            model.select(id)
            restrictsToSource = id != nil
            // A running search of the same words went on asking every source: the choice only filtered it.
            if model.busy { model.stop() }
            submit(config)
        }
        .equatable()
    }

    #if !os(tvOS)
    /// Lit while Sources to Search leaves sources out (a whitelist or a blacklist), as the TV's Sources to Search pill
    /// is; it opens the same page. It took the place of a line under the summary that said so with a Change link
    /// (owner, 12-14). With every source searched there's nothing to tell, so it isn't drawn: Sources to Search stays
    /// in View Options and in a source chip's menu.
    @ViewBuilder private var limitedSourcesButton: some View {
        if store.searchSources.isLimited {
            let title = L10n.text("Search is limited to the sources you chose.")
            Button { editingSearchSources = true } label: {
                MenuIcon.image("checklist")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 16)
            }
            .searchAction(selected: true)
            .accessibilityLabel(L10n.text("Sources to Search"))
            .accessibilityValue(title)
            .help(title)
            .accessibilityIdentifier("search.sources.limited")
        }
    }

    /// View Options, as in Files and Photos: grid or list, and one card per work or each source's own results.
    /// The symbol shows the layout in use.
    private var viewOptions: some View {
        let viewTitle = L10n.text("View Options")
        return Menu {
            Picker(selection: Binding(get: { showsList }, set: { list in withAnimation(.smooth(duration: 0.35)) { showsList = list } })) {
                Label(L10n.text("Show as Grid"), menuIcon: "square.grid.2x2").tag(false)
                Label(L10n.text("Show as List"), menuIcon: "list.bullet").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            Picker(selection: Binding(get: { bySource }, set: showBySource)) {
                Label(L10n.text("By Title"), menuIcon: "square.stack").tag(false)
                Label(L10n.text("By Source"), menuIcon: "server.rack").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            Picker(selection: $exactTitles) {
                Label(L10n.text("Fuzzy Match"), menuIcon: "text.magnifyingglass").tag(false)
                Label(L10n.text("Exact Titles"), menuIcon: "equal.circle").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            // A submenu that shows the order in use, as Sort By does in Files.
            Picker(selection: $sortsByQuality) {
                Label(L10n.text("Default"), menuIcon: "list.number").tag(false)
                Label(L10n.text("Quality"), menuIcon: "tv").tag(true)
            } label: {
                Label(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("search.sort")
            Divider()
            Button { editingSearchSources = true } label: { Label(L10n.text("Sources to Search"), menuIcon: "checklist") }
                .accessibilityIdentifier("search.sources.open")
            SearchWidthMenu()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: showsList ? "list.bullet" : "square.grid.2x2")
                    .font(.footnote.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .frame(minWidth: 16)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .searchAction()
        .fixedSize()
        .accessibilityLabel(viewTitle).help(viewTitle)
        .accessibilityIdentifier("search.layout")
    }
    #endif

    @ViewBuilder private func resultLinks(_ cards: [SearchCard], _ config: Subscription) -> some View {
        ForEach(cards) { card in
            RouteLink {
                // A work several sources have opens the list of them; a single copy opens as before.
                if card.posters.count > 1 {
                    SearchWorkSourcesView(card: card, config: config).onAppear { rememberQuery() }
                } else {
                    CatalogDestination(video: card.best.video, client: CatalogClient(site: card.best.site, origin: config.origin, jarURL: config.spiderURL))
                        .onAppear { rememberQuery() }
                }
            } label: {
                if listed { searchRow(card) } else { searchPoster(card) }
            }
            .cardButton().id(card.id)
        #if os(tvOS)
        .remoteVideo(card.best.video, CatalogClient(site: card.best.site, origin: config.origin, jarURL: config.spiderURL))
        #endif
        }
    }

    private var listed: Bool {
        #if os(tvOS)
        false
        #else
        showsList
        #endif
    }

    /// Rows side by side where they fit: one column on a phone, two or three on an iPad or a Mac window.
    private static let rowColumns = [GridItem(.adaptive(minimum: 320), spacing: Layout.gridSpacing, alignment: .top)]

    /// A small cover beside the whole title (up to three lines), what the source says of it, and the source.
    private func searchRow(_ card: SearchCard) -> some View {
        let video = card.best.video
        let detail = [card.year ?? video.year, video.category?.split(separator: ",").first.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: 64, height: 96)
                .overlay { PosterImage(url: card.cover.poster, headers: card.cover.posterHeaders) }
                .posterClip(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(3).multilineTextAlignment(.leading)
                if !video.remarks.isEmpty {
                    Text(video.remarks).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(card.caption(withYear: false)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        // A plain fill, not glass: a long list of results would otherwise draw a glass layer per row.
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func searchPoster(_ card: SearchCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let key = coverKey, listed = displayed.cards.count, covers = covers
            PosterCard(name: card.title, poster: card.cover.poster, headers: card.cover.posterHeaders, remarks: card.best.video.remarks,
                       shape: resultShape) { aspect in covers.add(aspect, id: card.id, listed: listed, key: key) }
            Text(card.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
        }
    }

    #if !os(tvOS)
    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            let typed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                // Past searches that hold what is typed, then the titles it may be: "xyj" offers 西游记 (#1737, #2263).
                let past = Array(history.filter { $0.localizedCaseInsensitiveContains(typed) }.prefix(4))
                let titles = suggested.filter { !past.contains($0) }
                if !past.isEmpty || !titles.isEmpty {
                    queryList(past.map { ($0, "clock.arrow.circlepath") } + titles.map { ($0, "magnifyingglass") }, removable: false)
                }
            } else {
                // Which sources a search asks could only be chosen once results were on the page, so with
                // many sources the first search was always the slow one (#6589). Offer it here, before one.
                Button { editingSearchSources = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "checklist").font(.body).foregroundStyle(.secondary).frame(width: 24)
                        Text(L10n.text("Sources to Search")).font(.body)
                        Spacer(minLength: 0)
                        Text(store.searchSources.isLimited ? L10n.text("Limited") : L10n.text("All Sources"))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 18).frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                // Not while the chart is turned off: its "Show Trending Searches" row stands in its place, and the chart
                // isn't fetched then, so after a relaunch this placeholder came up above that row while the same
                // page right after hiding the chart showed the row alone (#4061).
                if history.isEmpty && trending.isEmpty && !trendingOff {
                    VStack(spacing: 14) {
                        Image(systemName: "magnifyingglass").font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary)
                        Text(L10n.text("Search all available sources in your subscription.")).font(.title3.weight(.medium)).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.top, 80)
                }
                if !history.isEmpty {
                    HStack {
                        Text(L10n.text("Recent Searches")).font(.title3.weight(.bold))
                        Spacer()
                        Button(L10n.text("Clear")) { historyData = Data() }.buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(minHeight: 44)
                    }
                    queryList(history.map { ($0, "clock.arrow.circlepath") }, removable: true)
                }
                // What people are watching now (#1110), under the viewer's own searches. The viewer can turn it
                // off here and ask for it back in the same place (#3556).
                if !trendingOff, !trending.isEmpty {
                    HStack {
                        Text(L10n.text("Trending Searches")).font(.title3.weight(.bold))
                        Spacer()
                        Button { trendingOff = true } label: { Image(systemName: "eye.slash") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).frame(minHeight: 44).padding(.leading, 12)
                            .accessibilityLabel(L10n.text("Hide Trending Searches"))
                    }
                    .padding(.top, history.isEmpty ? 0 : 16)
                    queryList(trending.enumerated().map { (index, title) in (title, "\(index + 1).circle") }, removable: false)
                }
                if trendingOff {
                    Button {
                        trendingOff = false
                        // The chart was never fetched while it was hidden, and coming back here doesn't change the
                        // draft, so the task that loads it doesn't run again. Ask for it here, or the row shows
                        // nothing underneath it.
                        if trending.isEmpty { Task { trending = await SearchSuggestions.trending() } }
                    } label: { Label(L10n.text("Show Trending Searches"), systemImage: "eye") }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, history.isEmpty ? 0 : 16)
                }
            }
        }
    }

    /// Searches to run with a tap: the recent ones (removable), suggestions, the chart.
    private func queryList(_ items: [(text: String, symbol: String)], removable: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.text) { index, item in
                HStack(spacing: 0) {
                    Button { useHistory(item.text) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.symbol).font(.body).foregroundStyle(.secondary).frame(width: 24)
                            Text(item.text).font(.body).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 18).padding(.trailing, removable ? 0 : 18).frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if removable {
                        Button { removeSearch(item.text) } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .frame(width: 36, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 18)
                        .accessibilityLabel(L10n.text("Remove"))
                    }
                }
                if index < items.count - 1 { Divider().padding(.leading, 56) }
            }
        }
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
    #endif

    private func pauseNote(_ site: Site) -> String {
        guard let until = store.subscription.flatMap({ SourceHealth.shared.pausedUntil(site, origin: $0.origin) }) else {
            return L10n.text("Skipped after repeated failures")
        }
        return L10n.text("Skipped after repeated failures; back in search at %@", until.formatted(date: .omitted, time: .shortened))
    }

    private var failureDetails: some View {
        #if os(tvOS)
        tvFailureDetails
        #else
        NavigationStack {
            List {
                ForEach(model.failures) { result in
                    VStack(alignment: .leading, spacing: 6) {
                        let health = store.health(of: result.site)
                        HStack(spacing: 6) { Text(result.site.name).font(.headline); SourceHealthDot(status: health) }
                        Text(result.error ?? "").font(.caption).foregroundStyle(.secondary)
                        if health == .failing { Text(health.summary).font(.caption).foregroundStyle(Brand.rose) }
                    }
                }
                // Sources this search left out for failing; the retry below asks them too.
                ForEach(model.paused) { site in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) { Text(site.name).font(.headline); SourceHealthDot(status: .failing) }
                        Text(pauseNote(site)).font(.caption).foregroundStyle(Brand.rose)
                    }
                }
                // One tap takes the sources listed here out of Global Search, and asks the words on screen again
                // without them, rather than leaving the viewer to untick them one by one (#6284).
                Section {
                    Button { leaveOutUnavailableSources() } label: {
                        Label(L10n.text("Don't Search These Sources"), systemImage: "minus.circle")
                    }
                    .accessibilityIdentifier("search.failures.leaveOut")
                }
            }
            .screenTitle(L10n.text("Unavailable Sources"))
            .screenBackdrop()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showFailures = false } }
                ToolbarItem(placement: .primaryAction) {
                    Button(L10n.text("Retry failed sources")) { retryFailedSources() }
                        .disabled(model.failures.isEmpty && model.paused.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 380)
        #endif
        #endif
    }

    /// Asks the sources that failed, and those left out for failing, again.
    private func retryFailedSources() {
        if let config = store.subscription { model.resume(config: config, retryFailures: true) }
        showFailures = false
    }

    #if os(tvOS)
    /// Unavailable Sources on the TV, laid out like Sources to Search: what happened and the two ways out on the left,
    /// the sources on the right under what went wrong with them, the most common reason first, so forty sources timing
    /// out read as one reason rather than the same line under every name. Every row takes focus: the List's rows were
    /// text only, focus had nowhere to go but the buttons, and the remote couldn't scroll past the first few (tg 36108).
    private var tvFailureDetails: some View {
        let groups = SearchFailureGroup.make(model.failures)
        return SearchTVColumns {
            VStack(alignment: .leading, spacing: 16) {
                SearchTVHeading(symbol: "exclamationmark.triangle", title: L10n.text("Unavailable Sources"),
                                note: model.failures.isEmpty ? nil
                                    : L10n.text("%lld of %lld sources didn't respond, so results may be incomplete.",
                                                model.failures.count, model.total))
                VStack(alignment: .leading, spacing: 4) {
                    Button { retryFailedSources() } label: {
                        tvFailureAction(L10n.text("Retry failed sources"), symbol: "arrow.clockwise")
                    }
                    .glassRow()
                    .accessibilityIdentifier("search.failures.retry")
                    // One press takes every source listed out of Global Search and asks the words on screen again
                    // without them, rather than leaving the viewer to untick them one by one (#6284).
                    Button { leaveOutUnavailableSources() } label: {
                        tvFailureAction(L10n.text("Don't Search These Sources"), symbol: "minus.circle")
                    }
                    .glassRow()
                    .accessibilityIdentifier("search.failures.leaveOut")
                }
                // The buttons' text lines up with the column; their glass reaches into the gutter.
                .padding(.leading, -28)
                .padding(.top, 30)
            }
        } rows: {
            ForEach(groups) { group in
                tvFailureGroup(group.reason, count: group.results.count) {
                    ForEach(group.results) { result in
                        let health = store.health(of: result.site)
                        TVSettingsRowLabel(title: result.site.name, detail: health == .failing ? health.summary : nil) {
                            SourceHealthDot(status: health)
                        }
                        .modifier(TVReadOnlyRow())
                    }
                }
            }
            // Sources this search left out for failing; Retry asks them too.
            if !model.paused.isEmpty {
                tvFailureGroup(L10n.text("Skipped after repeated failures"), count: model.paused.count) {
                    ForEach(model.paused) { site in
                        TVSettingsRowLabel(title: site.name, detail: pauseNote(site)) { SourceHealthDot(status: .failing) }
                            .modifier(TVReadOnlyRow())
                    }
                }
            }
        }
        .padding(.leading, 64)
        .padding(.trailing, 24)
        .frame(width: 1240, height: 800)
        .screenBackdrop()
    }

    private func tvFailureAction(_ title: String, symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 26, weight: .semibold)).frame(width: 32)
            Text(title).font(.system(size: 27, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A reason and how many sources it took out, over their rows.
    private func tvFailureGroup<Rows: View>(_ reason: String, count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(reason).font(.system(size: 31, weight: .semibold)).lineLimit(2)
                Text(verbatim: "\(count)").font(.system(size: 24)).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, 28)
            .padding(.bottom, 8)
            rows()
        }
    }
    #endif

    /// Takes every source the sheet lists out of Global Search and asks the words on screen again: the fresh run
    /// reads the new scope through `leftOutOfSearch`, so the excluded sources neither answer nor show (#6284).
    private func leaveOutUnavailableSources() {
        guard let config = store.subscription else { return }
        store.searchSources.set(model.failures.map(\.site) + model.paused, origin: config.origin, included: false)
        showFailures = false
        resubmitAfterScopeChange()
    }

    private func useHistory(_ item: String) {
        model.draft = item
        if let config = store.subscription { submit(config) }
    }

    private func removeSearch(_ item: String) {
        historyData = (try? JSONEncoder().encode(history.filter { $0 != item })) ?? historyData
    }

    private func rememberQuery(_ query: String? = nil) {
        let keyword = query ?? model.keyword
        guard !keyword.isEmpty, Incognito.remembers else { return }
        historyData = (try? JSONEncoder().encode(Array(([keyword] + history.filter { $0 != keyword }).prefix(20)))) ?? Data()
    }

    /// A quarter second after typing stops, so a word spelled out key by key on the remote asks once; a newer draft
    /// cancels the wait and the answer.
    private func suggest(_ draft: String) async {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            suggested = []
            #if !os(tvOS)
            if trending.isEmpty, !trendingOff { trending = await SearchSuggestions.trending() }
            #endif
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let titles = await SearchSuggestions.titles(for: typed)
        if !Task.isCancelled { suggested = titles }
    }

    private func submit(_ config: Subscription) {
        let keyword = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        rememberQuery(keyword)
        aiTask?.cancel(); aiTask = nil
        inputFocused = false
        #if os(tvOS)
        entering = false
        #endif
        search(keyword, in: config)
    }

    /// Changing which sources Global Search asks must re-run the words already on screen with the new scope (#6399).
    /// Done in the sheet's `onDismiss` only when the scope actually changed, so opening and closing it with no edit
    /// leaves the current results (and their scroll position) alone.
    private func resubmitIfScopeChanged() {
        guard store.searchSources.revision != scopeRevisionAtOpen else { return }
        resubmitAfterScopeChange()
    }

    /// Stops a run in flight and asks the words on screen again: `model.search` re-reads the scope through
    /// `leftOutOfSearch`, so the fresh run asks exactly the newly ticked sources and drops the unticked ones.
    private func resubmitAfterScopeChange() {
        if restrictsToSource {
            restrictsToSource = false
            model.select(nil)
        }
        guard !model.keyword.isEmpty, let config = store.subscription else { return }
        let keyword = model.keyword
        aiTask?.cancel(); aiTask = nil
        aiError = nil; aiRanking = nil; othersShownFor = nil
        cardCache.key = nil
        model.stop()
        model.draft = keyword
        search(keyword, in: config)
    }

    private func search(_ keyword: String, in config: Subscription) {
        model.search(keyword, config: config) { [store] site in
            store.leftOutOfSearch(site, origin: config.origin)
        }
    }
}
#if os(tvOS)
/// A row that only shows something, with `GlassRowStyle`'s look: it takes focus so the remote can move down a list of
/// them and the scroll view follows.
private struct TVReadOnlyRow: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 28).padding(.vertical, 12)
            .glassSurface(focused ? .regular.tint(.white.opacity(0.22)).interactive() : .identity, in: Capsule())
            .scaleEffect(focused ? 1.02 : 1, anchor: .leading)
            .animation(.easeOut(duration: 0.15), value: focused)
            .accessibilityElement(children: .combine)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
    }
}
#endif

/// What a running search is doing: overall progress, a time estimate, and one row per
/// source in flight across every runtime and subscribed document. A first search can spend minutes building plugin components, and the
/// summary count alone looks stuck.
private struct SearchActivityList: View {
    let origin: URL
    let sources: [SearchSourceActivity]
    /// The sources still to be asked, next first; they fill the rows the running ones leave.
    let waiting: [Site]
    let completed: Int
    let total: Int
    let runStart: (date: Date, completed: Int)?
    /// The progress bar always shows; the sources being searched fold behind the chevron.
    let showsSources: Bool
    /// Five rows: the sources in flight, then the next ones in line. Each runtime asks at most four at a time, so
    /// in flight alone there were often only four.
    private let limit = 5
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let active = Array(sources.prefix(limit))
            let next = Array(waiting.prefix(limit - active.count))
            // The list keeps the height of all its rows until the search ends. A source that answers leaves its row a
            // moment before the next one starts, and the chips and results under the list jumped up and back each time.
            let blank = max(0, min(limit, total) - active.count - next.count)
            let snapshots = Dictionary(active.compactMap { item in
                PluginPreparation.snapshot(site: item.site, origin: item.site.origin(or: origin)).map { (item.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    #if os(tvOS)
                    SearchProgressBar(fraction: Double(completed) / Double(max(total, 1)))
                    #else
                    ProgressView(value: Double(completed), total: Double(max(total, 1)))
                        .progressViewStyle(.linear).tint(Brand.accent)
                    #endif
                    if let remaining = remaining(at: timeline.date) {
                        Text(remaining).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    if let runStart {
                        Text(Duration.seconds(max(0, Int(timeline.date.timeIntervalSince(runStart.date))))
                                .formatted(.time(pattern: .minuteSecond)))
                            .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                }
                if snapshots.values.contains(where: { $0.stage == .converting || $0.converted > 0 }) {
                    Label(L10n.text("Preparing plugins for first use. Later searches are much faster."), systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
                if showsSources {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(active) { item in
                            GridRow {
                                Text(item.site.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(.primary)
                                Text(snapshots[item.id].map(status) ?? L10n.text("Searching…")).foregroundStyle(.secondary).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Duration.seconds(max(0, Int(timeline.date.timeIntervalSince(item.started))))
                                        .formatted(.time(pattern: .minuteSecond)))
                                    .monospacedDigit().foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                            }
                        }
                        ForEach(next) { site in
                            GridRow {
                                Text(site.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(.primary)
                                Text(L10n.text("Waiting")).foregroundStyle(.tertiary).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(verbatim: "")
                            }
                        }
                        ForEach(0..<blank, id: \.self) { _ in
                            GridRow { Text(verbatim: " ").hidden() }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
            .animation(.smooth(duration: 0.25), value: active.map(\.id) + next.map(\.id))
        }
    }
    /// While searching, the plugin's "loading" stage is the search itself.
    private func status(_ snapshot: PluginPreparation.Snapshot) -> String {
        let title = snapshot.stage == .loading ? L10n.text("Searching…") : snapshot.stage.title
        return snapshot.detail.map { "\(title) · \($0)" } ?? title
    }
    /// Extrapolates this run's finishing rate; hidden until a few sources have answered.
    private func remaining(at now: Date) -> String? {
        guard let runStart, total > completed else { return nil }
        let done = completed - runStart.completed
        let elapsed = now.timeIntervalSince(runStart.date)
        guard done >= 3, elapsed >= 20 else { return nil }
        let minutes = Int((elapsed / Double(done) * Double(total - completed) / 60).rounded(.up))
        return minutes <= 1 ? L10n.text("Less than a minute left") : L10n.text("About %lld min left", minutes)
    }
}

#if os(tvOS)
/// The search's progress, drawn rather than a linear `ProgressView`. On tvOS that is a UIProgressView, and setting
/// its progress makes UIKit's accessibility ask SwiftUI for the focused element in the middle of a view update.
/// With the remote moving through the results as sources answer, AttributeGraph then loops on the cycle with the
/// main thread at 100%, and the app freezes until it is quit (#325).
private struct SearchProgressBar: View {
    let fraction: Double
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Brand.accent).frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}
#endif

#if !os(tvOS)
private struct QuietPillStyle: ButtonStyle {
    /// On (✨ AI Sort while it orders the results): drawn as a selected source chip.
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(selected ? Brand.onAccent : Color.primary)
            .padding(.horizontal, 12).frame(height: SourceStrip.controlSize - 2)
            // Liquid Glass where the system draws it, as the source chips under them.
            .glassOrFill(selected ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive(),
                         selected ? Brand.accent : Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07), in: Capsule())
            .animation(.smooth(duration: 0.2), value: selected)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
#endif

private extension View {
    @ViewBuilder func searchAction(selected: Bool = false) -> some View {
        #if os(tvOS)
        glassPill(selected: selected)
        #else
        buttonStyle(QuietPillStyle(selected: selected))
        #endif
    }
}

/// The current Watch Now catalog survives navigation and changes to the tab layout.
@MainActor @Observable final class WatchNowState {
    enum Tab: Hashable {
        case recommendations, category(String)
    }

    struct CategoryRequest: Hashable {
        let sourceRequest: RecommendationRequestID
        let category: String
        let filters: [String: String]
    }

    struct Location: Hashable {
        let source: RecommendationRequestID
        let tab: Tab
        let filters: [String: String]
    }

    // Viewport updates must not invalidate the grid on every scroll.
    @ObservationIgnored private var positions: [Location: String] = [:]
    @ObservationIgnored private var choices: [RecommendationRequestID: (Tab?, [String: String]?)] = [:]
    @ObservationIgnored private var filterChoices: [RecommendationRequestID: [Tab: [String: String]]] = [:]

    func remember(_ id: String, at location: Location) {
        if positions.count >= 32, positions[location] == nil, let oldest = positions.keys.first {
            positions[oldest] = nil
        }
        positions[location] = id
    }

    func position(at location: Location) -> String? { positions[location] }

    func select(_ tab: Tab?, leaving current: Tab?) {
        if let sourceRequestID {
            if let current { filterChoices[sourceRequestID, default: [:]][current] = filters }
            filters = tab.flatMap { filterChoices[sourceRequestID]?[$0] }
        }
        selection = tab
    }

    private struct CachedCategory {
        let browser: CatalogBrowser
        let expires: ContinuousClock.Instant
        let isBilibili: Bool
    }

    var settled = false
    var selection: Tab?
    var filters: [String: String]?
    private(set) var sourceRequestID: RecommendationRequestID?
    private var categoryRequest: CategoryRequest?
    private var browser: CatalogBrowser?
    @ObservationIgnored private var cachedCategories: [CategoryRequest: CachedCategory] = [:]
    @ObservationIgnored private var source: (client: CatalogClient, subscriptionDate: Date)?
    @ObservationIgnored private var sourceTask: Task<Void, Never>?
    @ObservationIgnored private var categoryTask: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false

    func loadSource(_ client: CatalogClient?, subscriptionDate: Date, requestID: RecommendationRequestID, model: RecommendationModel) {
        guard sourceRequestID != requestID else { return }
        if let previous = sourceRequestID {
            if choices.count >= 12, choices[previous] == nil, let evicted = choices.keys.first {
                choices[evicted] = nil
                filterChoices[evicted] = nil
            }
            choices[previous] = (selection, filters)
        }
        sourceRequestID = requestID
        sourceTask?.cancel()
        loadCategory(nil)

        selection = choices[requestID]?.0
        filters = choices[requestID]?.1
        source = client.map { ($0, subscriptionDate) }
        guard let client else { model.reset(); return }

        sourceTask = Task { await model.load(client: client, subscriptionDate: subscriptionDate) }
    }

    func browser(for request: CategoryRequest?) -> CatalogBrowser? {
        guard let request else { return nil }
        return request == categoryRequest ? browser : cachedCategories[request]?.browser
    }

    func loadCategory(_ request: CategoryRequest?, force: Bool = false) {
        if let request, request.sourceRequest != sourceRequestID { return }
        guard force || categoryRequest != request else { return }
        categoryRequest = request
        categoryTask?.cancel()
        categoryTask = nil
        if browser?.loadingMore == true { browser?.cancel() }
        guard let request, let client = source?.client else {
            browser = nil
            return
        }
        let cached = cachedCategories[request]
        if !force, let cached, cached.expires > .now {
            browser = cached.browser
            return
        }

        // Keep the visible pages until a replacement has actually arrived.
        let next = CatalogBrowser()
        let previous = cached?.browser
        browser = previous ?? next
        categoryTask = Task {
            await next.load(.list(category: request.category, query: "", page: 1, filters: request.filters),
                            client: client, forceRefresh: force)
            guard !Task.isCancelled, categoryRequest == request, next.loaded, next.error == nil else { return }
            // Keep appended pages while the viewer is browsing deep in the list.
            if force || (previous?.page ?? 1) <= 1 { browser = next }
            guard let browser else { return }
            // Keep successful lists, including their appended pages, as long as the recommendation home.
            cachedCategories[request] = CachedCategory(browser: browser, expires: .now.advanced(by: .seconds(600)),
                                                       isBilibili: client.site.isBilibili)
            if cachedCategories.count > 8, let oldest = cachedCategories.min(by: { $0.value.expires < $1.value.expires }) {
                cachedCategories[oldest.key] = nil
            }
        }
    }

    func loadMore(in browser: CatalogBrowser) async {
        guard self.browser === browser, let client = source?.client else { return }
        await browser.loadMore(client: client)
    }

    func refreshWatchLater() {
        let watchLater = BilibiliAPI.watchLaterCategory
        cachedCategories = cachedCategories.filter { !$0.value.isBilibili || $0.key.category != watchLater }
        if source?.client.site.isBilibili == true, categoryRequest?.category == watchLater {
            loadCategory(categoryRequest, force: true)
        }
    }

    func refresh(model: RecommendationModel) async {
        guard let source, !model.busy, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }

        sourceTask?.cancel()
        let task = Task { await model.load(client: source.client, subscriptionDate: source.subscriptionDate, force: true) }
        sourceTask = task
        cachedCategories = cachedCategories.filter { $0.key.sourceRequest != sourceRequestID || $0.key == categoryRequest }
        loadCategory(categoryRequest, force: true)
        let categoryRefresh = categoryTask
        await task.value
        await categoryRefresh?.value
    }

    func cancel() {
        sourceTask?.cancel()
        loadCategory(nil)
    }
}

/// Remember a visible title rather than a pixel offset, so changing columns still lands on the same row.
private struct WatchNowGridMemory: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.watchNowReader) private var reader
    #if os(tvOS)
    @Environment(\.watchNowActivity) private var activity
    #endif
    let location: WatchNowState.Location
    let contains: (String) -> Bool

    func body(content: Content) -> some View {
        let saved = store.watchNow.position(at: location)
        content.task(id: location) {
            guard let saved, contains(saved) else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            #if os(tvOS)
            guard !TVRemote.enabled(TVRemote.forget), activity?.restoringRail != true else { return }
            reader?.scrollTo(WatchNowAnchor.item(saved), anchor: .center)
            #else
            reader?.scrollTo(WatchNowAnchor.item(saved), anchor: UnitPoint(x: 0.5, y: 0.22))
            #endif
        }
    }
}

private struct WatchNowTile: ViewModifier {
    @Environment(Store.self) private var store
    let id: String
    let location: WatchNowState.Location
    let video: Video?
    let client: CatalogClient
    var watchLater = false

    func body(content: Content) -> some View {
        content
            .id(WatchNowAnchor.item(id))
            #if os(tvOS)
            .modifier(WatchNowTVTile(id: id, video: video, client: client, watchLater: watchLater, location: location))
            #else
            .onGeometryChange(for: Bool.self) { proxy in
                let frame = proxy.frame(in: .scrollView)
                let line = (proxy.bounds(of: .scrollView)?.height ?? 700) * 0.22
                return frame.minY <= line && frame.maxY > line
            } action: { visible in
                if visible { store.watchNow.remember(id, at: location) }
            }
            #endif
    }
}

struct RecommendationsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    let config: Subscription
    let showsRecommendations: Bool
    #if os(tvOS)
    var posterSize: Binding<WatchNowTVSize>? = nil
    var tvSections: Set<HomeSection>? = nil
    private var posterMin: CGFloat? { posterSize?.wrappedValue.recommendationMin }
    #else
    private var posterMin: CGFloat? { nil }
    #endif
    @AppStorage(RecommendationSourceChoice.defaultsKey) private var sourceKey = ""
    @State private var showsSourcePicker = false
    private typealias Tab = WatchNowState.Tab
    @State private var showsCategoryPicker = false
    @State private var showsFilters = false
    @State private var bilibiliCookie = BilibiliAccount.load().cookie
    #if os(tvOS)
    @FocusState private var focusedControl: WatchNowTVControl?
    #endif
    private var watchNow: WatchNowState { store.watchNow }
    @Environment(\.watchNowReader) private var reader
    private var location: WatchNowState.Location {
        .init(source: requestID, tab: currentTab ?? .recommendations, filters: filters)
    }
    @State private var covers = CoverShapes()
    private var model: RecommendationModel { store.recommendationModel }
    private var sites: [Site] { showsRecommendations ? store.recommendationSites(config) : [] }
    /// Until the user picks a source, default to the first in strategy order, so opening the app
    /// does not start the JVM when a standard API or script source is available. A source paused for
    /// failing (`SourceHealth.paused`) is passed over unless it is the viewer's pick.
    private var site: Site? {
        sites.first(where: { $0.key == sourceKey })
            ?? sites.first(where: { !SourceHealth.shared.paused($0, origin: config.origin) }) ?? sites.first
    }
    private var requestID: RecommendationRequestID { requestID(for: site, in: config) }

    private func requestID(for site: Site?, in config: Subscription) -> RecommendationRequestID {
        RecommendationRequestID(site: site, subscription: config,
                                accountID: site?.isBilibili == true ? bilibiliCookie.hashValue : nil, resets: model.resets)
    }

    private func loadSource(_ site: Site?, in config: Subscription) {
        let client = site.map { CatalogClient(site: $0, origin: config.origin, jarURL: config.spiderURL) }
        watchNow.loadSource(client, subscriptionDate: config.importedAt, requestID: requestID(for: site, in: config), model: model)
    }
    private var loadedSite: Site? {
        guard watchNow.sourceRequestID == requestID, let site, model.site?.key == site.key else { return nil }
        return site
    }
    private var categories: [TVCore.Category] {
        guard loadedSite != nil else { return [] }
        return model.categories.filter { !$0.isRecommendations }
    }
    private var hasRecommendations: Bool { loadedSite != nil && !model.items.isEmpty }
    private var showsBilibiliRecommendations: Bool { loadedSite?.isBilibili == true && hasRecommendations }
    private var defaultTab: Tab? {
        // Only Bilibili shows its recommendations as a chip. For every other source the first
        // visible chip is the first category, so that is what opening the page selects.
        if showsBilibiliRecommendations { return .recommendations }
        if let first = categories.first { return .category(first.id) }
        if hasRecommendations { return .recommendations }
        return nil
    }
    private var currentTab: Tab? {
        switch watchNow.selection {
        case .category(let id) where categories.contains(where: { $0.id == id }): .category(id)
        default: defaultTab
        }
    }
    private var category: TVCore.Category? {
        guard case .category(let id) = currentTab else { return nil }
        return categories.first { $0.id == id }
    }
    private var filters: [String: String] {
        if let selected = watchNow.selection, selected != currentTab {
            return CategoryFilter.initialChoices(category?.filters ?? [])
        }
        return watchNow.filters ?? CategoryFilter.initialChoices(category?.filters ?? [])
    }
    private var showsCategoryPickerButton: Bool {
        categories.count > 7
    }
    private var categoryRequest: WatchNowState.CategoryRequest? {
        guard let category else { return nil }
        return .init(sourceRequest: requestID, category: category.id, filters: filters)
    }

    private func refreshBilibiliAccount() {
        let cookie = BilibiliAccount.load().cookie
        guard cookie != bilibiliCookie else { return }
        bilibiliCookie = cookie
        if site?.isBilibili == true {
            showsFilters = false
            watchNow.selection = nil
            watchNow.filters = nil
        }
    }

    private func sourceNameButton(_ site: Site) -> some View {
        Button { pickSource(site) } label: {
            HStack(spacing: 6) {
                Text(site.name).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            #if !os(tvOS)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
            .contentShape(Capsule())
            #endif
        }
        #if os(tvOS)
        .glassPill()
        .focused($focusedControl, equals: .source)
        #else
        .buttonStyle(.plain)
        .help(L10n.text("Recommendation Source"))
        #endif
        .contextMenu { sourceActions(site) }
        .accessibilityHint(L10n.text("Recommendation Source"))
        .accessibilityIdentifier("recommendations.source")
    }

    private func pickSource(_ current: Site) {
        if let openRoute {
            openRoute(Route { AnyView(SitesView(pick: choose, picked: current.key)) })
        } else {
            showsSourcePicker = true
        }
    }

    /// Save the old source’s browsing choices before switching.
    private func choose(_ candidate: Site) {
        showsFilters = false
        sourceKey = candidate.key
        store.chooseRecommendationSource(candidate.key)
        // Begin the request while the picker closes. The page's task reuses the same request ID.
        if let config = store.subscription,
           let picked = store.recommendationSites(config).first(where: { $0.key == candidate.key }) {
            loadSource(picked, in: config)
        }
    }

    /// Pin only the category strip. Source controls and expanded filters scroll with the page.
    private var grid: some View {
        LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
            #if !os(tvOS)
            if let site { sourceNameButton(site) }
            #endif
            Section {
                if showsFilters, let category, !category.filters.isEmpty {
                    categoryFilterRows(category)
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
                if site != nil, let error = model.error {
                    retryRow(error, returnsToSource: true) { Task { await watchNow.refresh(model: model) } }
                }
                sourceContent
            } header: {
                if !categories.isEmpty || showsBilibiliRecommendations {
                    categoryChips.tvFocusSection()
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
        // A pinned header is already at the viewport edge. Scroll to its stationary container.
        .id(WatchNowAnchor.categories)
    }

    #if os(tvOS)
    private var defaultFocusTarget: WatchNowTVControl? {
        site == nil ? nil : .source
    }
    #endif

    private func retryRow(_ error: String, returnsToSource: Bool = false, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 16) {
            #if os(tvOS)
            if returnsToSource, TVBack.usesFloatingSidebar { TVSidebarLabelSpace(section: .home) }
            #endif
            VStack(alignment: .leading, spacing: 16) {
                Text(error).foregroundStyle(.secondary)
                #if os(tvOS)
                if returnsToSource {
                    Button(L10n.text("Retry"), action: retry)
                        .focused($focusedControl, equals: .retry)
                        .onMoveCommand { direction in
                            if direction == .up { focusedControl = .source }
                        }
                } else {
                    Button(L10n.text("Retry"), action: retry)
                }
                #else
                Button(L10n.text("Retry"), action: retry)
                #endif
            }
        }
        #if os(tvOS)
        // A remote move from any column above or below should reach Retry.
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        #endif
    }

    private func posterRemarks(_ remarks: String) -> String {
        remarks
            .replacingOccurrences(of: #"^\s*更新至[\s:：]*"#, with: "更新", options: .regularExpression)
            .replacingOccurrences(of: #"^更新\s*(第?)\s*(\d+)\s*集"#, with: "更新$1$2集", options: .regularExpression)
    }

    @ViewBuilder private var sourceContent: some View {
        if showsRecommendations {
            if model.busy, currentTab == nil, let site {
                WatchNowPlaceholder {
                    LoadingCard { .source(site, origin: config.origin, title: L10n.text("Loading recommendations…")) }
                    PosterSkeletonGrid()
                }
            }
            if let category, let loadedSite {
                categoryContent(loadedSite, category: category.id)
            } else if currentTab == nil, !model.busy, site == nil || (loadedSite != nil && model.error == nil) {
                Text(L10n.text("This source has no recommendations. Choose another source or use Global Search."))
                    .foregroundStyle(.secondary)
            }
            if currentTab == .recommendations, let loadedSite {
                if (loadedSite.raw["indexs"]?.int ?? 0) == 1 {
                    Text(L10n.text("Choose a title to find it across your sources.")).font(.subheadline).foregroundStyle(.secondary)
                }
                let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
                let firstVideoID = model.items.first.flatMap { item -> String? in
                    if case .detail(let video) = item.destination { return video.id }
                    return nil
                }
                let shape = loadedSite.coverRatio ?? covers.sampled ?? CoverShape.poster
                let location = location
                SourceCatalogGrid(site: loadedSite, firstVideoID: firstVideoID, shape: shape, posterMin: posterMin) { landscape in
                    ForEach(model.items) { item in
                        let cover = PosterCard(recommendation: item, remarks: posterRemarks(item.remarks), shape: shape, measured: measure(item.id, listed: model.items.count))
                        switch item.destination {
                        case .search(let keyword):
                            Button { store.searchVideos(keyword) } label: { cover }.cardButton()
                                .modifier(WatchNowTile(id: item.id, location: location, video: nil, client: client))
                        case .detail(let video):
                            CatalogVideoCard(video: video, client: client, landscape: landscape, remarks: posterRemarks(video.remarks), shape: shape, measured: measure(item.id, listed: model.items.count))
                                .modifier(WatchNowTile(id: item.id, location: location, video: video, client: client))
                        }
                    }
                }
                .modifier(WatchNowGridMemory(location: location) { id in model.items.contains { $0.id == id } })
                .levelsPosterTitles()
                .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .tvFocusSection()
            }
        }
    }

    var body: some View {
        let requestID = requestID
        let categoryRequest = categoryRequest
        let site = site

        return Group {
            #if os(tvOS)
            if let tvSections, let posterSize {
                WatchNowTVPage(config: config, sections: tvSections, posterSize: posterSize,
                               currentTab: categories.isEmpty && !showsBilibiliRecommendations ? nil : currentTab,
                               controlFocus: $focusedControl) {
                    if let site { sourceNameButton(site) }
                } recommendations: {
                    grid
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if let site { sourceNameButton(site).focusSection() }
                    grid
                }
            }
            #else
            grid
            #endif
        }
        #if os(tvOS)
        // When no catalog is available, moving into the page should land on the source selector.
        .defaultFocus($focusedControl, defaultFocusTarget)
        #endif
        .onAppear(perform: refreshBilibiliAccount)
        .onChange(of: category?.id) { _, _ in showsFilters = false }
        .onChange(of: currentTab) { old, new in
            guard old != nil, new != nil else { return }
            reader?.scrollTo(WatchNowAnchor.categories, anchor: .top)
        }
        .onReceive(NotificationCenter.default.publisher(for: BilibiliAccount.changed).receive(on: RunLoop.main)) { _ in
            refreshBilibiliAccount()
        }
        .task(id: requestID) {
            #if DEBUG && os(tvOS)
            // `-qaSourcePicker 1` opens the recommendation source picker, for screenshots.
            if UserDefaults.standard.bool(forKey: "qaSourcePicker"), site != nil { showsSourcePicker = true }
            #endif
            guard showsRecommendations, !Task.isCancelled, requestID == self.requestID else { return }
            loadSource(site, in: config)
        }
        .task(id: categoryRequest) {
            guard !Task.isCancelled else { return }
            watchNow.loadCategory(categoryRequest)
        }
        .sheet(isPresented: $showsSourcePicker) {
            if let site {
                NavigationStack { SitesView(pick: choose, picked: site.key) }
                #if os(tvOS)
                .frame(width: 1100, height: 800)
                #endif
            }
        }
        .sheet(isPresented: $showsCategoryPicker) {
            RecommendationCategoryPicker(
                categories: categories,
                selection: category?.id,
                choose: selectCategory
            )
        }
    }

    /// A long press on the source name opens actions for the current recommendation source.
    @ViewBuilder private func sourceActions(_ candidate: Site) -> some View {
        HideSourceButton(site: candidate, origin: config.origin)
        WatchNowRowButton(site: candidate, origin: config.origin)
        Button { store.section = .sites } label: { Label(L10n.text("Manage Sources"), systemImage: AppSection.sites.icon) }
    }

    private var categoryChips: some View {
        Group {
            if showsCategoryPickerButton {
                HStack(spacing: 10) {
                    categoryStrip
                        #if os(tvOS)
                        .clipped()
                        #endif
                        .frame(maxWidth: .infinity, alignment: .leading)
                    let title = L10n.text("All Categories")
                    Button { showsCategoryPicker = true } label: {
                        Label(title, systemImage: "list.bullet").labelStyle(.iconOnly)
                    }
                    .controlButton()
                    .accessibilityLabel(title).help(title)
                    .accessibilityIdentifier("recommendations.categories.open")
                }
            } else {
                categoryStrip
            }
        }
    }

    private var categoryStrip: some View {
        ScrollViewReader { proxy in
            ChipRow {
                HStack(spacing: 8) {
                    if showsBilibiliRecommendations {
                        tabChip(.recommendations, title: L10n.text("Recommendations"))
                            .accessibilityIdentifier("recommendations.category.bilibili-home")
                            .id(Tab.recommendations)
                    }
                    ForEach(categories) { item in
                        tabChip(.category(item.id), title: ContentText.display(item.name))
                            .accessibilityIdentifier("recommendations.category." + item.id)
                            .id(item.id)
                    }
                }.padding(.vertical, 4)
            }
            .onChange(of: currentTab, initial: true) { _, tab in
                if case .category(let id) = tab { proxy.scrollTo(id) }
                if tab == .recommendations && showsBilibiliRecommendations { proxy.scrollTo(Tab.recommendations) }
            }
        }
    }

    private func categoryFilterRows(_ category: TVCore.Category) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(category.filters) { filter in
                let current = filters[filter.key] ?? filter.initial
                ChipRow {
                    HStack(spacing: 8) {
                        ForEach(filter.options, id: \.value) { option in
                            let selected = option.value == current
                            Chip(title: option.name, selected: selected) {
                                guard !selected else { return }
                                var next = filters
                                next[filter.key] = option.value
                                watchNow.filters = next
                            }
                            .accessibilityLabel("\(filter.name)：\(option.name)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("recommendations.filter.\(filter.key).\(option.value)")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .tvFocusSection()
    }

    private func selectTab(_ tab: Tab) {
        if tab == currentTab {
            if case .category = tab, let category, !category.filters.isEmpty {
                withAnimation(.smooth(duration: 0.2)) { showsFilters.toggle() }
                return
            }
            guard tab != defaultTab else { return }
            showsFilters = false
            watchNow.select(defaultTab, leaving: currentTab)
        } else {
            showsFilters = false
            watchNow.select(tab, leaving: currentTab)
        }
    }

    /// The shown list, for `covers` (#3622): the source's picks or one of its categories.
    private var coverKey: String { [config.origin.absoluteString, site?.key ?? "", category?.id ?? ""].joined(separator: "\u{1}") }
    /// A category's cover shape: what the source gives it, its answer or itself, else what its first covers showed.
    private func categoryShape(_ loadedSite: Site, category: String, browser: CatalogBrowser) -> Double {
        let given = model.categories.first { $0.id == category }?.coverRatio
        return given ?? browser.coverRatio ?? loadedSite.coverRatio ?? covers.sampled ?? CoverShape.poster
    }
    private func measure(_ id: String, listed: Int) -> (Double) -> Void {
        let key = coverKey, covers = covers
        return { aspect in covers.add(aspect, id: id, listed: listed, key: key) }
    }

    private func selectCategory(_ id: String) {
        showsFilters = false
        let tab = Tab.category(id)
        guard watchNow.selection != tab else { return }
        watchNow.select(tab, leaving: currentTab)
    }

    @ViewBuilder private func tabChip(_ tab: Tab, title: String) -> some View {
        let chip = Chip(title: title, selected: tab == currentTab) { selectTab(tab) }
        #if os(tvOS)
        chip.focused($focusedControl, equals: .category(tab)).onMoveCommand { direction in
            if direction == .up { focusedControl = .source }
        }
        #else
        chip
        #endif
    }

    @ViewBuilder private func categoryContent(_ loadedSite: Site, category: String) -> some View {
        let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
        let browser = watchNow.browser(for: categoryRequest)
        let isIndex = (loadedSite.raw["indexs"]?.int ?? 0) == 1
        if let error = browser?.error {
            retryRow(error) { watchNow.loadCategory(categoryRequest, force: true) }
        } else if let browser, browser.loaded, browser.videos.isEmpty {
            EmptyResults(symbol: "film", title: L10n.text("No Videos"), message: L10n.text("Try selecting a category or searching."))
        } else if let browser, !browser.videos.isEmpty {
            if isIndex && browser.videos.contains(where: \.namesTitle) {
                Text(L10n.text("Choose a title to find it across your sources.")).font(.subheadline).foregroundStyle(.secondary)
            }
            let shape = categoryShape(loadedSite, category: category, browser: browser)
            let location = location
            let watchLater = loadedSite.isBilibili && category == BilibiliAPI.watchLaterCategory
            SourceCatalogGrid(site: loadedSite, firstVideoID: browser.videos.first?.id, shape: shape, posterMin: posterMin) { landscape in
                ForEach(browser.videos) { video in
                    CatalogVideoCard(video: video, client: client, landscape: landscape, remarks: posterRemarks(video.remarks),
                                     shape: shape, measured: measure(video.id, listed: browser.videos.count),
                                     listedInWatchLater: watchLater)
                        .modifier(WatchNowTile(id: video.id, location: location, video: video, client: client, watchLater: watchLater))
                        .onAppear {
                            // The last cover appends the next page. A failed page waits for the footer's Retry.
                            guard browser.moreError == nil, video.id == browser.videos.last?.id else { return }
                            Task { await watchNow.loadMore(in: browser) }
                        }
                }
            }
            .modifier(WatchNowGridMemory(location: location) { id in browser.videos.contains { $0.id == id } })
            .levelsPosterTitles()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
            .tvFocusSection()
            // A focus section, so moving down from a cover in any column reaches Load More or Try Again.
            Group {
                if let message = browser.moreError {
                    VStack(spacing: 12) {
                        Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L10n.text("Try Again")) { Task { await watchNow.loadMore(in: browser) } }
                            .controlButton()
                            .accessibilityIdentifier("recommendations.loadMore.retry")
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                } else if browser.loadingMore {
                    ProgressView().appControlSize(.large)
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                        .accessibilityLabel(L10n.text("Loading…"))
                } else if browser.hasMore {
                    Button(L10n.text("Load More")) { Task { await watchNow.loadMore(in: browser) } }
                        .controlButton()
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .accessibilityIdentifier("recommendations.loadMore")
                }
            }
            .tvFocusSection()
        } else {
            WatchNowPlaceholder { PosterSkeletonGrid() }
        }
    }
}

/// Reserve the grid’s layout immediately, but avoid flashing skeletons during a local cache read.
private struct WatchNowPlaceholder<Content: View>: View {
    @State private var visible = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .opacity(visible ? 1 : 0)
            .task {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                visible = true
            }
    }
}

private struct RecommendationCategoryPicker: View {
    let categories: [TVCore.Category]
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedCategoryID: String?
    @FocusState private var focusedCategory: String?

    init(categories: [TVCore.Category], selection: String?, choose: @escaping (String) -> Void) {
        self.categories = categories
        self.choose = choose
        _selectedCategoryID = State(initialValue: selection)
    }

    private func select(_ category: TVCore.Category) {
        selectedCategoryID = category.id
        choose(category.id)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        RatingFlowLayout(spacing: 8, lineSpacing: 10) {
                            ForEach(categories) { category in
                                let selected = category.id == selectedCategoryID
                                Chip(title: ContentText.display(category.name), selected: selected) {
                                    select(category)
                                }
                                .focused($focusedCategory, equals: category.id)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityIdentifier("recommendations.categories.option." + category.id)
                                .id(category.id)
                            }
                        }
                        .tvFocusSection()
                    }
                    .pageContainer()
                }
                .scrollIndicators(.hidden)
                .defaultFocus($focusedCategory, selectedCategoryID ?? categories.first?.id)
                .onAppear { if let selectedCategoryID { proxy.scrollTo(selectedCategoryID, anchor: .center) } }
            }
            .screenBackdrop()
            .screenTitle(L10n.text("All Categories"))
            #if os(tvOS)
            .onExitCommand { dismiss() }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Close")) { dismiss() }
                }
            }
            #endif
        }
        #if os(tvOS)
        .frame(width: 1100, height: 800)
        #elseif os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

#if !os(tvOS)
/// Recommendation source picker. It is its own view so scrolling and dragging
/// re-render only the strip, never the poster grid below it.
struct SourceStrip: View {
    #if os(macOS)
    static let controlSize: CGFloat = 30
    #else
    static let controlSize: CGFloat = 44
    #endif
    struct Item: Identifiable {
        let id: String
        let name: String
        var count: Int? = nil
        var dot: Color? = nil
        /// Pinned at the row's front with a long press: the chip leads with a pin.
        var pinned = false
        var identifier: String? = nil
    }
    let items: [Item]
    let selection: String
    let select: (String) -> Void
    /// A chip's long-press (right-click) menu, by item id.
    var actions: ((String) -> AnyView)? = nil
    /// A chip whose name, count, dot and selection are as before isn't drawn again, and keeps the `select` and
    /// `actions` it was first given: only for closures that read nothing that changes (Global Search's, #3961).
    var skipsUnchangedChips = false

    var body: some View {
        ScrollStrip(scrollTo: selection, leftLabel: "Scroll sources left", rightLabel: "Scroll sources right") {
            Group {
                // Global Search's row holds a chip for every source still being asked: with several hundred sources a
                // plain stack built and laid out all of them each time sources answered, which kept the main thread busy
                // for most of a search and froze the app on a phone (#6235). Lazily, only the chips on screen are built.
                // A lazy stack takes all the height offered, so it keeps the chips' own height as the plain one does.
                if skipsUnchangedChips {
                    LazyHStack(spacing: 6) { chips }
                        .fixedSize(horizontal: false, vertical: true)
                        #if os(macOS)
                        // The Mac's arrows scroll by the row's width, which a lazy stack only estimates from the chips it
                        // has built: scrolled back from the far end, it lost its place and both arrows turned off midway.
                        // The chips' labels alone, laid out unseen, give the row its exact width.
                        .frame(width: rowWidth, alignment: .leading)
                        #endif
                } else {
                    HStack(spacing: 6) { chips }
                }
            }
            .padding(.vertical, 4)
            .scrollTargetLayout()
        }
        #if os(macOS)
        // Outside the scroll view, which would otherwise look through all the labels for its position and edges too.
        .background(alignment: .leading) { if skipsUnchangedChips { widthProbe } }
        #endif
    }

    #if os(macOS)
    /// The lazy row's width: its chips' labels side by side, as wide as the plain row of chips.
    @State private var rowWidth: CGFloat?

    private var widthProbe: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                // Each at its own size, so the stack asks it for that alone and its text is measured once, not
                // again for every size a stack tries each time a source answers.
                SourceChipLabel(name: item.name, count: item.count, dot: item.dot, pinned: item.pinned, selected: item.id == selection)
                    .equatable()
                    .fixedSize()
            }
        }
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    }
    #endif

    private var chips: some View {
        ForEach(items) { item in
            let chip = StripChip(item: item, selected: item.id == selection, select: select, actions: actions)
            Group {
                if skipsUnchangedChips { chip.equatable() } else { chip }
            }
            .id(item.id)
        }
    }
}

extension View {
    /// While the first scroll view in here scrolls, the search's new answers wait (`SearchModel.holdUpdates`): a page
    /// that changes under a moving finger drops frames (#3961). iOS 17 has no scroll phases; batching alone serves it.
    @ViewBuilder func holdsSearchUpdates(_ model: SearchModel, as holder: String) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            onScrollPhaseChange { _, phase in model.holdUpdates(phase.isScrolling, for: holder) }
        } else {
            self
        }
    }
}

/// One chip of a `SourceStrip` and its menu, drawn again only when what it shows changes: while a search runs the row
/// is built again each time sources answer, and redrawing all of a few hundred chips each time stuttered (#3961).
private struct StripChip: View, Equatable {
    let item: SourceStrip.Item
    let selected: Bool
    let select: (String) -> Void
    let actions: ((String) -> AnyView)?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.name == rhs.item.name && lhs.item.count == rhs.item.count && lhs.item.dot == rhs.item.dot
            && lhs.item.pinned == rhs.item.pinned
            && lhs.selected == rhs.selected && (lhs.actions == nil) == (rhs.actions == nil)
    }

    var body: some View {
        let chip = SourceChip(name: item.name, count: item.count, dot: item.dot, pinned: item.pinned, selected: selected) { select(item.id) }
        Group {
            if let actions { chip.contextMenu { actions(item.id) } } else { chip }
        }
        .accessibilityIdentifier(item.identifier ?? "")
    }
}

/// Outside ScrollStrip so measuring it in a sendable closure does not capture the generic content type.
private struct ScrollStripMetrics: Equatable { var offset: CGFloat, viewport: CGFloat, maximum: CGFloat }

/// A horizontal row of chips or cards. A mouse wheel cannot scroll sideways, so on Mac the row can
/// also be dragged like a trackpad swipe and shows arrow buttons once it overflows. Elsewhere it is
/// a plain horizontal scroll view (touch on iOS; tvOS rows stay focus-driven and do not use it).
struct ScrollStrip<Content: View>: View {
    let scrollTo: String?
    let leftLabel: String
    let rightLabel: String
    /// Floats the arrows over the strip's ends instead of beside it, for strips that run edge to edge,
    /// centred this far from the strip's top (the middle of its artwork), or on the strip when nil.
    var overlayArrows = false
    var arrowCenter: CGFloat?
    let content: Content
    #if os(macOS)
    @State private var position = ScrollPosition(idType: String.self)
    #endif
    @State private var edges = Edges()
    /// Live geometry and drag state. A plain reference, so updating it never invalidates the view.
    @State private var tracking = Tracking()

    init(scrollTo: String? = nil, leftLabel: String = "Scroll left", rightLabel: String = "Scroll right",
         overlayArrows: Bool = false, arrowCenter: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.scrollTo = scrollTo
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
        self.overlayArrows = overlayArrows
        self.arrowCenter = arrowCenter
        self.content = content()
    }

    private struct Edges: Equatable { var leading = false, trailing = false }
    private typealias Metrics = ScrollStripMetrics
    @MainActor private final class Tracking {
        var metrics = Metrics(offset: 0, viewport: 0, maximum: 0)
        var dragOrigin: CGFloat?
        let drag = StripDrag()
        func clamp(_ x: CGFloat) -> CGFloat { min(metrics.maximum, max(0, x)) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 8) {
                measured(
                    ScrollView(.horizontal, showsIndicators: false) {
                        measuredContent
                    }
                    #if os(macOS)
                    .scrollPosition($position)
                    #endif
                )
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [edges.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 20)
                        Rectangle()
                        LinearGradient(colors: [.black, edges.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 28)
                    }
                }
                .environment(\.stripDrag, tracking.drag)
                #if os(macOS)
                .simultaneousGesture(dragToScroll)
                .overlay(alignment: arrowCenter == nil ? .center : .top) {
                    if overlayArrows {
                        HStack {
                            if edges.leading { arrow(forward: false) }
                            Spacer(minLength: 0)
                            if edges.trailing { arrow(forward: true) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, arrowCenter.map { max(0, $0 - 17) } ?? 0)
                    }
                }
                #endif
                #if os(macOS)
                if !overlayArrows, edges.leading || edges.trailing {
                    HStack(spacing: 4) { arrow(forward: false); arrow(forward: true) }
                }
                #endif
            }
            .onAppear {
                guard let scrollTo else { return }
                #if os(macOS)
                position.scrollTo(id: scrollTo, anchor: .center)
                #else
                proxy.scrollTo(scrollTo, anchor: .center)
                #endif
            }
            #if os(iOS)
            // A choice made away from the strip (swiping the Sources page, #1052) brings its chip into view; one
            // already in view stays put.
            .onChange(of: scrollTo) { _, id in
                guard let id else { return }
                withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(id) }
            }
            #endif
        }
    }

    private func update(_ metrics: Metrics) {
        tracking.metrics = metrics
        #if os(macOS)
        // The geometry arrives while AppKit lays the window out, and a state change then asks for another constraints
        // pass. In the assistant's inspector that fed the split view's column size until AppKit gave up with an exception
        // (#3960). The arrows follow on the next turn instead, from the latest geometry; dragging keeps the live metrics.
        guard Self.edges(metrics) != edges else { return }
        Task { @MainActor in
            let next = Self.edges(tracking.metrics)
            if next != edges { edges = next }
        }
        #else
        let next = Self.edges(metrics)
        if next != edges { edges = next }
        #endif
    }

    private static func edges(_ metrics: Metrics) -> Edges {
        Edges(leading: metrics.offset > 1, trailing: metrics.offset < metrics.maximum - 1)
    }

    @ViewBuilder private func measured(_ scrollView: some View) -> some View {
        if #available(iOS 18, *) {
            scrollView.onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                        viewport: geometry.containerSize.width,
                        maximum: max(0, geometry.contentSize.width + geometry.contentInsets.leading
                            + geometry.contentInsets.trailing - geometry.containerSize.width))
            } action: { _, metrics in update(metrics) }
        } else {
            scrollView
        }
    }

    /// Before iOS 18 the scroll view cannot report its geometry, so the content measures the part of
    /// itself that is on screen.
    @ViewBuilder private var measuredContent: some View {
        if #available(iOS 18, *) {
            content
        } else {
            content.onGeometryChange(for: Metrics.self) { geometry in
                let visible = geometry.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
                return Metrics(offset: visible.minX, viewport: visible.width, maximum: max(0, geometry.size.width - visible.width))
            } action: { update($0) }
        }
    }

    #if os(macOS)
    /// Mouse users can grab the strip like a trackpad swipe, with momentum on release.
    private var dragToScroll: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let origin = tracking.dragOrigin ?? tracking.metrics.offset
                tracking.dragOrigin = origin
                tracking.drag.active = true
                position.scrollTo(x: tracking.clamp(origin - value.translation.width))
            }
            .onEnded { value in
                let origin = tracking.dragOrigin ?? tracking.metrics.offset
                tracking.dragOrigin = nil
                withAnimation(.smooth(duration: 0.45)) {
                    position.scrollTo(x: tracking.clamp(origin - value.predictedEndTranslation.width))
                }
                let drag = tracking.drag
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    drag.active = false
                }
            }
    }

    private func arrow(forward: Bool) -> some View {
        let enabled = forward ? edges.trailing : edges.leading
        let label = L10n.text(forward ? rightLabel : leftLabel)
        return Button {
            let step = max(1, tracking.metrics.viewport * 0.8)
            withAnimation(.smooth(duration: 0.3)) {
                position.scrollTo(x: tracking.clamp(tracking.metrics.offset + (forward ? step : -step)))
            }
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: overlayArrows ? 14 : 11, weight: .bold))
                .frame(width: overlayArrows ? 34 : 26, height: overlayArrows ? 34 : 26)
                .background(Color.primary.opacity(0.07), in: Circle())
                .glassSurface(overlayArrows ? .regular.interactive() : .identity, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
    #endif
}

/// Flat capsule chip: cheap to draw in long rows, high contrast only for the selection.
private struct SourceChip: View {
    let name: String
    var count: Int? = nil
    var dot: Color? = nil
    var pinned = false
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.stripDrag) private var drag
    @Environment(\.glassControls) private var glass

    var body: some View {
        let label = SourceLabel(name)
        // The chip under the pointer receives the mouse-up that ends a drag.
        Button { if drag?.active != true { action() } } label: {
            SourceChipLabel(name: name, count: count, dot: dot, pinned: pinned, selected: selected)
            .frame(height: SourceStrip.controlSize)
            .glassOrFill(glass ? (selected ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive()) : nil, fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .animation(.smooth(duration: 0.2), value: selected)
        .accessibilityLabel(label.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(name)
    }

    private var fill: Color {
        if selected { return Brand.accent }
        return Color.primary.opacity(hovering ? 0.12 : 0.06)
    }
}

/// What a `SourceChip` shows inside its capsule; on the Mac a lazy `SourceStrip` also lays these out unseen for its width.
private struct SourceChipLabel: View, Equatable {
    let name: String
    let count: Int?
    let dot: Color?
    let pinned: Bool
    let selected: Bool

    var body: some View {
        let label = SourceLabel(name)
        HStack(spacing: 6) {
            if pinned { Image(systemName: "pin.fill").font(.system(size: 10)) }
            if name == CloudSources.site(where: \.isBilibili)?.name { BilibiliGlyph(size: 15).foregroundStyle(selected ? Brand.onAccent : BilibiliMark.blue) } else if let symbol = label.symbol { Text(symbol) }
            Text(label.title).lineLimit(1)
            if let count { Text("\(count)").monospacedDigit().opacity(0.55) }
            if let dot { Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(dot) }
        }
        .font(.system(size: 13, weight: selected ? .semibold : .medium))
        .foregroundStyle(selected ? Brand.onAccent : Color.primary.opacity(0.82))
        .padding(.horizontal, 12)
    }
}

#endif

/// Source names often pack a leading emoji and box-drawing separators ("🌕┃片单┃精选").
/// Split them into a symbol and a readable title ("片单 · 精选").
struct SourceLabel {
    var symbol: String?
    var title: String
    /// The name's segments ("片单", "精选"); the first is the source's own name, the rest are taglines.
    var parts: [String]
    var text: String { [symbol, title].compactMap { $0 }.joined(separator: " ") }
    init(_ name: String) {
        var text = Substring(name.trimmingCharacters(in: .whitespaces))
        if let first = text.first, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) {
            symbol = String(first)
            text = text.dropFirst()
        }
        let parts = text.split(whereSeparator: { character in
            "|｜丨¦·・".contains(character)
                || character.unicodeScalars.allSatisfy { (0x2500...0x257F).contains($0.value) } // box drawing
        })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        self.parts = parts.isEmpty ? [name] : parts
        title = self.parts.joined(separator: " · ")
    }
}

#if os(iOS)
/// `pageContainer`'s side margins as the scroll view's content margins, so the results grid starts at the content's
/// leading edge. iOS 17 keeps a `scrollPosition(id:)` in place, as results arrive or rows lay out, by moving the content
/// so that the grid's leading edge meets the screen's: with the margins inside the content, every update slid the
/// results sideways by the margin, and the next drag slid them back (#6433).
/// The width is measured beside the page, not read in a `GeometryReader` around it: iOS 17 builds a GeometryReader's
/// content late, and a tab switch that showed Search (Search Sources on a title, a Watch Now card) asked for the page's
/// title before that, so SwiftUI stopped the app ("attempting to create attribute with no subgraph", #7041, #6970).
private struct GridScrollMargins: ViewModifier {
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, Layout.gutter + max(0, (width - Layout.maxWidth) / 2), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

#endif
