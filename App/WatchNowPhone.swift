import SwiftUI
import TVCore

#if !os(tvOS)
/// Watch Now on iPhone and Mac.
struct WatchNowPhonePage: View {
    let config: Subscription
    let sections: Set<HomeSection>

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) { rows }
                .padding(.top, 8)
                .padding(.bottom, 28)
        }
        .modifier(WatchNowRefresh(enabled: sections.contains(.recommendations)))
        .scrollIndicators(.hidden)
        .screenBackdrop()
        .screenTitle(L10n.text("Watch Now"))
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
        #if os(macOS)
        .bandlessToolbar()
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { WatchNowHistoryButton() } }
    }

    @ViewBuilder private var rows: some View {
        if sections.contains(.recommendations) || sections.contains(.continueWatching) {
            RecommendationsView(config: config, showsContinueWatching: sections.contains(.continueWatching),
                                showsRecommendations: sections.contains(.recommendations))
                .pageContainer()
        }
    }
}

/// A section's name, as Discover's on iPhone: the whole line opens all of it.
struct WatchNowPhoneHeading: View {
    @Environment(\.openRoute) private var openRoute
    let title: String
    var route: Route? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        Button {
            if let route { openRoute?(route) } else { action?() }
        } label: {
            HStack {
                Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                Spacer()
                if route != nil || action != nil {
                    Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
                }
            }
            .frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(route == nil && action == nil)
        .padding(.horizontal, DiscoverLayout.gutter)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An action on a title's page as a round glass plate with a word or count under it, as the Apple TV page's plates:
/// one quiet row instead of buttons of every size. `on` fills the symbol in `tint` (liked, favorited, saved).
struct WatchPlateLabel: View {
    let symbol: String
    let caption: String
    var on = false
    var tint: Color = Brand.rose
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: on ? symbol + ".fill" : symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
                .frame(width: 48, height: 48)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
            Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: 62)
        .contentShape(Rectangle())
    }
}
#endif
