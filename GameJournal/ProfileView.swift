import SwiftUI

struct ProfileView: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dynamicTypeSize) private var textSize
    let sync: JournalSync
    var navigationID: UUID? = nil
    var showAllSessions: (() -> Void)? = nil
    let onShowPlayers: () -> Void
    @State private var today = Date()

    var body: some View {
        let me = store.me
        let journal = store.data
        let calendar = Calendar.current
        let shared = sharing?.confirmedPlays(calendar: calendar) ?? []
        let stats = MeProfileStats(journal: journal, playerID: me.id, calendar: calendar, today: today, shared: shared)

        NavigationStack {
            GeometryReader { area in
                let wide = area.size.width >= 760 && !textSize.isAccessibilitySize
                let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                                   : AnyLayout(VStackLayout(spacing: 16))
                ScrollView {
                    VStack(spacing: 16) {
                        columns {
                            VStack(alignment: .leading, spacing: 8) {
                                StatsCard(player: me, sessions: journal.sessions, shared: shared,
                                          linksToGames: true, onShowPlayers: onShowPlayers)
                                Text("Win rate uses sessions with a recorded winner. Shared wins count.")
                                    .font(.caption)
                                    .foregroundStyle(profileSecondary)
                                    .padding(.horizontal, 4)
                            }
                            .frame(maxWidth: .infinity)
                            WeeklyActivityCard(weeks: stats.weeks, calendar: calendar)
                        }
                        highlights(stats, hasSharedPlays: !shared.isEmpty)
                        ProfileSessionsLink(count: journal.sessions.count, showAllSessions: showAllSessions)
                    }
                    .frame(maxWidth: wide ? 1040 : 680)
                    .padding(.horizontal, 20)
                    .padding(.top, wide ? 24 : 8)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(Theme.cream)
            .navigationTitle(me.name)
            .navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .large : .inline)
            .navigationDestination(for: SessionRoute.self) { $0.destination }
            .toolbarBackground(Theme.cream, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView(sync: sync)
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("profile-settings")
                }
            }
        }
        .task { await sync.refresh(checkAccount: true) }
        .id(navigationID)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = Date()
        }
    }

    private func highlights(_ stats: MeProfileStats, hasSharedPlays: Bool) -> some View {
        let stacked = textSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            ProfileHighlightTile(title: "Most-played game", icon: "dice.fill", emptyLabel: "No games played yet",
                                 highlight: stats.mostPlayedGame, minHeight: stacked ? 0 : 86)
                .accessibilityIdentifier("profile-most-played-game")
            ProfileHighlightTile(title: "Most played with", icon: "person.2.fill",
                                 emptyLabel: hasSharedPlays ? "No companions linked yet" : "No shared sessions yet",
                                 highlight: stats.mostPlayedWith, minHeight: stacked ? 0 : 86)
                .accessibilityIdentifier("profile-most-played-with")
        }
    }
}

struct AnalyticsConsentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let consent: AnalyticsConsent
    var isUpgrade = false
    @State private var promptHeight: CGFloat?

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Button {
                choose(false)
            } label: {
                Text(isUpgrade ? "Keep current analytics" : "Skip for now")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.forest)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .background(Theme.sage, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)

            ScrollView {
                AnalyticsConsentPrompt(includesReplay: consent.offersReplay) { choose(true) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { promptHeight = $0 }
            }
            .frame(maxHeight: promptHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.top, 16)
        .background {
            Theme.sheetShape.fill(Theme.cream).ignoresSafeArea(edges: .bottom)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .presentationBackground(.black.opacity(0.2))
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
        .onAppear {
            if isUpgrade { consent.recordReplayUpgradeShown() }
            else { _ = consent.recordPromptShown() }
        }
    }

    private func choose(_ sharing: Bool) {
        if sharing || !isUpgrade { consent.setSharing(sharing, includeReplay: consent.offersReplay) }
        dismiss()
    }
}

struct AnalyticsConsentPrompt: View {
    @Environment(\.dynamicTypeSize) private var textSize
    var includesReplay = false
    let share: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Share analytics?")
                    .font(.title.bold())
                    .foregroundStyle(Theme.forest)
                    .accessibilityAddTraits(.isHeader)
                Text("Sharing is optional and helps improve Ledger. Change your choice anytime in Settings.")
            }

            disclosure("App usage", icon: "square.grid.2x2.fill",
                       "Screens you visit, actions you take, whether iCloud Sync is on and whether you’ve ever changed your display name on this device.")
            disclosure("Diagnostics", icon: "waveform.path.ecg",
                       "Crash reports, errors and limited logs with app and device details.")
            if includesReplay {
                disclosure("Masked session replay", icon: "record.circle",
                           "Masked screen recordings and taps. Text, photos, system pickers, network details and console output are excluded.")
            }
            Divider()
            disclosure("Excluded from analytics", icon: "book.closed",
                       "We don’t send journal contents like player names, scores, notes or photos.")

            PrivacyPolicyLink()
                .font(.body.weight(.semibold))

            Button(action: share) {
                Text(includesReplay ? "Share analytics including replay" : "Share analytics")
                    .modifier(PrimaryButton())
            }
            .buttonStyle(.plain)
            .multilineTextAlignment(.center)
        }
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    private func disclosure(_ title: LocalizedStringKey, icon: String, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if !textSize.isAccessibilitySize {
                Image(systemName: icon)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Theme.forest)
                    .frame(width: 42, height: 42)
                    .background(Theme.sage, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.forest)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
            }
        }
    }
}

struct ProfileSessionsLink: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    let count: Int
    var showAllSessions: (() -> Void)? = nil

    private var shared: Int { sharing?.received.count ?? 0 }

    var body: some View {
        let loggedLabel = SessionHistoryCount.accessibilityLabel(for: count)
        Group {
            if let showAllSessions {
                Button(action: showAllSessions) { label }
            } else {
                NavigationLink(value: SessionRoute.allSessions) { label }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("See all sessions")
        .accessibilityValue(shared == 0 ? Text(verbatim: loggedLabel) : Text("\(loggedLabel), \(shared) shared"))
        .accessibilityIdentifier("profile-all-sessions")
    }

    private var label: some View {
        let countLabel = (shared == 0 ? Text("\(count) logged") : Text("\(count) logged · \(shared) shared"))
            .font(.subheadline).foregroundStyle(profileSecondary)
        let shape = RoundedRectangle(cornerRadius: 16)
        return HStack(spacing: 12) {
            Image(systemName: "list.bullet").accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("See all sessions")
                    Spacer(minLength: 8)
                    countLabel
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("See all sessions")
                    countLabel
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Theme.forest)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(Theme.sage.opacity(0.72), in: shape)
        .contentShape(shape)
    }
}

private let profileSecondary = Theme.ink.opacity(0.78)

private extension View {
    func profileCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return background(.white.opacity(0.62), in: shape)
            .overlay(shape.strokeBorder(Theme.ink.opacity(0.07)).allowsHitTesting(false))
    }
}

private func sessionCount(_ count: Int) -> String {
    count == 1 ? "1 session" : "\(count.formatted()) sessions"
}

private struct ProfileHighlightTile: View {
    let title: LocalizedStringKey
    let icon: String
    let emptyLabel: LocalizedStringKey
    let highlight: MeProfileStats.Highlight
    let minHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
            }
            if highlight.names.isEmpty {
                Text(emptyLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
            } else {
                Text(highlight.names.formatted(.list(type: .and)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                let count = sessionCount(highlight.count)
                Text(highlight.names.count > 1 ? "\(count) each" : count)
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
                if let shared = highlight.sharedCount, shared > 0 {
                    Text("\(highlight.count - shared) logged · \(shared) shared")
                        .font(.caption)
                        .foregroundStyle(profileSecondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .padding(14)
        .profileCard()
        .accessibilityElement(children: .combine)
    }
}

private struct WeeklyActivityCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption2) private var axisLabelHeight: CGFloat = 12
    let weeks: [MeProfileStats.Week]
    let calendar: Calendar

    private var total: Int { weeks.reduce(0) { $0 + $1.count } }
    private var shortDate: Date.FormatStyle {
        Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if total == 0 {
                Text("No sessions in this period.")
                    .font(.subheadline)
                    .foregroundStyle(profileSecondary)
                    .frame(minHeight: 58, alignment: .leading)
            } else if textSize.isAccessibilitySize {
                ForEach(weeks) { week in
                    Text(weekDescription(week))
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            } else if let first = weeks.first, let current = weeks.last {
                activityAccessibility(chart(first: first, current: current))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .profileCard()
    }

    private var header: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        let totalLabel = Text(sessionCount(total)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.forest)
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sessions per week")
                    .font(.headline)
                    .foregroundStyle(Theme.forest)
                    .accessibilityAddTraits(.isHeader)
                Text("Past \(MeProfileStats.weekCount) weeks")
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if total == 0 || textSize.isAccessibilitySize {
                activityAccessibility(totalLabel)
            } else {
                totalLabel.accessibilityHidden(true)
            }
        }
    }

    private func activityAccessibility(_ content: some View) -> some View {
        let active = weeks.filter { $0.count > 0 }.count
        let activeWeeks = active == 1 ? "1 week" : "\(active) weeks"
        let current = sessionCount(weeks.last?.count ?? 0)
        let summary = "\(sessionCount(total)) over \(MeProfileStats.weekCount) weeks. \(activeWeeks) with play. \(current) this week."
        return content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly activity")
            .accessibilityValue(summary)
            .accessibilityCustomContent("Weekly counts", Text(weeks.map(weekDescription).joined(separator: ". ")))
            .accessibilityIdentifier("profile-weekly-activity")
    }

    private func weekDescription(_ week: MeProfileStats.Week) -> String {
        "Week of \(week.start.formatted(shortDate.year())), \(sessionCount(week.count))"
    }

    private func chart(first: MeProfileStats.Week, current: MeProfileStats.Week) -> some View {
        let maximum = weeks.map(\.count).max() ?? 1
        let plotHeight: CGFloat = 76
        let rule = Theme.ink.opacity(0.13)
        return HStack(alignment: .top, spacing: 8) {
            VStack {
                Text(maximum, format: .number)
                Spacer(minLength: 0)
                Text("0")
            }
            .font(.caption2.monospacedDigit())
            .frame(height: plotHeight + axisLabelHeight)
            .offset(y: -axisLabelHeight / 2)

            VStack(spacing: 7) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Rectangle().fill(rule).frame(height: 1)
                        Spacer(minLength: 0)
                        Rectangle().fill(rule).frame(height: 1)
                    }
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(weeks) { week in
                            if week.count == 0 {
                                Capsule().fill(rule)
                                    .frame(height: 2)
                                    .scaleEffect(x: 0.65, y: 1)
                            } else {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(week.id == current.id ? Theme.rust : Theme.forest)
                                    .frame(height: plotHeight * CGFloat(week.count) / CGFloat(maximum))
                            }
                        }
                    }
                }
                .frame(height: plotHeight)

                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(first.start, format: shortDate)
                        Spacer(minLength: 4)
                        Text(weeks[weeks.count / 2].start, format: shortDate)
                        Spacer(minLength: 4)
                        Text("This week").fontWeight(.semibold)
                    }
                    HStack {
                        Text(first.start, format: shortDate)
                        Spacer(minLength: 4)
                        Text("This week").fontWeight(.semibold)
                    }
                }
                .font(.caption)
            }
        }
        .foregroundStyle(profileSecondary)
    }
}
