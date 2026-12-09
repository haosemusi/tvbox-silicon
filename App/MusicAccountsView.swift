import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor @Observable final class MusicAccounts {
    private(set) var accounts: [MusicPlatform: MusicAccount] = [:]
    var kugouPlaylistRevision = 0
    private var kugouFavorites = Set<String>()
    private var savingKugouFavorites = Set<KugouFavoriteKey>()

    private struct KugouFavoriteKey: Hashable {
        let account: UUID
        let track: String
    }

    func isKugouFavorite(_ track: MusicTrack, account: MusicAccount) -> Bool {
        accounts[.kugou] == account && !kugouFavorites.isDisjoint(with: track.kugouFavoriteIDs)
    }

    func isSavingKugouFavorite(_ track: MusicTrack, account: MusicAccount) -> Bool {
        savingKugouFavorites.contains(.init(account: account.id, track: track.id))
    }

    func addKugouFavorite(_ track: MusicTrack, account: MusicAccount) async throws {
        guard accounts[.kugou] == account else { throw MusicProviderError.authRequired }
        let key = KugouFavoriteKey(account: account.id, track: track.id)
        guard !isKugouFavorite(track, account: account), savingKugouFavorites.insert(key).inserted else { return }
        defer { savingKugouFavorites.remove(key) }
        try await MusicAccountClient.shared.addToKugouFavorites(track, account: account)
        guard accounts[.kugou] == account else { return }
        kugouFavorites.formUnion(track.kugouFavoriteIDs)
        kugouPlaylistRevision += 1
    }

    func refreshKugouFavorites() async {
        guard let account = accounts[.kugou] else { return }
        let revision = kugouPlaylistRevision
        guard let tracks = try? await MusicAccountClient.shared.kugouFavoriteTracks(for: account),
              !Task.isCancelled, accounts[.kugou] == account, kugouPlaylistRevision == revision else { return }
        kugouFavorites = Set(tracks.flatMap(\.kugouFavoriteIDs))
    }

    func reload() {
        for platform in MusicPlatform.accountPlatforms {
            do { setAccount(try MusicAccountVault.shared.account(platform), for: platform) }
            catch { continue }
        }
    }

    func signedIn(_ account: MusicAccount) {
        setAccount(account, for: account.platform)
    }

    func signOut(_ platform: MusicPlatform) throws {
        try MusicAccountVault.shared.signOut(platform)
        setAccount(nil, for: platform)
    }

    private func setAccount(_ account: MusicAccount?, for platform: MusicPlatform) {
        guard accounts[platform] != account else { return }
        if platform == .kugou { kugouFavorites.removeAll() }
        accounts[platform] = account
    }
}

struct MusicAccountSettingsPage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let platform: MusicPlatform
    @State private var code: MusicAccountQRCode?
    @State private var status = ""
    @State private var attempt: UUID?
    @State private var showsSMS = false
    @State private var error: String?

    private var account: MusicAccount? { store.musicAccounts.accounts[platform] }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Text(platform.name).font(.title.bold())
                if let account {
                    Label(account.nickname, systemImage: "person.crop.circle.fill")
                    Button(L10n.text("Sign Out"), role: .destructive, action: signOut).controlButton()
                } else if showsSMS {
                    MusicSMSForm(platform: platform) { store.musicAccounts.signedIn($0) }
                    Button(L10n.text("Sign In with QR Code")) { showsSMS = false }.controlButton()
                } else {
                    if let code {
                        qrImage(code)
                        Text(L10n.text("Scan with %@", platform == .qq ? "QQ" : platform.name))
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    if !status.isEmpty { Text(status).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    Button {
                        code = nil
                        error = nil
                        attempt = UUID()
                    } label: {
                        Label(L10n.text(code == nil ? "Sign In with QR Code" : "New QR Code"), systemImage: "qrcode")
                    }
                    .controlButton()
                    if platform == .netease || platform == .kugou {
                        Button {
                            attempt = nil
                            code = nil
                            status = ""
                            error = nil
                            showsSMS = true
                        } label: {
                            Label(L10n.text("Sign In with Phone Number"), systemImage: "phone")
                        }
                        .controlButton()
                    }
                }
                if let error {
                    Text(error).foregroundStyle(Brand.rose).multilineTextAlignment(.center)
                }
                Button(L10n.text("Done")) { dismiss() }.controlButton()
            }
            .padding(28)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .screenBackdrop()
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 420)
        #endif
        .task(id: attempt) { if attempt != nil { await login() } }
        .task { store.musicAccounts.reload() }
    }

    @ViewBuilder private func qrImage(_ code: MusicAccountQRCode) -> some View {
        switch code {
        case .address(let url):
            if let image = QRCode.image(url.absoluteString) {
                Image(decorative: image, scale: 1).resizable().interpolation(.none)
                    .frame(width: 210, height: 210).padding(12).background(.white)
            }
        case .image(let data):
            #if os(macOS)
            if let image = NSImage(data: data) {
                Image(nsImage: image).resizable().interpolation(.none)
                    .frame(width: 210, height: 210).padding(12).background(.white)
            }
            #else
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().interpolation(.none)
                    .frame(width: 210, height: 210).padding(12).background(.white)
            }
            #endif
        }
    }

    private func login() async {
        status = L10n.text("Loading…")
        do {
            let login = try await MusicAccountClient.shared.startLogin(platform)
            try Task.checkCancellation()
            code = login.code
            status = ""
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(3))
                switch try await login.poll() {
                case .waiting: break
                case .scanned: status = L10n.text("Confirm the sign-in in the music app.")
                case .expired:
                    status = L10n.text("QR Code Expired")
                    code = nil
                    return
                case .confirmed(let account):
                    store.musicAccounts.signedIn(account)
                    status = ""
                    code = nil
                    return
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            status = ""
            code = nil
            self.error = Self.accountError(error)
        }
    }

    private func signOut() {
        do {
            try store.musicAccounts.signOut(platform)
            showsSMS = false
        }
        catch { self.error = error.localizedDescription }
    }

    private static func accountError(_ error: Error) -> String {
        if let error = error as? SecretStoreError { return error.localizedDescription }
        let failure = MusicProviderError(error)
        if failure == .authRequired { return L10n.text("Sign in to this music platform again.") }
        if failure == .upstreamRisk { return L10n.text("Complete verification in the music app, then try again.") }
        return failure.localizedDescription
    }
}

private struct MusicSMSForm: View {
    private enum Attempt {
        case netease(NeteaseSMSLogin)
        case kugou(KugouSMSLogin)
    }

    let platform: MusicPlatform
    let signedIn: (MusicAccount) -> Void
    @State private var callingCode = "+86"
    @State private var phone = ""
    @State private var code = ""
    @State private var attempt: Attempt?
    @State private var accounts: [KugouSMSAccountOption] = []
    @State private var resendAfter = Date.distantPast
    @State private var action: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var codeFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                if platform == .netease {
                    TextField(L10n.text("Calling Code"), text: $callingCode)
                        .frame(maxWidth: 94)
                        .accessibilityLabel(L10n.text("Calling Code"))
                        #if !os(macOS)
                        .keyboardType(.phonePad)
                        #endif
                } else {
                    Text(verbatim: "+86").foregroundStyle(.secondary)
                }
                TextField(L10n.text("Phone Number"), text: $phone)
                    #if !os(macOS)
                    .keyboardType(.phonePad).textContentType(.telephoneNumber)
                    #endif
            }
            #if !os(tvOS)
            .textFieldStyle(.roundedBorder)
            #endif
            .disabled(attempt != nil || action != nil)

            if let attempt {
                TextField(L10n.text("Verification Code"), text: $code)
                    #if !os(tvOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .textContentType(.oneTimeCode)
                    #if !os(macOS)
                    .keyboardType(.numberPad)
                    #endif
                    .focused($codeFocused)
                    .onChange(of: code) { _, _ in accounts = [] }
                    .onSubmit { if accounts.isEmpty { confirm(attempt) } }
                if accounts.isEmpty {
                    Button(L10n.text("Sign In")) { confirm(attempt) }
                        .controlButton().disabled(code.isEmpty || action != nil)
                } else {
                    Text(L10n.text("Choose a Kugou Account")).font(.headline)
                    ForEach(accounts) { account in
                        Button { confirm(attempt, account: account) } label: {
                            VStack(spacing: 3) {
                                Text(account.name)
                                if account.name != account.id { Text(account.id).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .controlButton().disabled(action != nil)
                    }
                }
                Button(L10n.text("Change Phone Number")) {
                    self.attempt = nil
                    accounts = []
                    code = ""
                    error = nil
                }
                .controlButton().disabled(action != nil)
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let delay = max(0, Int(ceil(resendAfter.timeIntervalSince(context.date))))
                Button(delay == 0 ? L10n.text(attempt == nil ? "Send Code" : "Send Again") : L10n.text("Send Again in %lld s", delay), action: sendCode)
                    .controlButton().disabled(action != nil || phone.isEmpty || delay > 0)
            }
            if action != nil { ProgressView() }
            if let error { Text(error).foregroundStyle(Brand.rose).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: 480)
        .onDisappear { action?.cancel() }
    }

    private func sendCode() {
        guard Date() >= resendAfter else { return }
        start {
            let client = MusicAccountClient.shared
            let next: Attempt
            if platform == .kugou { next = .kugou(try await client.sendKugouSMS(to: phone)) }
            else { next = .netease(try await client.sendNeteaseSMS(to: phone, countryCode: callingCode)) }
            try Task.checkCancellation()
            code = ""
            accounts = []
            attempt = next
            resendAfter = Date().addingTimeInterval(60)
            codeFocused = true
        }
    }

    private func confirm(_ attempt: Attempt, account: KugouSMSAccountOption? = nil) {
        start {
            switch attempt {
            case .netease(let netease):
                let signedInAccount = try await netease.confirm(code: code)
                try Task.checkCancellation()
                signedIn(signedInAccount)
            case .kugou(let kugou):
                let result = try await kugou.confirm(code: code, account: account)
                try Task.checkCancellation()
                switch result {
                case .chooseAccount(let options):
                    codeFocused = false
                    accounts = options
                case .signedIn(let signedInAccount): signedIn(signedInAccount)
                }
            }
        }
    }

    private func start(_ operation: @escaping @MainActor () async throws -> Void) {
        guard action == nil else { return }
        error = nil
        action = Task {
            defer { action = nil }
            do { try await operation() }
            catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? NeteaseSMSError)?.localizedDescription
                    ?? (error as? KugouSMSError)?.localizedDescription
                    ?? (error as? SecretStoreError)?.localizedDescription
                    ?? MusicProviderError(error).localizedDescription
            }
        }
    }
}

/// Kugou discovery mixes shortcuts, song previews and shelves of covers.
private struct MusicKugouHome: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    @State private var radioTask: Task<Void, Never>?
    @State private var radioError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 12) {
                Text(account.platform.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                RouteLink { MusicKugouSearchPage(account: account) } label: {
                    Label(L10n.text("Search %@", account.platform.name), systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
                .controlButton()
                .help(L10n.text("Search %@", account.platform.name))
                .accessibilityIdentifier("music.kugou.search")
            }
            .tvFocusSection()

            HStack(spacing: 12) {
                RouteLink { MusicAccountTracksPage(account: account, feed: .daily) } label: {
                    Text(MusicAccountFeed.daily.title)
                }
                .accessibilityIdentifier("music.kugou.daily")
                Button(action: playRadio) {
                    HStack(spacing: 6) {
                        Text(MusicAccountFeed.radio.title)
                        if radioTask != nil { ProgressView().appControlSize(.small) }
                    }
                }
                .disabled(radioTask != nil)
                .accessibilityIdentifier("music.kugou.radio")
            }
            .controlButton()
            .tvFocusSection()
            if let radioError {
                Text(radioError).font(.subheadline).foregroundStyle(Brand.rose)
            }

            playlists(charts: true)
            playlists(charts: false)
            MusicKugouSongsSection(account: account, kind: .forYou)
            MusicKugouSongsSection(account: account, kind: .newSongs)
            MusicKugouSongsSection(account: account, kind: .hiddenGems)
            MusicKugouShelf(title: L10n.text("New Albums"), empty: L10n.text("No Results"),
                            load: { try await MusicAccountClient.shared.kugouNewAlbums() }) { album in
                RouteLink { MusicAccountTracksPage(account: account, feed: .kugou(.album(album))) } label: {
                    MusicKugouDiscoveryCard(title: album.title, subtitle: album.subtitle, artwork: album.artwork, isArtist: false)
                }
                .cardButton()
            }
            MusicKugouShelf(title: L10n.text("Recommended Artists"), empty: L10n.text("No Results"),
                            load: { try await MusicAccountClient.shared.kugouRecommendedArtists() }) { artist in
                RouteLink { MusicKugouArtistPage(account: account, artist: artist) } label: {
                    MusicKugouDiscoveryCard(title: artist.name, artwork: artist.artwork, isArtist: true)
                }
                .cardButton(.circle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { radioTask?.cancel() }
    }

    private func playlists(charts: Bool) -> some View {
        MusicKugouShelf(title: L10n.text(charts ? "Top Charts" : "Recommended Playlists"),
                        empty: L10n.text(charts ? "No Charts" : "No Playlists"), load: {
            let client = MusicAccountClient.shared
            if charts { return try await client.kugouCharts() }
            return try await client.recommendedPlaylists(.kugou)
        }) { item in
            let feed: MusicAccountFeed = charts ? .kugou(.chart(item)) : .playlist(item)
            RouteLink { MusicAccountTracksPage(account: account, feed: feed, showsDownloadActions: charts) } label: {
                MusicPlaylistCover(title: item.name, artwork: item.artwork, count: item.count,
                                   symbol: charts ? "chart.bar" : "music.note.list", size: MusicDownloadsView.tile)
            }
            .cardButton()
        }
    }

    private func playRadio() {
        guard radioTask == nil else { return }
        radioError = nil
        radioTask = Task {
            defer { radioTask = nil }
            do {
                let tracks = try await MusicAccountClient.shared.tracks(.radio, platform: .kugou)
                guard !Task.isCancelled, store.musicAccounts.accounts[.kugou] == account else { return }
                guard !tracks.isEmpty else { radioError = L10n.text("No Songs"); return }
                store.music.play(MusicQueue(tracks: tracks, source: MusicAccountFeed.radio.title), showsPlayer: false)
            } catch {
                guard !Task.isCancelled, store.musicAccounts.accounts[.kugou] == account else { return }
                let failure = MusicProviderError(error)
                radioError = failure == .authRequired ? L10n.text("Sign in to this music platform again.") : failure.localizedDescription
            }
        }
    }
}

struct MusicAccountPlaylistLibrary: View {
    let account: MusicAccount
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                avatar
                VStack(alignment: .leading, spacing: 6) {
                    Text(account.platform.name).font(.subheadline).foregroundStyle(.secondary)
                    Text(account.nickname).font(.title2.bold()).lineLimit(2)
                    shortcuts
                }
                Spacer(minLength: 0)
            }
            MusicPlatformLibrary(account: account, showsDiscovery: false, openSettings: openSettings)
            if account.platform == .kugou {
                MusicKugouShelf(title: L10n.text("Collected Artists"), empty: L10n.text("No Collected Artists"), load: {
                    try await MusicAccountClient.shared.kugouCollectedArtists(for: account)
                }) { artist in
                    RouteLink { MusicKugouArtistPage(account: account, artist: artist) } label: {
                        MusicKugouDiscoveryCard(title: artist.name, artwork: artist.artwork, isArtist: true)
                    }
                    .cardButton(.circle)
                }
                .accessibilityIdentifier("music.kugou.collectedArtists")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("music.playlists.account." + account.platform.rawValue)
    }

    @ViewBuilder private var avatar: some View {
        let size = MusicLayout.art * 1.6
        Group {
            if let url = account.avatar {
                MusicArtwork(url: url, size: size, symbol: "person.crop.circle", cornerRadius: size / 2)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: size * 0.95)).foregroundStyle(Brand.accent)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    private var shortcuts: some View {
        HStack(spacing: 8) {
            if account.platform == .kugou {
                RouteLink {
                    MusicAccountTracksPage(account: account, feed: .kugou(.cloud), showsDownloadActions: false)
                } label: {
                    Label(MusicKugouFeed.cloud.title, systemImage: "icloud").labelStyle(.iconOnly)
                }
                .help(MusicKugouFeed.cloud.title)
                .accessibilityIdentifier("music.kugou.cloud")
            }
            RouteLink { MusicRecentlyPlayedView() } label: {
                Label(L10n.text("Recently Played"), systemImage: "clock").labelStyle(.iconOnly)
            }
            .help(L10n.text("Recently Played"))
            RouteLink { MusicAccountDiscoveryPage(platform: account.platform) } label: {
                Label(L10n.text("Discover"), systemImage: "safari").labelStyle(.iconOnly)
            }
            .help(L10n.text("Discover"))
            Button(action: openSettings) {
                Label(L10n.text("Music Settings"), systemImage: "gearshape").labelStyle(.iconOnly)
            }
            .help(L10n.text("Music Settings"))
        }
        .controlButton()
        .tvFocusSection()
    }
}

private struct MusicAccountDiscoveryPage: View {
    @Environment(Store.self) private var store
    let platform: MusicPlatform
    @State private var showsAccountSettings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                if let account = store.musicAccounts.accounts[platform] {
                    Group {
                        if platform == .kugou {
                            MusicKugouHome(account: account)
                        } else {
                            MusicPlatformLibrary(account: account) { showsAccountSettings = true }
                        }
                    }
                    .id(account.id)
                } else {
                    EmptyResults(symbol: "person.crop.circle", title: L10n.text("Sign in to this music platform again."),
                                 action: L10n.text("Music Settings"), actionSymbol: "person.crop.circle") {
                        showsAccountSettings = true
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenTitle(L10n.text("Discover"))
        .screenBackdrop()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        .fullScreenCover(isPresented: $showsAccountSettings) { MusicAccountSettingsPage(platform: platform) }
        #else
        .sheet(isPresented: $showsAccountSettings) { MusicAccountSettingsPage(platform: platform) }
        #endif
    }
}

private struct MusicKugouSearchPage: View {
    private struct Request {
        let id = UUID()
        let keyword: String
        let delayed: Bool
        let kinds: [MusicSearchKind]
    }

    @Environment(Store.self) private var store
    @AppStorage("musicKugouSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    let account: MusicAccount
    @State private var query = ""
    @State private var kind: MusicSearchKind = .top
    @State private var request = Request(keyword: "", delayed: false, kinds: [])
    @State private var results: [MusicSearchKind: MusicKugouSearchResults] = [:]
    @State private var failures: [MusicSearchKind: MusicProviderError] = [:]
    @State private var pending: Set<MusicSearchKind> = []

    private var keyword: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: String { L10n.text("Search %@", account.platform.name) }
    private var shownKinds: [MusicSearchKind] { kind == .top ? MusicSearchKind.filters : [kind] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                if !keyword.isEmpty, keyword != request.keyword {
                    SearchQueryButton(query: keyword) { submit(keyword) }
                }
                #endif
                if !keyword.isEmpty { categories }
                if request.keyword.isEmpty {
                    RecentSearches(history: SearchHistory.decode(historyData), clear: { historyData = Data() }, pick: submit)
                } else {
                    resultSections
                }
            }
            .glassRowInsets()
            .pageContainer()
            .tvFocusSection()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageSearchInput(text: $query, prompt: L10n.text("Song, artist, album or playlist"), fieldID: "music.kugou.search.field",
                            submit: { submit(keyword) }, clearsText: true) { query = "" }
                .padding(.vertical, 8)
                .pageContainer()
        }
        .screenTitle(title)
        .screenBackdrop()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .onChange(of: keyword) { _, keyword in
            guard keyword != request.keyword else { return }
            #if os(tvOS)
            if keyword.isEmpty { search(keyword) }
            #else
            search(keyword, delayed: true)
            #endif
        }
        .task(id: request.id) { [request] in
            guard !request.kinds.isEmpty, !Task.isCancelled else { return }
            await load(request)
        }
    }

    private var categories: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach([MusicSearchKind.top] + MusicSearchKind.filters, id: \.self) { category in
                        Chip(title: categoryTitle(category), selected: kind == category) { kind = category }
                            .accessibilityIdentifier("music.kugou.search.category." + category.rawValue)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .tvFocusSection()
    }

    @ViewBuilder private var resultSections: some View {
        let preview = kind == .top
        let loading = shownKinds.contains(where: pending.contains)
        let hasResults = shownKinds.contains { results[$0]?.isEmpty == false }
        let hasErrors = shownKinds.contains { failures[$0] != nil }
        ForEach(shownKinds, id: \.self) { category in
            if let result = results[category], !result.isEmpty {
                if preview {
                    SectionHeader(title: categoryTitle(category)) { kind = category }
                }
                resultContent(result, preview: preview)
                    .padding(.bottom, preview ? 16 : 0)
            } else if let failure = failures[category] {
                if preview { SectionHeader(title: categoryTitle(category)) }
                let message = failure == .authRequired ? L10n.text("Sign in to this music platform again.") : failure.localizedDescription
                ErrorState(title: L10n.text("Unable to Search Music"), message: message, details: failure.detail,
                           retry: { search(request.keyword, retry: category) }, busy: false)
            }
        }
        if loading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        } else if !hasResults, !hasErrors {
            EmptyResults(symbol: "magnifyingglass", title: L10n.text(kind == .songs ? "No Matching Songs" : "No Results"))
        }
    }

    @ViewBuilder private func resultContent(_ result: MusicKugouSearchResults, preview: Bool) -> some View {
        switch result {
        case .songs(let tracks):
            let shown = preview ? tracks.prefix(3) : tracks[...]
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, track in
                MusicTrackRow(track: track, artistOnly: true, favoriteAccount: account) {
                    remember(request.keyword)
                    store.music.play(MusicQueue(tracks: tracks, start: index, source: title))
                }
            }
        case .artists(let artists):
            resultCards(artists, preview: preview) { artist in
                RouteLink { MusicKugouArtistPage(account: account, artist: artist) } label: {
                    MusicKugouDiscoveryCard(title: artist.name, artwork: artist.artwork, isArtist: true)
                }
                .cardButton(.circle)
            }
        case .albums(let albums):
            resultCards(albums, preview: preview) { album in
                MusicKugouAlbumLink(account: account, album: album)
            }
        case .playlists(let playlists):
            resultCards(playlists, preview: preview) { playlist in
                RouteLink { MusicAccountTracksPage(account: account, feed: .playlist(playlist)) } label: {
                    MusicPlaylistCover(title: playlist.name, artwork: playlist.artwork, count: playlist.count,
                                       size: MusicDownloadsView.tile)
                }
                .cardButton()
            }
        }
    }

    @ViewBuilder private func resultCards<Item: Identifiable, Card: View>(
        _ items: [Item], preview: Bool, @ViewBuilder card: @escaping (Item) -> Card
    ) -> some View {
        let size = MusicDownloadsView.tile
        let spacing = MusicDownloadsView.tileSpacing
        if preview {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) { ForEach(items.prefix(12), content: card) }
            }
            .scrollClipDisabled()
        } else {
            let columns = [GridItem(.adaptive(minimum: size), spacing: spacing, alignment: .topLeading)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing * 1.5) { ForEach(items, content: card) }
        }
    }

    private func categoryTitle(_ category: MusicSearchKind) -> String {
        switch category {
        case .top: L10n.text("Top Results")
        case .songs: L10n.text("Singles")
        default: category.name
        }
    }

    private func remember(_ keyword: String) {
        guard Incognito.remembers else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(keyword, to: SearchHistory.decode(historyData)))
    }

    private func submit(_ keyword: String) {
        guard !keyword.isEmpty else { return }
        query = keyword
        remember(keyword)
        if request.keyword != keyword || (request.delayed && !pending.isEmpty) { search(keyword) }
    }

    private func search(_ keyword: String, delayed: Bool = false, retry: MusicSearchKind? = nil) {
        if let retry {
            failures[retry] = nil
            pending.insert(retry)
        } else {
            results = [:]
            failures = [:]
            pending = keyword.isEmpty ? [] : Set(MusicSearchKind.filters)
        }
        request = Request(keyword: keyword, delayed: delayed, kinds: MusicSearchKind.filters.filter(pending.contains))
    }

    private func load(_ request: Request) async {
        if request.delayed { try? await Task.sleep(for: .milliseconds(350)) }
        guard !Task.isCancelled, request.id == self.request.id else { return }
        let kinds = request.kinds.filter(pending.contains)
        guard !kinds.isEmpty else { return }
        await withTaskGroup(of: (MusicSearchKind, Result<MusicKugouSearchResults, MusicProviderError>).self) { group in
            for category in kinds {
                group.addTask { [account, keyword = request.keyword] in
                    do {
                        let result = try await MusicAccountClient.shared.searchKugou(keyword, kind: category, account: account)
                        return (category, .success(result))
                    } catch {
                        return (category, .failure(MusicProviderError(error)))
                    }
                }
            }
            for await (category, result) in group {
                guard !Task.isCancelled, request.id == self.request.id else { return }
                switch result {
                case .success(let found): results[category] = found
                case .failure(let failure): failures[category] = failure
                }
                pending.remove(category)
            }
        }
    }
}

private struct MusicKugouArtistPage: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    let artist: MusicKugouArtist

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                MusicKugouSongsSection(account: account, kind: .artist(artist))
                MusicKugouShelf(title: L10n.text("Albums"), empty: L10n.text("No Albums"), load: {
                    try await MusicAccountClient.shared.kugouArtistAlbums(artist, account: account)
                }) { album in
                    MusicKugouAlbumLink(account: account, album: album)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenTitle(artist.name)
        .screenBackdrop()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

private struct MusicKugouSongsSection: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    let kind: MusicKugouFeed
    @State private var tracks: [MusicTrack]?
    @State private var failure: MusicProviderError?
    @State private var retry = 0

    private var title: String {
        if case .artist = kind { return L10n.text("Top Songs") }
        return kind.title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tracks, !tracks.isEmpty {
                MusicKugouSectionLink(title: title) {
                    MusicAccountTracksPage(account: account, feed: .kugou(kind), initialTracks: tracks)
                }
                ForEach(Array(tracks.prefix(3).enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, artistOnly: true, favoriteAccount: account) {
                        store.music.play(MusicQueue(tracks: tracks, start: index, source: kind.title))
                    }
                }
            } else {
                SectionHeader(title: title)
                if failure != nil || tracks != nil {
                    MusicKugouShelfStatus(message: failure?.localizedDescription ?? L10n.text("No Songs")) { retry += 1 }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                }
            }
        }
        .tvFocusSection()
        .task(id: retry) {
            failure = nil
            tracks = nil
            guard store.musicAccounts.accounts[account.platform] == account else {
                failure = .authRequired
                return
            }
            do { tracks = try await MusicAccountClient.shared.tracks(.kugou(kind), platform: account.platform) }
            catch {
                if !Task.isCancelled { failure = MusicProviderError(error) }
            }
        }
    }
}

private struct MusicKugouSectionLink<Destination: View>: View {
    let title: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        RouteLink(destination: destination) {
            HStack(spacing: 8) {
                SectionHeader(title: title)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityAddTraits(.isHeader)
    }
}

private struct MusicKugouShelf<Item: Identifiable & Sendable, Card: View>: View {
    let title: String
    let empty: String
    let load: () async throws -> [Item]
    @ViewBuilder let card: (Item) -> Card
    @State private var items: [Item]?
    @State private var failure: MusicProviderError?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let items, !items.isEmpty {
                MusicKugouSectionLink(title: title) { directory(items) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: MusicDownloadsView.tileSpacing) {
                        ForEach(items, content: card)
                    }
                }
                .scrollClipDisabled()
            } else {
                SectionHeader(title: title)
                if failure != nil || items != nil {
                    MusicKugouShelfStatus(message: failure?.localizedDescription ?? empty) {
                        items = nil
                        failure = nil
                        retry += 1
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                }
            }
        }
        .tvFocusSection()
        .task(id: retry) {
            guard items == nil, failure == nil else { return }
            do { items = try await load() }
            catch {
                if !Task.isCancelled { failure = MusicProviderError(error) }
            }
        }
    }

    private func directory(_ items: [Item]) -> some View {
        let spacing = MusicDownloadsView.tileSpacing
        let columns = [GridItem(.adaptive(minimum: MusicDownloadsView.tile), spacing: spacing, alignment: .topLeading)]
        return ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing * 1.5) {
                ForEach(items, content: card)
            }
            .tvFocusSection()
            .glassRowInsets()
            .pageContainer()
        }
        .screenTitle(title)
        .screenBackdrop()
        .musicPlayerInset()
    }
}

private struct MusicKugouAlbumLink: View {
    let account: MusicAccount
    let album: MusicCollection

    var body: some View {
        let details = [album.subtitle, album.year].compactMap { $0 }.joined(separator: " · ")
        RouteLink { MusicAccountTracksPage(account: account, feed: .kugou(.album(album))) } label: {
            MusicKugouDiscoveryCard(title: album.title, subtitle: details.isEmpty ? nil : details,
                                    artwork: album.artwork, isArtist: false)
        }
        .cardButton()
    }
}

private struct MusicKugouDiscoveryCard: View {
    let title: String
    var subtitle: String?
    let artwork: URL?
    let isArtist: Bool

    var body: some View {
        let size = MusicDownloadsView.tile
        VStack(alignment: isArtist ? .center : .leading, spacing: 5) {
            MusicArtwork(url: artwork, size: size, symbol: isArtist ? "person.fill" : "square.stack",
                         cornerRadius: isArtist ? size / 2 : nil)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(isArtist ? 1 : 2)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: size, alignment: isArtist ? .top : .topLeading)
        .contentShape(Rectangle())
    }
}

private struct MusicKugouShelfStatus: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(L10n.text("Retry"), action: retry).controlButton()
        }
    }
}

private struct MusicPlatformLibrary: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    var showsDiscovery = true
    let openSettings: () -> Void
    @State private var playlists: [MusicAccountPlaylist] = []
    @State private var retry = 0
    @State private var loading = true
    @State private var error: MusicProviderError?
    @State private var recommendations: [MusicAccountPlaylist] = []
    @State private var recommendationsLoading = true
    @State private var recommendationsFailed = false
    @State private var recommendationsRetry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if showsDiscovery {
                HStack {
                    Label(account.nickname, systemImage: "person.crop.circle").font(.headline)
                    Spacer()
                }
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    if account.platform.hasDailyRecommendations {
                        link(.daily, symbol: "calendar", tint: Brand.rose)
                    }
                    if account.platform.hasPersonalRadio {
                        link(.radio, symbol: "waveform", tint: Brand.teal)
                    }
                }
                .tvFocusSection()
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity).padding(24)
            } else if let error {
                ErrorState(title: L10n.text("Unable to Load Playlists"),
                           message: error == .authRequired ? L10n.text("Sign in to this music platform again.") : error.localizedDescription, details: error.detail,
                           retry: { retry += 1 }, busy: false)
                if error == .authRequired {
                    Button(L10n.text("Music Settings"), action: openSettings).controlButton()
                }
            } else if showsDiscovery && playlists.isEmpty {
                EmptyResults(symbol: "music.note.list", title: L10n.text("No Playlists"))
            }
            if showsDiscovery {
                playlistSection(L10n.text("Collected Playlists"), items: playlists.filter(\.collected))
                playlistSection(L10n.text("My Playlists"), items: playlists.filter { !$0.collected })
                let ownedIDs = Set(playlists.map(\.id))
                playlistSection(L10n.text("Recommended Playlists"), items: recommendations.filter { !ownedIDs.contains($0.id) })
                if recommendationsLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(20)
                } else if recommendationsFailed {
                    Button {
                        recommendationsRetry += 1
                    } label: {
                        Label(L10n.text("Some lists couldn't load. Try again."), systemImage: "arrow.clockwise")
                    }
                    .controlButton()
                    .tvFocusSection()
                }
            } else if !loading, error == nil {
                playlistShelf(account.platform.name, items: playlists.filter { !$0.collected }, empty: L10n.text("No Playlists"))
                playlistShelf(L10n.text("Collected Playlists"), items: playlists.filter(\.collected), empty: L10n.text("No Collected Playlists"))
                    .accessibilityIdentifier("music.\(account.platform.rawValue).collectedPlaylists")
            }
        }
        .task(id: [retry, account.platform == .kugou ? store.musicAccounts.kugouPlaylistRevision : 0]) {
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do { playlists = try await MusicAccountClient.shared.playlists(account.platform) }
            catch {
                guard !Task.isCancelled else { return }
                self.error = MusicProviderError(error)
            }
        }
        .task(id: recommendationsRetry) {
            guard showsDiscovery else { return }
            recommendationsLoading = true
            recommendationsFailed = false
            defer { if !Task.isCancelled { recommendationsLoading = false } }
            do { recommendations = try await MusicAccountClient.shared.recommendedPlaylists(account.platform) }
            catch { if !Task.isCancelled { recommendationsFailed = true } }
        }
    }

    @ViewBuilder private func playlistShelf(_ title: String, items: [MusicAccountPlaylist], empty: String? = nil) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: MusicDownloadsView.tileSpacing) {
                        ForEach(items) { playlist in
                            RouteLink { MusicAccountTracksPage(account: account, feed: .playlist(playlist)) } label: {
                                MusicPlaylistCover(title: playlist.name, artwork: playlist.artwork, count: playlist.count,
                                                   size: MusicDownloadsView.tile)
                            }
                            .cardButton()
                        }
                    }
                }
                .scrollClipDisabled()
            }
            .tvFocusSection()
        } else if let empty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title)
                Text(empty).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func playlistSection(_ title: String, items: [MusicAccountPlaylist]) -> some View {
        if !items.isEmpty {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                SectionHeader(title: title).padding(.bottom, 8)
                ForEach(items) { list in link(.playlist(list), symbol: "music.note.list", tint: Brand.accent) }
            }
            .tvFocusSection()
        }
    }

    private func link(_ feed: MusicAccountFeed, symbol: String, tint: Color) -> some View {
        RouteLink { MusicAccountTracksPage(account: account, feed: feed) } label: {
            HStack(spacing: MusicLayout.gap) {
                if case .playlist(let playlist) = feed {
                    MusicArtwork(url: playlist.artwork, size: MusicLayout.art, symbol: symbol)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: MusicLayout.art * 0.40, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: MusicLayout.art, height: MusicLayout.art)
                        .background(tint.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(feed.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    if case .playlist(let playlist) = feed, let count = playlist.count {
                        Text(L10n.text("%lld songs", count)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
    }
}

private struct MusicAccountTracksPage: View {
    @Environment(Store.self) private var store
    let account: MusicAccount
    let feed: MusicAccountFeed
    private let initialTracks: [MusicTrack]?
    private let showsDownloadActions: Bool
    @State private var tracks: [MusicTrack]
    @State private var retry = 0
    @State private var loading: Bool
    @State private var error: MusicProviderError?
    @State private var selection = MusicPlaylistBatchSelection()

    init(account: MusicAccount, feed: MusicAccountFeed, initialTracks: [MusicTrack]? = nil, showsDownloadActions: Bool = true) {
        self.account = account
        self.feed = feed
        self.initialTracks = initialTracks
        self.showsDownloadActions = showsDownloadActions
        _tracks = State(initialValue: initialTracks ?? [])
        _loading = State(initialValue: initialTracks == nil)
    }

    private var collection: MusicCollection? {
        guard case .playlist(let playlist) = feed else { return nil }
        return MusicCollection(kind: .playlist, platform: account.platform, collectionID: playlist.id,
                               title: playlist.name, artwork: playlist.artwork, trackCount: playlist.count)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(32)
                } else if let error {
                    let message = error == .authRequired ? L10n.text("Sign in to this music platform again.") : error.localizedDescription
                    ErrorState(title: L10n.text("Unable to Load Songs"), message: message, details: error.detail,
                               retry: { retry += 1 }, busy: false)
                } else if tracks.isEmpty {
                    EmptyResults(symbol: "music.note", title: L10n.text("No Songs"))
                    Button(L10n.text("Retry")) { retry += 1 }.controlButton()
                } else {
                    if !selection.active {
                        VStack(alignment: .leading, spacing: 8) {
                            trackActions
                            if case .playlist(let playlist) = feed {
                                MusicPlaylistImportMenu(account: account, playlist: playlist, tracks: tracks)
                            }
                        }
                        .padding(.bottom, 14)
                        .tvFocusSection()
                    }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, isSelected: selection.active ? selection.ids.contains(track.id) : nil,
                                      artistOnly: account.platform == .kugou, favoriteAccount: account,
                                      showsDownloadActions: showsDownloadActions) {
                            if selection.active { selection.toggle(track.id) }
                            else { play(from: index) }
                        }
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsDownloadActions, selection.active, let collection {
                downloadActions(collection)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .controlBackdrop()
                    .tvFocusSection()
            }
        }
        .screenTitle(feed.title)
        .screenBackdrop()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task(id: [retry, account.platform == .kugou && collection != nil ? store.musicAccounts.kugouPlaylistRevision : 0]) {
            selection.end()
            guard store.musicAccounts.accounts[account.platform] == account else {
                tracks = []
                error = .authRequired
                loading = false
                return
            }
            if retry == 0, initialTracks != nil { return }
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do { tracks = try await MusicAccountClient.shared.tracks(feed, platform: account.platform) }
            catch {
                guard !Task.isCancelled else { return }
                tracks = []
                self.error = MusicProviderError(error)
            }
        }
    }

    private var trackActions: some View {
        HStack {
            Button { play(from: 0) } label: { Label(L10n.text("Play All"), systemImage: "play.fill") }
                .controlButton()
            if showsDownloadActions {
                if let collection {
                    if account.platform == .kugou {
                        Button { selection.begin() } label: {
                            Label(L10n.text("Select Songs"), systemImage: "checkmark.circle")
                        }
                        .controlButton()
                    } else {
                        MusicDownloadButton(tracks: tracks, collection: collection).controlButton()
                    }
                } else if account.platform == .kugou {
                    MusicDownloadButton(tracks: tracks).controlButton()
                }
            }
            if feed == .radio {
                Button { retry += 1 } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }
                    .controlButton()
            }
        }
    }

    private func downloadActions(_ collection: MusicCollection) -> some View {
        let count = selection.ids.count
        let all = count == tracks.count
        let choose = HStack(spacing: 10) {
            Button(L10n.text(all ? "Deselect All" : "Select All")) {
                selection.ids = all ? [] : Set(tracks.map(\.id))
            }
            .controlButton()
            Button(L10n.text("Cancel")) { selection.end() }.controlButton()
        }
        let download = HStack(spacing: 10) {
            Button {
                let selectedTracks = tracks.filter { selection.ids.contains($0.id) }
                MusicDownloadLibrary.shared.download(selectedTracks, from: collection, collectionOrder: tracks.map(\.id))
                selection.end()
            } label: {
                Label(L10n.text("Download Selected"), systemImage: "arrow.down.circle")
            }
            .controlButton(prominent: true)
            .disabled(count == 0)
            Text(L10n.text("%lld selected", count)).font(.footnote).foregroundStyle(.secondary)
                .monospacedDigit()
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { choose; download }.fixedSize()
            VStack(alignment: .leading, spacing: 10) { choose; download }
        }
    }

    private func play(from index: Int) {
        store.music.play(MusicQueue(tracks: tracks, start: index, source: feed.title))
    }
}
