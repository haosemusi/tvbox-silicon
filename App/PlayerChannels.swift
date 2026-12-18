#if !os(tvOS)
import SwiftUI
import TVCore

/// The player's channel list (#1010): the list the live channel was picked from, to switch channels without leaving the
/// player, and the channel's lines (#679) when it has several. `label` is the button's face in its row's style.
struct PlayerChannelsButton<Label: View>: View {
    let channel: Channel
    let session: PlaybackSession
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerChannelsSheet.offered(for: channel, session: session, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Channel List"))
                .accessibilityLabel(L10n.text("Channel List"))
                .accessibilityIdentifier("player.channels")
        }
    }
}

extension View {
    /// The channel list, on a view that stays while the player's controls come and go, as the episodes sheet is.
    func playerChannelsSheet(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerChannelsSheet(channel: channel, session: session).playerSheet() })
    }
}

/// The channels a group at a time, the playing one marked and scrolled to, with the lines above them. Half the screen
/// on a phone, so the picture stays in view.
struct PlayerChannelsSheet: View {
    let channel: Channel
    let session: PlaybackSession
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var group: String?
    /// The viewer chose a channel here: the sheet closes once it plays.
    @State private var picked = false
    /// Where the channel list is scrolled to, and whether it has finished opening there: while the anchor stays
    /// active, every row crossing it is pulled back to it as the viewer scrolls (#2561).
    @State private var position: String?
    @State private var openingAnchor: UnitPoint = .center
    @State private var settled = false

    static let symbol = "list.bullet.rectangle"

    /// A channel picked from a list of several, or one of several lines.
    @MainActor static func offered(for channel: Channel, session: PlaybackSession, in store: Store) -> Bool {
        store.lineup(for: channel) != nil || session.lines.count > 1 || store.replayLineup(for: channel) != nil
    }

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        NavigationStack {
            content
                .environment(store.guide(for: playing))
                .navigationTitle(store.lineup(for: playing)?.title ?? playing.name)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 560)
        #endif
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }

    private var content: some View {
        let playing = playing
        let lineup = store.lineup(for: playing)
        let groups = lineup?.groups ?? []
        let shown = group.flatMap { groups.contains($0) ? $0 : nil } ?? lineup?.group(for: playing) ?? playing.group
        let items = lineup?.channels(in: shown) ?? []
        // The lines and groups stay put above the channels: in the same scroll view, choosing a group scrolled them away.
        return VStack(spacing: 0) {
            if let live = store.liveChannel(for: playing), store.guide(for: playing) != nil, ProgramCatchup.supports(live) || playing.replay != nil {
                HStack {
                    ProgrammeCatchupButton(channel: live, line: playing.replay == nil ? session.line : 0) {
                        picked = true; store.playing = $0
                    }
                    if playing.replay != nil {
                        Button(L10n.text("Back to Live")) { picked = true; store.playing = live }
                    }
                }
                .padding(16)
            }
            if session.lines.count > 1 || groups.count > 1 {
                VStack(alignment: .leading, spacing: 14) {
                    if session.lines.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Lines")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            SourceStrip(items: session.lines.indices.map { .init(id: "\($0)", name: L10n.text("Line %@", "\($0 + 1)")) },
                                        selection: "\(session.line)") { id in
                                if let index = Int(id) { session.choose(line: index) }
                            }
                            .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                            .padding(.horizontal, -16)
                        }
                    }
                    if groups.count > 1 {
                        SourceStrip(items: groups.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Ungrouped") : $0) }, selection: shown) {
                            group = $0
                        }
                        .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                        .padding(.horizontal, -16)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(items) { item in row(item, current: item.id == playing.id).id(item.id) }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 4)
            }
            .scrollPosition(id: $position, anchor: settled ? nil : openingAnchor)
            // Opens on the channel playing now (#7401), or on a picked group's first channel. `scrollTo` from
            // onAppear came before the sheet had laid out its lazy stack and left a long list at the top, as the
            // episode sheet found (#1173); the position is set once the list appears instead, and the anchor is
            // let go once the lazy stack has placed it, so scrolling afterwards is the viewer's.
            .task(id: shown) {
                let target = items.first { $0.id == playing.id } ?? items.first
                openingAnchor = target?.id == playing.id ? .center : .top
                settled = false
                position = target?.id
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { settled = true }
            }
        }
    }

    private func row(_ item: Channel, current: Bool) -> some View {
        Button {
            guard !current else { return }
            picked = true
            store.playing = item
        } label: {
            HStack(spacing: 12) {
                ChannelLogo(channel: item, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(current ? .body.weight(.semibold) : .body).lineLimit(1)
                    NowOnText(channel: item).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Brand.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? Brand.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// The program guide in the player (#4170): the playing channel's programs a day at a time, the one on now marked with
/// how far in it is and scrolled to, over the picture as the channel list is. The player only said what's on now.
/// Past programs replay only where the playlist declares a catchup template for the channel, as Replay Programs does:
/// a guide alone never offers it. No button without a guide that has the channel.
struct PlayerGuideButton<Label: View>: View {
    let channel: Channel
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerGuideSheet.offered(for: channel, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Program Guide"))
                .accessibilityLabel(L10n.text("Program Guide"))
                .accessibilityIdentifier("player.guide")
        }
    }
}

/// Back to the channel's live picture while one of its past programs replays (#4170), in the player's own controls:
/// the way back was only in the channel list.
struct PlayerBackToLiveButton<Label: View>: View {
    let channel: Channel
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        channel.replay != nil && store.liveChannel(for: channel) != nil
    }

    var body: some View {
        if channel.replay != nil, let live = store.liveChannel(for: channel) {
            Button(action: { store.playing = live }, label: label)
                .help(L10n.text("Back to Live"))
                .accessibilityLabel(L10n.text("Back to Live"))
                .accessibilityIdentifier("player.backToLive")
        }
    }
}

extension View {
    /// The program guide, on a view that stays while the player's controls come and go, as the channel list is.
    func playerGuideSheet(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerGuideSheet(channel: channel, session: session).playerSheet() })
    }
}

/// Half the screen on a phone, so the picture stays in view.
struct PlayerGuideSheet: View {
    let channel: Channel
    let session: PlaybackSession
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    static let symbol = "calendar"

    /// A channel whose playlist's guide has its programs (a per-channel address may: it's asked when the guide opens),
    /// or one of its programs replaying.
    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        guard let guide = store.guide(for: channel), let live = store.liveChannel(for: channel) else { return false }
        if guide.queriesByDay { return true }
        return channel.replay != nil || guide.loadingXMLTV || guide.schedule(for: live)?.isEmpty == false
    }

    /// The channel playing now.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        let playing = playing
        let live = store.liveChannel(for: playing)
        NavigationStack {
            Group {
                if let guide = store.guide(for: playing), let live {
                    PlayerGuideList(guide: guide, live: live, playing: playing, line: session.line)
                } else {
                    EmptyResults(symbol: Self.symbol, title: L10n.text("No Programs"), fills: true)
                }
            }
            .navigationTitle(live?.name ?? playing.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 560)
        #endif
        // A program picked here, or live again: the sheet makes way for the picture.
        .onChange(of: store.playing) { _, _ in dismiss() }
    }
}

/// One channel's guide: the days it has, then the picked day's programs.
private struct PlayerGuideList: View {
    let guide: LiveGuide
    let live: Channel
    let playing: Channel
    /// The line playing, whose catchup template replays when it has one.
    let line: Int
    @Environment(Store.self) private var store
    @State private var day: Date?
    /// A per-channel address's answer for the day shown; an XMLTV guide's schedule is read as it loads.
    @State private var fetched: (request: ScheduleRequest, programmes: [Programme])?
    /// The program picked had left the provider's replay window.
    @State private var expired = false

    private var calendar: Calendar { ProgrammeCatchupModel.calendar(for: guide) }

    private struct ScheduleRequest: Hashable {
        let channel: LiveGuide.RowRequestID
        let day: Date
    }

    private var scheduleRequest: ScheduleRequest { ScheduleRequest(channel: guide.rowRequestID(for: live), day: shown) }

    /// An XMLTV guide's days for the channel (it keeps the past days its catchup declares), today among them; a
    /// per-channel address's days are those Replay Programs asks it for. Oldest first, as a day strip reads.
    private var days: [Date] {
        let today = calendar.startOfDay(for: Date())
        guard !guide.queriesByDay else { return ProgrammeCatchupModel.days(for: live, guide: guide).reversed() }
        var days = Set((guide.schedule(for: live) ?? []).map { calendar.startOfDay(for: $0.start) })
        days.insert(today)
        return days.sorted()
    }

    /// The day picked, else the replaying program's, else today.
    private var shown: Date {
        day ?? playing.replay.map { calendar.startOfDay(for: $0.start) } ?? calendar.startOfDay(for: Date())
    }

    /// The day's programs in order (one that runs past midnight is on both days); nil while asked for.
    private var programmes: [Programme]? {
        let schedule: [Programme]?
        if !guide.queriesByDay {
            schedule = guide.schedule(for: live) ?? (guide.loadingXMLTV ? nil : [])
        } else {
            schedule = fetched.flatMap { $0.request == scheduleRequest ? $0.programmes : nil }
        }
        guard let schedule, let end = calendar.date(byAdding: .day, value: 1, to: shown) else { return schedule }
        return schedule.filter { $0.start < end && $0.end > shown }.sorted { $0.start < $1.start }
    }

    /// The line to replay from: the one playing when it declares catchup, else the first that does.
    private var replayLine: Int {
        let lines = live.lines.indices.filter { ProgramCatchup.supports(live, line: $0) }
        let current = playing.replay == nil ? line : 0
        return lines.contains(current) ? current : lines.first ?? 0
    }

    var body: some View {
        let days = days, request = scheduleRequest
        VStack(spacing: 0) {
            header
            if days.count > 1 {
                SourceStrip(items: days.map { .init(id: Self.key($0), name: ProgrammeCatchupModel.title(of: $0, in: calendar)) },
                            selection: Self.key(request.day)) { id in
                    day = days.first { Self.key($0) == id }; expired = false
                }
                .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                .padding(.top, 12).padding(.bottom, 4)
            }
            TimelineView(.everyMinute) { context in list(at: context.date) }
                .frame(maxHeight: .infinity)
        }
        .task(id: request) {
            guard guide.queriesByDay else { return }
            let answer = await guide.programmes(for: live, on: request.day)
            if !Task.isCancelled { fetched = (request, answer) }
        }
        #if DEBUG
        // `-qaGuideReplay <hours>` replays, once, the program on that many hours ago, as a tap on its row does (#4170).
        .task {
            let hours = UserDefaults.standard.double(forKey: "qaGuideReplay")
            guard hours > 0, !Self.qaReplayed, playing.replay == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let programme = guide.schedule(for: live)?.now(at: Date().addingTimeInterval(-hours * 3600)) else { return }
            Self.qaReplayed = true
            pick(programme, goesLive: false)
        }
        #endif
    }

    /// Live again, or the program replayed when it still can be.
    private func pick(_ programme: Programme, goesLive: Bool) {
        if goesLive { store.playing = live }
        else if let replay = ProgramCatchup.replay(live, programme: programme, line: replayLine) { store.playing = replay }
        else { expired = true }
    }

    #if DEBUG
    @MainActor private static var qaReplayed = false
    #endif

    private static func key(_ day: Date) -> String { "\(Int(day.timeIntervalSince1970))" }

    /// What replays and the way back to live, or how to replay; nothing for a channel without catchup.
    @ViewBuilder private var header: some View {
        if let replay = playing.replay {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Replaying")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(replay.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { store.playing = live } label: {
                    Label(L10n.text("Back to Live"), systemImage: "dot.radiowaves.left.and.right")
                }
                .controlButton(prominent: true)
                .accessibilityIdentifier("player.guide.backToLive")
            }
            .padding(.horizontal, 16).padding(.top, 14)
        } else if ProgramCatchup.supports(live) {
            Label(L10n.text("Choose a program that has ended to replay it."), systemImage: "clock.arrow.circlepath")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 14)
        }
        if expired {
            Text(L10n.text("This program can no longer be replayed.")).font(.footnote).foregroundStyle(Brand.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 8)
        }
    }

    @ViewBuilder private func list(at date: Date) -> some View {
        if let programmes {
            if programmes.isEmpty {
                EmptyResults(symbol: PlayerGuideSheet.symbol, title: L10n.text("No Programs"),
                             message: L10n.text("The program guide has nothing for this channel on this date."), fills: true)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // A day is a few dozen rows: laid out at once, so the scroll lands where it's sent.
                        VStack(spacing: 4) {
                            ForEach(programmes, id: \.self) { row($0, at: date).id($0) }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                    // After the sheet's first layout: sent on appear, the scroll was lost.
                    .task(id: shown) {
                        try? await Task.sleep(for: .milliseconds(80))
                        scroll(proxy, programmes, at: date)
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// To the program replaying, else the one on now, else the day's first.
    private func scroll(_ proxy: ScrollViewProxy, _ programmes: [Programme], at date: Date) {
        let replay = playing.replay
        if let target = programmes.first(where: { $0.start == replay?.start && $0.end == replay?.end })
            ?? programmes.now(at: date) {
            proxy.scrollTo(target, anchor: .center)
        } else if let first = programmes.first {
            proxy.scrollTo(first, anchor: .top)
        }
    }

    @ViewBuilder private func row(_ programme: Programme, at date: Date) -> some View {
        let onNow = programme.start <= date && date < programme.end
        let replaying = playing.replay.map { $0.start == programme.start && $0.end == programme.end } ?? false
        // Checked again when picked: the list can outlive the replay window.
        let replayable = !onNow && !replaying && ProgramCatchup.replay(live, programme: programme, line: replayLine, now: date) != nil
        // While a program replays, the one on now is the way back to live.
        let goesLive = onNow && playing.replay != nil
        let marked = replaying || onNow && playing.replay == nil
        let label = HStack(spacing: 12) {
            Text(programme.start, format: .dateTime.hour().minute()).monospacedDigit()
                .foregroundStyle(.secondary).frame(minWidth: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(programme.title).font(marked ? .body.weight(.semibold) : .body).lineLimit(2)
                    .foregroundStyle(programme.end <= date && !replayable && !replaying ? HierarchicalShapeStyle.secondary : .primary)
                if onNow {
                    ProgressView(value: date.timeIntervalSince(programme.start), total: max(1, programme.end.timeIntervalSince(programme.start)))
                        .tint(Brand.accent)
                }
            }
            Spacer(minLength: 8)
            if replaying {
                Image(systemName: "play.fill").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Replaying"))
            } else if onNow {
                Text(L10n.text("Now On")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            } else if replayable {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Replay Programs"))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(marked ? Brand.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(marked ? .isSelected : [])
        if goesLive || replayable {
            Button { pick(programme, goesLive: goesLive) } label: { label }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.guide.programme")
        } else {
            label
        }
    }
}
#endif

#if os(iOS)
/// The live panel's button in the player's controls: channel switching and the program guide share one
/// button, opening the same four-tab panel as the live detail page.
struct PlayerLivePanelButton<Label: View>: View {
    let channel: Channel
    let session: PlaybackSession
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerLivePanelSheet.offered(for: channel, session: session, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Channels & Guide"))
                .accessibilityLabel(L10n.text("Channels & Guide"))
                .accessibilityIdentifier("player.livePanelButton")
        }
    }
}

extension View {
    /// The live panel sheet, on a view that stays while the player's controls come and go.
    func playerLivePanelSheet(isPresented: Binding<Bool>, channel: Channel, session: PlaybackSession) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) {
            PlayerLivePanelSheet(channel: channel, session: session).playerSheet()
        })
    }
}

/// The live panel over the picture: the same four tabs as the page under the picture.
struct PlayerLivePanelSheet: View {
    let channel: Channel
    let session: PlaybackSession
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The viewer chose a channel or program here: the sheet closes once it plays.
    @State private var picked = false

    @MainActor static func offered(for channel: Channel, session: PlaybackSession, in store: Store) -> Bool {
        let playing = store.playing ?? channel
        let live = store.liveChannel(for: playing) ?? playing
        if let guide = store.guide(for: playing) {
            if guide.queriesByDay || playing.replay != nil || guide.loadingXMLTV
                || guide.schedule(for: live)?.isEmpty == false { return true }
        }
        return store.lineup(for: live) != nil || session.lines.count > 1 || store.replayLineup(for: playing) != nil
    }

    var body: some View {
        let playing = store.playing ?? channel
        NavigationStack {
            ZStack {
                Color(white: 0.075).ignoresSafeArea()
                LiveChannelPanel(channel: channel, session: session) { picked = true }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            .navigationTitle(store.lineup(for: playing)?.title ?? playing.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: store.playing) { _, _ in if picked { dismiss() } }
    }
}

private enum LivePanelTab: String, CaseIterable {
    case groups, channels, programs, lines
}

/// The live detail panel: groups, the selected group's channels, the playing channel's programs and its lines.
struct LiveChannelPanel: View {
    let channel: Channel
    let session: PlaybackSession
    var onPicked: () -> Void = {}
    @Environment(Store.self) private var store
    @State private var tab: LivePanelTab?
    @State private var group: String?
    @State private var showsFavorites = false

    private var playing: Channel { store.playing ?? channel }
    private var live: Channel { store.liveChannel(for: playing) ?? playing }
    private var lineup: LiveLineup? {
        if let lineup = store.lineup(for: live) { return lineup }
        if let lineup = store.liveLineup, lineup.position(of: live) != nil { return lineup }
        return nil
    }
    private var allChannels: [Channel] { lineup?.channels ?? [live] }
    private var currentGroup: String { lineup?.group(for: live) ?? live.group }
    private var groups: [String] { lineup?.groups ?? [currentGroup] }
    private var shownGroup: String {
        if let group, groups.contains(group) { return group }
        return currentGroup
    }
    private var favoriteChannels: [Channel] { allChannels.filter { store.isFavorite($0) } }
    private var shownChannels: [Channel] {
        if showsFavorites { return favoriteChannels }
        if let lineup { return lineup.channels(in: shownGroup) }
        return allChannels.filter { ($0.group.isEmpty ? currentGroup : $0.group) == shownGroup }
    }
    private var lineChannels: [Channel] { session.lines.isEmpty ? [live] : session.lines }
    private var currentLine: Int {
        guard !session.lines.isEmpty else { return 0 }
        return min(max(session.line, 0), session.lines.count - 1)
    }
    private var selectedTab: LivePanelTab { tab ?? defaultTab }
    /// The program guide opens first when the channel has one, as in the reference layout; otherwise
    /// the channel list is the useful first page.
    private var defaultTab: LivePanelTab { store.guide(for: playing) != nil ? .programs : .channels }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            tabBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.livePanel")
        .onChange(of: live.id) { _, _ in
            showsFavorites = false
            group = nil
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabButton(.groups, L10n.text("Group"))
            tabButton(.channels, L10n.text("Channels"))
            tabButton(.programs, L10n.text("Programs"))
            tabButton(.lines, L10n.text("%lld/%lld Lines", currentLine + 1, lineChannels.count))
        }
        .padding(3)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func tabButton(_ value: LivePanelTab, _ title: String) -> some View {
        let selected = selectedTab == value
        return Button {
            withAnimation(.easeOut(duration: 0.18)) { tab = value }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.62)
                .foregroundStyle(selected ? Color(white: 0.08) : Color.white.opacity(0.78))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.94))
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.livePanel.tab.\(value.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        switch selectedTab {
        case .groups: groupsContent
        case .channels: channelsContent
        case .programs: programsContent
        case .lines: linesContent
        }
    }

    private var groupsContent: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !favoriteChannels.isEmpty {
                    panelRow(title: L10n.text("Favorites"), subtitle: L10n.text("Channels: %lld", favoriteChannels.count),
                             selected: showsFavorites, symbol: "heart.fill", id: "player.liveFavorites") {
                        showsFavorites = true
                        group = nil
                        withAnimation(.easeOut(duration: 0.18)) { tab = .channels }
                    }
                    rowDivider
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { pair in
                    let value = pair.element, index = pair.offset
                    panelRow(title: value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value),
                             subtitle: L10n.text("Channels: %lld", channelCount(in: value)),
                             selected: !showsFavorites && shownGroup == value, symbol: nil, id: "player.liveGroup.\(index)") {
                        showsFavorites = false
                        group = value
                        withAnimation(.easeOut(duration: 0.18)) { tab = .channels }
                    }
                    if index < groups.count - 1 { rowDivider }
                }
            }
        }
    }

    private func channelCount(in group: String) -> Int {
        if let lineup { return lineup.channels(in: group).count }
        return allChannels.count
    }

    private func panelRow(title: String, subtitle: String?, selected: Bool, symbol: String?,
                          id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? Brand.rose : Color.white.opacity(0.65))
                        .frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                        .foregroundStyle(.white).lineLimit(2)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                    .font(.system(size: selected ? 16 : 12, weight: .semibold))
                    .foregroundStyle(selected ? Brand.rose : Color.white.opacity(0.3))
            }
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.white.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var rowDivider: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 8)
    }

    private var channelsContent: some View {
        let items = shownChannels
        return Group {
            if items.isEmpty {
                LivePanelEmpty(symbol: "tv", title: L10n.text("No Channels"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                channelRow(item)
                            }
                        }
                    }
                    .task(id: channelsScrollKey(items)) {
                        try? await Task.sleep(for: .milliseconds(60))
                        guard !Task.isCancelled else { return }
                        let target = items.first(where: { $0.id == live.id }) ?? items.first
                        if let target { proxy.scrollTo(target.id, anchor: target.id == live.id ? .center : .top) }
                    }
                }
            }
        }
        .accessibilityIdentifier("player.livePanel.channels")
    }

    private func channelsScrollKey(_ items: [Channel]) -> String {
        "\(live.id)|\(showsFavorites ? "*" : shownGroup)|\(items.count)"
    }

    private func channelRow(_ item: Channel) -> some View {
        let current = item.id == live.id
        return Button {
            guard !current else { return }
            store.playing = item
            onPicked()
        } label: {
            HStack(spacing: 10) {
                ChannelLogo(channel: item, size: 30)
                Text(item.displayName)
                    .font(.system(size: 15, weight: current ? .semibold : .regular))
                    .foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 8)
                if current {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 13)).foregroundStyle(Brand.rose)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? Brand.rose.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(item.id)
        .accessibilityIdentifier("player.liveChannel.\(item.id)")
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    @ViewBuilder private var programsContent: some View {
        LivePanelProgrammes(guide: store.guide(for: playing), live: live, playing: playing,
                            line: session.line, onPicked: onPicked)
            .id(live.id)
    }

    private var linesContent: some View {
        let lines = lineChannels
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { pair in
                    lineRow(pair.element, index: pair.offset)
                    if pair.offset < lines.count - 1 { rowDivider }
                }
            }
        }
        .accessibilityIdentifier("player.livePanel.lines")
    }

    @ViewBuilder private func lineRow(_ item: Channel, index: Int) -> some View {
        let active = index == currentLine
        let selectable = index < session.lines.count && index != session.line
        let label = HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Brand.rose : Color.white.opacity(0.55))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("Line %@", "\(index + 1)"))
                    .font(.system(size: 15, weight: active ? .semibold : .regular))
                    .foregroundStyle(.white)
                let host = item.url.host() ?? item.url.absoluteString
                if !host.isEmpty {
                    Text(host).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if active {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.rose)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? Brand.rose.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
        if selectable {
            Button { session.choose(line: index) } label: { label }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.livePanel.line.\(index)")
        } else {
            label.accessibilityIdentifier("player.livePanel.line.\(index)")
        }
    }
}

/// One channel's programs in the live panel: the days it has, the selected day's programs with the one on
/// now marked, and replay for programs the playlist lets the viewer go back to.
private struct LivePanelProgrammes: View {
    let guide: LiveGuide?
    let live: Channel
    let playing: Channel
    let line: Int
    var onPicked: () -> Void = {}
    @Environment(Store.self) private var store
    @State private var day: Date?
    @State private var fetched: (request: ScheduleRequest, programmes: [Programme])?
    @State private var expired = false

    private struct ScheduleRequest: Hashable {
        let channel: LiveGuide.RowRequestID
        let day: Date
    }

    private var calendar: Calendar {
        var calendar = guide.map(ProgrammeCatchupModel.calendar(for:)) ?? Calendar(identifier: .gregorian)
        calendar.locale = Locale.current
        return calendar
    }

    private var today: Date { calendar.startOfDay(for: Date()) }

    private var days: [Date] {
        guard let guide else { return [today] }
        if guide.queriesByDay {
            return Array(ProgrammeCatchupModel.days(for: live, guide: guide).reversed())
        }
        var days = Set((guide.schedule(for: live) ?? []).map { calendar.startOfDay(for: $0.start) })
        days.insert(today)
        return days.sorted()
    }

    private var shown: Date {
        let options = days
        if let day, options.contains(day) { return day }
        if let start = playing.replay?.start {
            let replayDay = calendar.startOfDay(for: start)
            if options.contains(replayDay) { return replayDay }
        }
        return today
    }

    private var scheduleRequest: ScheduleRequest? {
        guard let guide else { return nil }
        return ScheduleRequest(channel: guide.rowRequestID(for: live), day: shown)
    }

    private var programmes: [Programme]? {
        guard let guide, let request = scheduleRequest else { return nil }
        let schedule: [Programme]?
        if !guide.queriesByDay {
            schedule = guide.schedule(for: live) ?? (guide.loadingXMLTV ? nil : [])
        } else {
            schedule = fetched.flatMap { $0.request == request ? $0.programmes : nil }
        }
        guard let schedule, let end = calendar.date(byAdding: .day, value: 1, to: request.day) else { return schedule }
        return schedule.filter { $0.start < end && $0.end > request.day }.sorted { $0.start < $1.start }
    }

    private var replayLine: Int {
        let lines = live.lines.indices.filter { ProgramCatchup.supports(live, line: $0) }
        let current = playing.replay == nil ? line : 0
        return lines.contains(current) ? current : lines.first ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            if guide != nil {
                dayStrip
            }
            if playing.replay != nil {
                replayHeader
            }
            if expired {
                Text(L10n.text("This program can no longer be replayed."))
                    .font(.caption).foregroundStyle(Brand.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)
            }
            Group {
                if guide == nil {
                    LivePanelEmpty(symbol: "calendar", title: L10n.text("No Programs"),
                                   message: L10n.text("The program guide has nothing for these channels right now."))
                } else if let programmes {
                    if programmes.isEmpty {
                        LivePanelEmpty(symbol: "calendar", title: L10n.text("No Programs"),
                                       message: L10n.text("The program guide has nothing for this channel on this date."))
                    } else {
                        TimelineView(.everyMinute) { context in
                            list(programmes, at: context.date)
                        }
                    }
                } else {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: scheduleRequest) {
            guard let guide, guide.queriesByDay, let request = scheduleRequest else { return }
            let answer = await guide.programmes(for: live, on: request.day)
            guard !Task.isCancelled else { return }
            fetched = (request, answer)
        }
        #if DEBUG
        .task {
            let hours = UserDefaults.standard.double(forKey: "qaGuideReplay")
            guard hours > 0, !Self.qaReplayed, playing.replay == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let guide,
                  let programme = guide.schedule(for: live)?.now(at: Date().addingTimeInterval(-hours * 3600)) else { return }
            Self.qaReplayed = true
            pick(programme, goesLive: false, at: Date())
        }
        #endif
    }

    private var dayStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(days, id: \.self) { value in
                        let selected = calendar.isDate(value, inSameDayAs: shown)
                        let isToday = calendar.isDateInToday(value)
                        Button {
                            day = value
                            expired = false
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(calendar.component(.day, from: value))")
                                    .font(.system(size: 19, weight: .bold)).monospacedDigit()
                                Text(isToday ? L10n.text("Today") : weekday(value))
                                    .font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.78))
                            .frame(width: 48, height: 54)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Brand.rose)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(value)
                        .accessibilityIdentifier("player.livePanel.day.\(Int(value.timeIntervalSince1970))")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
            .task(id: shown) {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(shown, anchor: .center) }
            }
        }
        .padding(.bottom, 8)
    }

    private func weekday(_ date: Date) -> String {
        let index = calendar.component(.weekday, from: date) - 1
        let symbols = calendar.shortWeekdaySymbols
        return symbols.indices.contains(index) ? symbols[index] : date.formatted(.dateTime.weekday(.abbreviated))
    }

    private var replayHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.text("Replaying")).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.55))
                Text(ContentText.display(playing.replay?.title ?? playing.name))
                    .font(.caption.weight(.semibold)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                store.playing = live
                onPicked()
            } label: {
                Label(L10n.text("Back to Live"), systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).frame(minHeight: 30)
                    .background(Brand.rose.opacity(0.2), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.guide.backToLive")
        }
        .padding(.bottom, 6)
    }

    private func list(_ programmes: [Programme], at date: Date) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(programmes.enumerated()), id: \.element) { pair in
                        row(pair.element, at: date)
                            .id(pair.element)
                        if pair.offset < programmes.count - 1 {
                            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 6)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .task(id: scrollKey(programmes)) {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                scroll(proxy, programmes, at: Date())
            }
        }
    }

    private func scrollKey(_ programmes: [Programme]) -> String {
        "\(shown.timeIntervalSince1970)|\(programmes.count)|\(playing.replay?.start.timeIntervalSince1970 ?? -1)"
    }

    private func scroll(_ proxy: ScrollViewProxy, _ programmes: [Programme], at date: Date) {
        let replay = playing.replay
        if let target = programmes.first(where: { $0.start == replay?.start && $0.end == replay?.end })
            ?? programmes.now(at: date) {
            proxy.scrollTo(target, anchor: .center)
        } else if let first = programmes.first {
            proxy.scrollTo(first, anchor: .top)
        }
    }

    @ViewBuilder private func row(_ programme: Programme, at date: Date) -> some View {
        let onNow = programme.start <= date && date < programme.end
        let replaying = playing.replay.map { $0.start == programme.start && $0.end == programme.end } ?? false
        let goesLive = onNow && playing.replay != nil
        let replayable = !onNow && !replaying
            && ProgramCatchup.replay(live, programme: programme, line: replayLine, now: date) != nil
        let marked = replaying || (onNow && playing.replay == nil)
        let past = programme.end <= date
        let label = HStack(alignment: .top, spacing: 10) {
            Text(programme.start, format: .dateTime.hour().minute())
                .font(.system(size: 15, weight: marked ? .bold : .semibold))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(marked ? Brand.rose : Color.white.opacity(0.88))
                .frame(width: 48, alignment: .leading)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(ContentText.display(programme.title))
                    .font(.system(size: 15, weight: marked ? .bold : .semibold))
                    .foregroundStyle(past && !replayable && !replaying ? Color.white.opacity(0.5) : Color.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Text(L10n.text("Duration"))
                    Text("·")
                    Text(L10n.text("%lld min", durationMinutes(programme)))
                }
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.5))
                if onNow && playing.replay == nil {
                    GeometryReader { proxy in
                        let total = max(1, programme.end.timeIntervalSince(programme.start))
                        let fraction = min(1, max(0, date.timeIntervalSince(programme.start) / total))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule().fill(Brand.rose).frame(width: max(2, proxy.size.width * fraction))
                        }
                    }
                    .frame(height: 3)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 6)
            statusView(onNow: onNow, replaying: replaying, replayable: replayable,
                       goesLive: goesLive, past: past)
        }
        .padding(.horizontal, 6).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(marked ? Brand.rose.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(marked ? .isSelected : [])
        if goesLive || replayable {
            Button { pick(programme, goesLive: goesLive, at: date) } label: { label }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.guide.programme")
        } else {
            label
        }
    }

    @ViewBuilder private func statusView(onNow: Bool, replaying: Bool, replayable: Bool, goesLive: Bool, past: Bool) -> some View {
        if replaying {
            HStack(spacing: 4) {
                Image(systemName: "play.fill")
                Text(L10n.text("Replaying"))
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.rose)
        } else if goesLive {
            Text(L10n.text("Back to Live"))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.rose)
                .multilineTextAlignment(.center)
        } else if onNow {
            Text(L10n.text("Live Now"))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.rose)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Brand.rose.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if replayable {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                Text(L10n.text("Replay"))
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.rose)
        } else if past {
            Text(L10n.text("Aired"))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.4))
        } else {
            Text(L10n.text("Upcoming"))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.45))
        }
    }

    private func durationMinutes(_ programme: Programme) -> Int {
        max(1, Int((programme.end.timeIntervalSince(programme.start) / 60).rounded()))
    }

    private func pick(_ programme: Programme, goesLive: Bool, at date: Date) {
        if goesLive {
            store.playing = live
            onPicked()
        } else if let replay = ProgramCatchup.replay(live, programme: programme, line: replayLine, now: date) {
            store.playing = replay
            onPicked()
        } else {
            expired = true
        }
    }

    #if DEBUG
    @MainActor private static var qaReplayed = false
    #endif
}

private struct LivePanelEmpty: View {
    let symbol: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .medium)).foregroundStyle(Color.white.opacity(0.45))
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white.opacity(0.85))
            if let message {
                Text(message)
                    .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.5))
                    .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 20)
    }
}
#endif
