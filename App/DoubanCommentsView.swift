import SwiftUI
import TVCore

/// The Douban rating on a video detail page. Only a resolved subject can open comments.
struct DoubanScoreLink: View {
    @Environment(\.openRoute) private var openRoute
    let value: RatingValue?
    let subject: DoubanComments.Subject?
    var size: CGFloat = 14
    /// Opens the detail page's Douban subject editor.
    var match: (() -> Void)?
    /// Shows comments in the page itself (the iPhone watch page, under the playing picture) instead of pushing a page.
    var showComments: ((DoubanComments.Subject) -> Void)? = nil
    /// Ran immediately before the comments page is pushed.
    var beforeOpen: () -> Void = {}
    @State private var showingActions = false
    @State private var pushedSubject: DoubanComments.Subject?

    @ViewBuilder
    var body: some View {
        if subject != nil || match != nil {
            Button {
                showingActions = true
                if let subject {
                    Task { await DoubanComments.prefetch(.short, for: subject) }
                }
            } label: {
                badge.contentShape(Rectangle())
            }
            .confirmationDialog(L10n.text("Douban"), isPresented: $showingActions, titleVisibility: .visible) {
                if let match {
                    Button(L10n.text("Match Douban Title")) { match() }
                        .accessibilityIdentifier("detail.douban.match")
                }
                Button(L10n.text("Comments")) {
                    if let subject { openComments(subject) }
                }
                .disabled(subject == nil)
                .accessibilityIdentifier("detail.douban.comments")
            }
            .navigationDestination(item: $pushedSubject) { subject in
                DoubanCommentsView(subject: subject)
            }
            #if os(tvOS)
            .glassPill(lift: 1.04)
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(value?.label ?? L10n.text("Douban"))
            .accessibilityHint("\(L10n.text("Match Douban Title")), \(L10n.text("Comments"))")
            .accessibilityIdentifier("detail.douban")
        } else {
            badge
        }
    }

    @ViewBuilder private var badge: some View {
        if let value {
            RatingBadge(value: value, size: size)
        } else {
            HStack(spacing: size * 0.22) {
                Image(systemName: "link")
                    .font(.system(size: size * 0.78, weight: .semibold))
                    .frame(width: size * 0.88, height: size * 0.92)
                Text(L10n.text("Douban"))
                    .font(.system(size: size * 0.92, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.secondary)
        }
    }

    private func openComments(_ subject: DoubanComments.Subject) {
        if let showComments {
            showComments(subject)
            return
        }
        beforeOpen()
        if let openRoute {
            openRoute(Route { AnyView(DoubanCommentsView(subject: subject)) })
        } else {
            pushedSubject = subject
        }
    }
}

/// The detail page's ratings, with the Douban link first when available. Badges wrap at the width they are given,
/// so every score stays visible on a phone.
struct DetailRatingRow: View {
    let douban: DoubanScoreLink?
    let values: [RatingValue]
    let size: CGFloat

    var body: some View {
        if douban != nil || !values.isEmpty {
            RatingFlowLayout(spacing: size * 0.62, lineSpacing: size * 0.5) {
                if let douban {
                    DoubanScoreLink(value: douban.value, subject: douban.subject, size: size,
                                    match: douban.match, showComments: douban.showComments, beforeOpen: douban.beforeOpen)
                }
                ForEach(values) { RatingBadge(value: $0, size: size) }
            }
        }
    }
}

/// The iPhone watch page's comments: below the playing picture, so playback continues while they are read.
struct DoubanCommentsPanel: View {
    let subject: DoubanComments.Subject
    let close: () -> Void

    var body: some View {
        DoubanCommentsView(subject: subject, onClose: close)
            .id(subject)
    }
}

private struct DoubanCommentsView: View {
    let subject: DoubanComments.Subject
    var onClose: (() -> Void)? = nil
    @State private var kind = DoubanComments.Kind.short
    @State private var feeds: [DoubanComments.Kind: Feed] = [:]
    @State private var openedReview: DoubanComments.Item?

    private var isInline: Bool { onClose != nil }

    private struct Feed {
        var items: [DoubanComments.Item] = []
        var nextStart: Int? = 0
        var pending = true
        var failed = false
        var attempt = 0
    }

    private struct Request: Equatable {
        let kind: DoubanComments.Kind
        let attempt: Int
    }

    private var request: Request {
        let feed = feeds[kind, default: Feed()]
        return Request(kind: kind, attempt: feed.attempt)
    }

    var body: some View {
        Group {
            if isInline, let openedReview {
                DoubanReviewView(item: openedReview) {
                    withAnimation(.smooth(duration: 0.25)) { self.openedReview = nil }
                }
            } else {
                commentsList
            }
        }
        .task(id: request) { await load(request) }
    }

    @ViewBuilder private var commentsList: some View {
        let feed = feeds[kind, default: Feed()]
        let list = ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(feed.items) { item in
                    if kind == .reviews {
                        if isInline {
                            Button {
                                withAnimation(.smooth(duration: 0.25)) { openedReview = item }
                            } label: {
                                DoubanCommentCard(item: item, opensReview: true)
                            }
                            .glassRow()
                            .accessibilityIdentifier("douban.review.\(item.id)")
                        } else {
                            RouteLink { DoubanReviewView(item: item) } label: {
                                DoubanCommentCard(item: item, opensReview: true)
                            }
                            .glassRow()
                            .accessibilityIdentifier("douban.review.\(item.id)")
                        }
                    } else {
                        DoubanCommentCard(item: item)
                            #if os(tvOS)
                            .focusable()
                            #endif
                    }
                }
                if feed.pending {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                } else if feed.failed {
                    VStack(spacing: 12) {
                        Text(L10n.text("Couldn't Load Douban Comments")).foregroundStyle(.secondary)
                        Button(L10n.text("Try Again")) { requestMore() }.controlButton()
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                } else if feed.nextStart != nil {
                    Button(L10n.text("Load More")) { requestMore() }
                        .controlButton().frame(maxWidth: .infinity).padding(.vertical, 12)
                } else if feed.items.isEmpty {
                    Text(L10n.text(kind == .short ? "No Short Comments" : "No Film Reviews"))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            }
            .tvFocusSection()
            .frame(maxWidth: 930).pageContainer()
        }
        .id(kind)
        if let onClose {
            list
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        DoubanInlineHeader(title: L10n.text("Douban Comments")) { onClose() }
                        tabs
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            list
                .safeAreaInset(edge: .top, spacing: 0) { tabs }
                .screenTitle(L10n.text("Douban Comments"))
                #if os(iOS)
                .toolbar(.visible, for: .navigationBar)
                #endif
                .screenBackdrop()
        }
    }

    private var tabs: some View {
        Group {
            #if os(tvOS)
            HStack(spacing: 12) {
                ForEach(DoubanComments.Kind.allCases, id: \.self) { item in
                    Button(tabName(item)) { kind = item }.glassPill(selected: kind == item)
                }
            }
            .tvFocusSection()
            .frame(maxWidth: 620)
            #else
            Picker(L10n.text("Douban Comments"), selection: $kind) {
                ForEach(DoubanComments.Kind.allCases, id: \.self) { item in
                    Text(tabName(item)).tag(item)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: 340)
            #endif
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Layout.gutter).padding(.vertical, 12)
        .background { Surface() }
        .accessibilityIdentifier("douban.comments.kind")
    }

    private func tabName(_ kind: DoubanComments.Kind) -> String {
        L10n.text(kind == .short ? "Short Comments" : "Film Reviews")
    }

    private func requestMore() {
        var feed = feeds[kind, default: Feed()]
        guard !feed.pending, feed.nextStart != nil else { return }
        feed.pending = true
        feed.failed = false
        feed.attempt += 1
        feeds[kind] = feed
    }

    private func load(_ request: Request) async {
        var feed = feeds[request.kind, default: Feed()]
        guard feed.pending, let start = feed.nextStart else { return }
        do {
            let page = try await DoubanComments.page(request.kind, for: subject, start: start)
            guard !Task.isCancelled else { return }
            var IDs = Set(feed.items.map(\.id))
            feed.items.append(contentsOf: page.items.filter { IDs.insert($0.id).inserted })
            feed.nextStart = page.nextStart
        } catch {
            guard !Task.isCancelled else { return }
            feed.failed = true
        }
        feed.pending = false
        feeds[request.kind] = feed
    }
}

private struct DoubanCommentCard: View {
    let item: DoubanComments.Item
    var opensReview = false
    var fullText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { byline; activity }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { byline; activity }
            }
            if let title = item.title, !title.isEmpty {
                Text(title).font(.headline).multilineTextAlignment(.leading)
            }
            Text(fullText ?? item.text).font(.body)
                .multilineTextAlignment(.leading)
                .lineLimit(opensReview ? 4 : nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
    }

    private var byline: some View {
        HStack(spacing: 8) {
            if let author = item.author, !author.isEmpty { Text(author).font(.subheadline.weight(.semibold)).lineLimit(1) }
            if let stars = item.stars {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in Image(systemName: star <= stars ? "star.fill" : "star") }
                }
                .font(.caption).foregroundStyle(.orange)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("%lld out of 5 stars", stars))
            }
        }
    }

    private var activity: some View {
        HStack(spacing: 10) {
            if let date = item.date { Text(date).monospacedDigit() }
            if let helpful = item.helpful { Text(L10n.text("%lld helpful", helpful)) }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct DoubanReviewView: View {
    let item: DoubanComments.Item
    var onBack: (() -> Void)? = nil
    @State private var text: String?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DoubanCommentCard(item: item, fullText: text)
                if failed {
                    Button(L10n.text("Try Again")) { failed = false; attempt += 1 }
                        .controlButton().frame(maxWidth: .infinity)
                } else if text == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: 930).pageContainer()
        }
        #if os(tvOS)
        .focusable()
        #endif
        Group {
            if let onBack {
                content
                    .safeAreaInset(edge: .top, spacing: 0) {
                        DoubanInlineHeader(title: L10n.text("Film Review")) { onBack() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                content
                    .screenTitle(L10n.text("Film Review"))
                    .screenBackdrop()
            }
        }
        .task(id: attempt) {
            guard text == nil, !failed else { return }
            do {
                let fullText = try await DoubanComments.reviewText(item.id)
                if !Task.isCancelled { text = fullText }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// The pinned back bar of comments shown under the iPhone watch page's picture.
private struct DoubanInlineHeader: View {
    let title: String
    let back: () -> Void

    var body: some View {
        ZStack {
            Text(title).font(.headline).lineLimit(1)
            HStack {
                Button(action: back) {
                    Label(L10n.text("Back"), systemImage: "chevron.backward")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.douban.back")
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background { Surface() }
    }
}
