import CloudKit
import PostHog
import SwiftUI

private struct OpenSavedSessionKey: EnvironmentKey {
    static let defaultValue: (UUID) -> Void = { _ in }
}

private extension EnvironmentValues {
    var openSavedSession: (UUID) -> Void {
        get { self[OpenSavedSessionKey.self] }
        set { self[OpenSavedSessionKey.self] = newValue }
    }
}

extension EnvironmentValues {
    @Entry var gameCatalog: BGDBClient? = nil
}

@main struct GameJournalApp: App {
    @UIApplicationDelegateAdaptor(SessionSharingAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasBackgrounded = false
    @State private var store: JournalStore
    @State private var sync: JournalSync
    @State private var sharing: SessionSharing
    private let catalog: BGDBClient?

    init() {
        #if DEBUG
        if let store = UITestJournal.open() {
            _store = State(initialValue: store)
            #if targetEnvironment(simulator)
            let cloud = SimulatorJournalCloud()
            catalog = UITestJournal.gameCatalog
            _sharing = State(initialValue: UITestJournal.sessionSharing(journal: store))
            #else
            catalog = nil
            let cloud = CloudKitJournal(containerID: nil)
            _sharing = State(initialValue: SessionSharing(journal: store, containerID: nil))
            #endif
            _sync = State(initialValue: JournalSync(store: store, cloud: cloud))
            return
        }
        #endif
        #if !DEBUG && !targetEnvironment(simulator)
        let store = JournalStore(analytics: .forProductionApp(bundleID: Bundle.main.bundleIdentifier))
        #else
        let store = JournalStore()
        #endif
        #if targetEnvironment(simulator)
        let containerID: String? = nil
        #else
        let containerID = Bundle.main.object(forInfoDictionaryKey: "JournalCloudContainer") as? String
        #endif
        catalog = .live(consent: store.analytics.consent)
        _store = State(initialValue: store)
        _sync = State(initialValue: JournalSync(store: store, cloud: CloudKitJournal(containerID: containerID)))
        let removalsURL = containerID.map { _ in URL.documentsDirectory.appending(path: "shared-session-removals-v1.json") }
        _sharing = State(initialValue: SessionSharing(journal: store, containerID: containerID, removalsURL: removalsURL))
    }

    var body: some Scene {
        WindowGroup {
            let journal = LaunchExperience {
                JournalTabs(sync: sync, sharing: sharing)
            }
            .environment(\.gameCatalog, catalog)
            .environment(store).environment(sharing).tint(Theme.forest).preferredColorScheme(.light)
            .alert("Journal unavailable", isPresented: Binding(get: { store.error != nil }, set: { _ in })) { Button("OK") {} } message: { Text(store.error ?? "") }
            .alert("iCloud sharing unavailable", isPresented: Binding(get: { sharing.ownerError != nil }, set: { if !$0 { sharing.ownerError = nil } })) {
                Button("OK") { sharing.ownerError = nil }
            } message: { Text(sharing.ownerError ?? "") }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await sync.refresh()
                    do { try await Task.sleep(for: .seconds(30)) }
                    catch { return }
                }
            }
            .task(id: store.localRevision) {
                if store.syncEnabled { await sync.refresh() }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active, sharing.isAvailable else { return }
                while !Task.isCancelled {
                    await sharing.refresh()
                    do { try await Task.sleep(for: .seconds(30)) }
                    catch { return }
                }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active, sharing.isAvailable else { return }
                for await connected in sessionSharingConnectivity() { await sharing.connectivityChanged(connected: connected) }
            }
            .task(id: store.localRevision) {
                guard store.localRevision > 0, scenePhase == .active else { return }
                await sharing.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    wasBackgrounded = true
                    sharing.movedToBackground()
                } else if phase == .active && wasBackgrounded {
                    wasBackgrounded = false
                    store.captureAdoption()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                sharing.accountChanged()
                Task { await sharing.refresh() }
                Task { await sync.accountChanged() }
            }

            #if DEBUG && targetEnvironment(simulator)
            let journalWithTestContacts = journal.environment(\.playerContacts, UITestJournal.playerContacts)
            if ProcessInfo.processInfo.arguments.contains("--test-accessibility-text-size") {
                journalWithTestContacts.dynamicTypeSize(.accessibility5)
            } else {
                journalWithTestContacts
            }
            #else
            journal
            #endif
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor private final class SimulatorJournalCloud: JournalCloud {
    private var records: [JournalRecordKey: JournalChange] = [:]

    func currentAccount() async throws -> String? {
        if ProcessInfo.processInfo.environment["TABLETOP_LEDGER_TEST_ICLOUD"] == "signed-out" { return nil }
        return "synthetic-simulator-account"
    }
    func versions(account: String) async throws -> [JournalRecordKey: JournalVersion] { records.mapValues(\.version) }
    func read(_ key: JournalRecordKey, account: String) async throws -> JournalChange {
        guard let record = records[key] else { throw JournalCloudError.conflict }
        return record
    }
    func write(_ change: JournalChange, replacing: JournalVersion?, account: String) async throws {
        guard records[change.key]?.version == replacing else { throw JournalCloudError.conflict }
        records[change.key] = change
    }
}
#endif

// Keep the same selection when iPadOS collapses the split view or the window grows again.
@Observable final class SessionSelection {
    struct Editor: Identifiable {
        let session: GameSession
        var creationSource: SessionCreationSource? = nil
        var id: UUID { session.id }
    }

    var editor: Editor?
    private(set) var route: SessionRoute?
    var column = NavigationSplitViewColumn.sidebar

    private(set) var entry: DetailEntry = .unknown

    func open(_ route: SessionRoute, entry: DetailEntry = .history) {
        self.entry = entry
        self.route = route
        column = .detail
    }

    func reconcile(with routes: [SessionRoute]) {
        if let route, routes.contains(route) { return }
        entry = .unknown
        route = routes.first
        if route == nil { column = .sidebar }
    }
}

struct SessionLink<Label: View>: View {
    @Environment(SessionSelection.self) private var selection: SessionSelection?
    let route: SessionRoute
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let selection {
            let selected = selection.route == route
            Button { selection.open(route) } label: {
                label()
                    .background(selected ? Theme.sage : .clear, in: RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(Theme.forest.opacity(0.6), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink(value: route, label: label)
        }
    }
}

extension SessionLink {
    init(id: UUID, keepsNavigationAfterEdit: Bool, @ViewBuilder label: @escaping () -> Label) {
        self.init(route: .session(id, keepsNavigationAfterEdit: keepsNavigationAfterEdit), label: label)
    }
}

struct JournalTabs: View {
    private enum Tab: Hashable { case history, players, inbox, profile }

    @State private var selectedTab: Tab = .history
    @State private var historyPath: [SessionRoute] = []
    @State private var profileNavigationID: UUID?
    @State private var selection: SessionSelection? = UIDevice.current.userInterfaceIdiom == .pad ? SessionSelection() : nil
    @State private var accepting: SessionInvitation?
    @State private var invitationFailed = false
    @State private var syncOffer = FirstSaveSyncOffer()
    let sync: JournalSync
    let sharing: SessionSharing

    var body: some View {
        let link = SessionSharingAppDelegate.inbox
        let canPrompt = link.invitation == nil && accepting == nil && !invitationFailed
        TabView(selection: $selectedTab) {
            HistoryView(path: $historyPath, isSelected: selectedTab == .history && canPrompt && !syncOffer.isPresenting) {
                profileNavigationID = UUID()
                selectedTab = .profile
            }
            .environment(selection)
            .environment(syncOffer)
            .modifier(SyncOfferPresentation(offer: syncOffer, sync: sync))
            .postHogScreenView("History")
            .tabItem { Label("History", systemImage: "calendar") }
            .tag(Tab.history)
            PlayersView()
                .postHogScreenView("Players")
                .tabItem { Label("Players", systemImage: "person.2") }
                .tag(Tab.players)
            InboxView(sharing: sharing)
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(sharing.inboxActionCount)
                .tag(Tab.inbox)
            ProfileView(sync: sync, navigationID: profileNavigationID,
                        showAllSessions: selection == nil ? nil : showAllSessions) { selectedTab = .players }
                .postHogScreenView("Me")
                .tabItem { Label("Me", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
        }
        .environment(\.openSavedSession) { showSession(.savedSession($0)) }
        .alert("Session invitation", isPresented: Binding(
            get: { link.invitation != nil && accepting == nil && !syncOffer.isPresenting },
            set: { if !$0 { link.invitation = nil } }
        ), presenting: link.invitation) { invitation in
            Button("Accept invitation") { accepting = invitation }
            Button("Not now", role: .cancel) { }
        } message: { _ in
            Text("Accept to view this session. It only counts in your stats if you confirm you played.")
        }
        .alert("Couldn’t open invitation", isPresented: $invitationFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check your connection and reopen the invitation to try again.")
        }
        .overlay {
            if accepting != nil {
                ProgressView("Accepting invitation…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 18))
            }
        }
        .task(id: link.invitation?.id) {
            if let invitation = link.invitation { await sharing.markOpenedLink(invitation) }
        }
        .task(id: accepting?.id) {
            guard let accepting else { return }
            defer { self.accepting = nil }
            do {
                let id = try await sharing.acceptLink(accepting)
                showSession(.sharedSession(id))
            } catch where !Task.isCancelled {
                invitationFailed = true
            } catch { }
        }
    }

    private func showSession(_ route: SessionRoute) {
        if let selection {
            historyPath = []
            if case let .savedSession(id) = route {
                selection.open(.session(id), entry: .afterSave)
            } else {
                selection.open(route)
            }
        } else if historyPath != [route] {
            historyPath = [route]
        }
        selectedTab = .history
    }

    private func showAllSessions() {
        selection?.column = .sidebar
        historyPath = [.allSessions]
        selectedTab = .history
    }
}
enum SessionRoute: Hashable {
    case savedSession(UUID)
    case session(UUID, keepsNavigationAfterEdit: Bool = false)
    case sharedSession(String)
    case allSessions, allSharedSessions
    case gamesPlayed(window: Range<Date>? = nil)
    case gameHistory(String, window: Range<Date>? = nil)
    case players(window: Range<Date>)
    case player(Player, window: Range<Date>? = nil)

    @MainActor var destination: some View { destination(entry: .history) }

    @MainActor @ViewBuilder func destination(entry: DetailEntry) -> some View {
        switch self {
        case .savedSession(let id):
            SessionDetail(sessionID: id, entry: .afterSave).postHogScreenView("Session Detail")
        case .session(let id, let keepsNavigationAfterEdit):
            SessionDetail(sessionID: id, entry: entry, keepsNavigationAfterEdit: keepsNavigationAfterEdit).postHogScreenView("Session Detail")
        case .sharedSession(let id):
            ReceivedSessionView(id: id)
        case .allSessions, .allSharedSessions:
            AllSessionsView(sharedOnly: self == .allSharedSessions).postHogScreenView("All Sessions")
        case .gamesPlayed(let window):
            GamesPlayedView(window: window)
        case .gameHistory(let key, let window):
            GameHistoryView(gameKey: key, window: window)
        case .players(let window):
            PlayersList(window: window)
        case .player(let player, let window):
            PlayerDetail(player: player, window: window)
        }
    }
}

struct HistoryView: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.calendar) private var calendar
    @Environment(\.launchHeaderVisible) private var launchFinished
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SessionSelection.self) private var selection: SessionSelection?
    @Environment(\.horizontalSizeClass) private var widthClass
    // Reserve room for a wrapping subtitle, keeping the original 165-point artwork at standard sizes.
    @ScaledMetric(relativeTo: .subheadline) private var subtitleHeight: CGFloat = 76
    @Binding var path: [SessionRoute]
    var isSelected = true
    let openMe: () -> Void
    @State private var editing: GameSession?
    @Environment(FirstSaveSyncOffer.self) private var syncOffer: FirstSaveSyncOffer?
    @State private var savedSession: JournalStore.SavedSession?
    @State private var splitVisibility = NavigationSplitViewVisibility.automatic
    @State private var analyticsPromptVisible = false

    private var isHistoryRoot: Bool { isSelected && path.isEmpty && editing == nil && selection?.editor == nil }

    var body: some View {
        let sessions = SessionFilters().listItems(in: store.data, shared: sharing?.visibleRecaps ?? [], calendar: calendar)
        // All Sessions owns the selection while its filters are active.
        let historyRoutes = path == [.allSessions] ? nil : sessions.map(\.route)
        Group {
            if let selection {
                @Bindable var selection = selection
                NavigationSplitView(columnVisibility: $splitVisibility, preferredCompactColumn: $selection.column) {
                    history(sessions)
                        .navigationSplitViewColumnWidth(min: 350, ideal: 400, max: 480)
                } detail: {
                    NavigationStack {
                        if let route = selection.route {
                            route.destination(entry: selection.entry)
                                .navigationDestination(for: SessionRoute.self) { $0.destination }
                        } else {
                            ContentUnavailableView("No session selected", systemImage: "dice",
                                description: Text("Choose a session from History or log a new game."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Theme.cream)
                        }
                    }
                    .id(selection.route)
                }
                .navigationSplitViewStyle(.balanced)
                .onChange(of: historyRoutes, initial: true) { _, routes in
                    if let routes { selection.reconcile(with: routes) }
                }
                // The sidebar and detail may be rebuilt when a window narrows. Keep
                // the editor above both columns so that unsaved changes survive.
                .fullScreenCover(item: $selection.editor, onDismiss: openNewSession) { draft in
                    NavigationStack {
                        SessionEditor(session: draft.session, players: store.data.players,
                                      creationSource: draft.creationSource ?? .manual) { saved in
                            if draft.creationSource != nil { savedSession = saved }
                        }
                    }
                }
            } else {
                history(sessions)
            }
        }
        .onChange(of: isHistoryRoot && launchFinished && scenePhase == .active && store.error == nil,
                  initial: true) { _, ready in
            #if DEBUG && targetEnvironment(simulator)
            if ready, let saved = UITestJournal.saveFirstSessionIfRequested(in: store) {
                savedSession = saved
                openNewSession()
            }
            #endif
            if ready, store.analytics.consent?.choice == .unprompted {
                analyticsPromptVisible = true
            }
        }
        // A floating detent scales down the text and tap targets. Keep the consent sheet
        // at its natural size over a dimmed, noninteractive History screen.
        .fullScreenCover(isPresented: $analyticsPromptVisible) {
            if let consent = store.analytics.consent {
                AnalyticsConsentSheet(consent: consent)
            }
        }
    }

    private func history(_ sessions: [SessionListItem]) -> some View {
        let height = selection == nil ? 165 : max(165, 89 + subtitleHeight)
        return NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 0) {
                    GeometryReader { proxy in
                        let offset = proxy.frame(in: .named("journalScroll")).minY
                        let stretch = max(0, offset)
                        ForestHeader(stretch: stretch)
                            .frame(height: height + stretch)
                            .offset(y: offset > 0 ? -offset : -offset * 0.28)
                    }
                    .frame(height: height)

                    VStack(alignment: .leading, spacing: 18) {
                        TimelineView(.everyMinute) { context in
                            #if DEBUG && targetEnvironment(simulator)
                            let now = UITestJournal.historyReferenceDate ?? context.date
                            #else
                            let now = context.date
                            #endif
                            let summary = HistorySummary(playerID: store.me.id, sessions: store.data.sessions,
                                                         now: now, calendar: calendar,
                                                         shared: sharing?.confirmedPlays(calendar: calendar) ?? [])
                            HistorySummaryCard(summary: summary, openMe: openMe)
                        }
                        recentSessions(sessions)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                    .background(Theme.cream, in: Theme.sheetShape)
                    .padding(.top, -26)
                }
            }
            .coordinateSpace(name: "journalScroll")
            .scrollBounceBehavior(.always)
            .background(Theme.cream)
            .navigationBarTitleDisplayMode(.inline)
            // Leave the window controls above the artwork when the iPad tab bar moves to the bottom.
            .toolbar(selection != nil && widthClass == .compact ? .visible : .hidden, for: .navigationBar)
            .navigationDestination(for: SessionRoute.self) { $0.destination }
            .safeAreaInset(edge: .bottom) { logGame }
            .sheet(item: $editing, onDismiss: openNewSession) { draft in
                NavigationStack {
                    SessionEditor(session: draft, players: store.data.players) { savedSession = $0 }
                }
            }
        }
    }

    private func openNewSession() {
        guard let savedSession else { return }
        self.savedSession = nil
        if let selection {
            path = []
            selection.open(.session(savedSession.id), entry: .afterSave)
        } else {
            path = [.savedSession(savedSession.id)]
        }
        if savedSession.shouldOfferSync, !store.syncEnabled, isSelected, !analyticsPromptVisible {
            // On narrower iPads the open History sidebar overlays the saved detail and recovery message.
            splitVisibility = .automatic
            syncOffer?.present(for: savedSession.id)
        }
    }

    private func recentSessions(_ sessions: [SessionListItem]) -> some View {
        let count = sessions.count
        let footer: LocalizedStringKey = count == 1 ? "See all \(count) session" : "See all \(count) sessions"

        return VStack(alignment: .leading, spacing: 10) {
            Text("Recent sessions")
                .font(.title2.bold())
                .foregroundStyle(Theme.forest)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                if sessions.isEmpty {
                    Text("No sessions yet")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    rowSeparator
                }
                ForEach(sessions.prefix(3)) { session in
                    SessionLink(route: session.route) { sessionRow(session) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(session.identifier(in: "history"))
                    rowSeparator
                }
                NavigationLink(value: SessionRoute.allSessions) {
                    HStack(spacing: 8) {
                        Text(footer)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        recentChevron
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("open-all-sessions")
            }
            .background(.white.opacity(0.58), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Theme.ink.opacity(0.08))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func sessionRow(_ session: SessionListItem) -> some View {
        let count = session.playerCount
        let players: LocalizedStringKey = count == 1 ? "\(count) player" : "\(count) players"
        let date = session.date
        let label = Text("\(session.game), \(date, format: .dateTime.month(.wide).day().year()), \(Text(players))")

        return HStack(spacing: 12) {
            if let photo = session.loggedSession?.primaryPhoto {
                PhotoTile(data: photo, maximumDimension: 160)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(session.game).font(.headline).foregroundStyle(Theme.forest)
                Text("\(date, format: .dateTime.month(.abbreviated).day()) · \(Text(players))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if case .shared = session { SharedSessionBadge() }
            recentChevron
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 61)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(session.loggedSession == nil ? Text("\(label), Shared, read-only") : label)
    }

    private var rowSeparator: some View {
        Rectangle().fill(Theme.ink.opacity(0.09))
            .frame(height: 1)
            .padding(.horizontal, 16)
            .accessibilityHidden(true)
    }

    private var recentChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.forest.opacity(0.67))
            .accessibilityHidden(true)
    }

    private var logGame: some View {
        Button {
            let session = GameSession(entries: [Entry(playerID: store.me.id)])
            if let selection {
                selection.editor = .init(session: session, creationSource: .manual)
            } else {
                editing = session
            }
        } label: {
            Label("Log game", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(Theme.rust, in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(Theme.cream.opacity(0.96))
    }
}

private struct HistorySummaryCard: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: HistorySummary
    let openMe: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            metrics
        }
        .padding(20)
        .foregroundStyle(Theme.cream)
        .background(
            LinearGradient(colors: [Theme.forest, Color(red: 0.17, green: 0.33, blue: 0.24)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private var heading: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        let rangeFormat = Date.IntervalFormatStyle(calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()

        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text("Last 30 days")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(summary.start..<summary.today, format: rangeFormat)
                    .font(.caption)
                    .foregroundStyle(Theme.cream.opacity(0.82))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: openMe) {
                HStack(spacing: 6) {
                    Text("Full stats").fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Theme.cream.opacity(0.15), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var metrics: some View {
        StatsMetrics {
            StatsMetric("Games played", value: summary.stats.played.formatted(),
                        action: .link(.gamesPlayed(window: summary.window)))
            StatsMetric("Played with", value: summary.companionCount.formatted(),
                        action: .link(.players(window: summary.window)))
            StatsMetric("Win rate", value: summary.stats.rate)
        }
    }
}

struct StatsCard: View {
    let player: Player
    let sessions: [GameSession]
    var shared: [SharedPlay] = []
    var period: LocalizedStringKey? = "All time"
    var linksToGames = false
    var onShowPlayers: (() -> Void)? = nil

    var body: some View {
        let stats = PlayerStats.calculate(player.id, sessions: sessions, shared: player.isMe ? shared : [])
        let playedWith = PlayerStats.companionCount(player.id, sessions: sessions, shared: player.isMe ? shared : [])

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.isMe ? "Your stats" : "\(player.name)’s stats")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let period {
                    Text(period).font(.caption).opacity(0.8)
                }
            }
            StatsMetrics {
                StatsMetric("Games played", value: stats.played.formatted(), icon: "dice.fill",
                            action: linksToGames ? .link(.gamesPlayed()) : nil)
                    .accessibilityIdentifier(linksToGames ? "profile.games-played" : "player.games-played")
                StatsMetric("Played with", value: playedWith.formatted(), icon: "person.2",
                            action: onShowPlayers.map { .button($0, hint: "Opens the Players tab.") })
                StatsMetric("Win rate", value: stats.rate, icon: "trophy")
            }
        }
        .padding(20)
        .foregroundStyle(Theme.cream)
        .background(
            LinearGradient(colors: [Theme.forest, Theme.forest.opacity(0.9)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }
}

private struct StatsMetrics<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    // Three 88-point tiles and two 6-point gaps at the default text size.
    @ScaledMetric(relativeTo: .caption) private var minimumGridWidth: CGFloat = 276
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !textSize.isAccessibilitySize {
                let column = GridItem(.flexible(minimum: 0), spacing: 6, alignment: .top)
                LazyVGrid(columns: Array(repeating: column, count: 3)) { content }
                    .frame(minWidth: minimumGridWidth)
            }
            VStack(alignment: .leading, spacing: 10) { content }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StatsMetric: View {
    enum Action {
        case link(SessionRoute)
        case button(() -> Void, hint: LocalizedStringKey)
    }

    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .title2) private var titleHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var captionHeight: CGFloat = 16
    let label: LocalizedStringKey
    let value: String
    let icon: String?
    let action: Action?

    init(_ label: LocalizedStringKey, value: String, icon: String? = nil, action: Action? = nil) {
        self.label = label
        self.value = value
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Group {
            switch action {
            case .link(let route):
                NavigationLink(value: route) { tile }
            case .button(let action, let hint):
                Button(action: action) { tile }
                    .accessibilityHint(Text(hint))
            case nil:
                tile.accessibilityElement(children: .ignore)
            }
        }
        .buttonStyle(StatsMetricButtonStyle())
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
    }

    private var tile: some View {
        let compact = !textSize.isAccessibilitySize
        return VStack(alignment: compact ? .center : .leading, spacing: 7) {
            if let icon {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(Color(red: 0.91, green: 0.80, blue: 0.53))
                    .frame(height: titleHeight)
                    .accessibilityHidden(true)
            }
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .frame(height: compact ? titleHeight : nil)
            HStack(spacing: 4) {
                Text(label)
                    .foregroundStyle(Theme.cream.opacity(icon == nil && action == nil ? 0.86 : 1))
                    .fixedSize(horizontal: false, vertical: true)
                if action != nil {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(.caption.weight(icon == nil ? .medium : .regular))
            .frame(height: compact ? captionHeight : nil)
        }
        .lineLimit(compact ? 1 : nil)
        .minimumScaleFactor(compact ? 0.8 : 1)
        .foregroundStyle(Theme.cream)
        .multilineTextAlignment(compact ? .center : .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: compact ? .center : .leading)
        .background(action == nil ? .clear : Theme.cream.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

private struct StatsMetricButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
    }
}

extension View {
    @ViewBuilder func historyStatsSubtitle(for window: Range<Date>?) -> some View {
        if window != nil {
            safeAreaInset(edge: .top, spacing: 0) {
                Text("Last 30 days")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Theme.cream)
            }
            .toolbar(.visible, for: .navigationBar)
        } else {
            self
        }
    }
}
private struct PlayerCountLabel: View {
    let count: Int

    var body: some View {
        Label(count == 1 ? "1 player" : "\(count) players", systemImage: "person.2")
    }
}

struct SessionCard: View {
    @Environment(JournalStore.self) var store
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.dynamicTypeSize) private var textSize
    let session: SessionListItem

    var body: some View {
        let stacked = textSize.isAccessibilitySize && UIDevice.current.userInterfaceIdiom == .pad
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                             : AnyLayout(HStackLayout(spacing: 13))
        let photo = session.loggedSession?.primaryPhoto
        layout {
            if !stacked || photo != nil {
                PhotoTile(data: photo)
                    .frame(width: stacked ? nil : 82, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(session.game).font(.headline).foregroundStyle(Theme.forest)
                Text(session.date, format: Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: timeZone))
                    .font(.caption).foregroundStyle(.secondary)
                PlayerCountLabel(count: session.playerCount).font(.caption)
                switch session {
                case .logged(let logged):
                    if logged.rating > 0 { Stars(rating: logged.rating).font(.caption) }
                    let winners = logged.entries.filter(\.isWinner)
                    if !winners.isEmpty { Label(winners.map { store.name($0.playerID) }.joined(separator: ", "), systemImage: "trophy.fill").font(.caption2.bold()).foregroundStyle(Theme.forest).lineLimit(2) }
                case .shared:
                    SharedSessionBadge()
                }
            }
            if !stacked {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.ink.opacity(0.07)))
        .shadow(color: Theme.ink.opacity(0.06), radius: 3, y: 2)
    }
}
struct SessionDetail: View {
    private enum SharePreview: Hashable, Identifiable {
        case image
        case invite

        var id: Self { self }
    }

    private enum Sheet: Identifiable {
        case replay(GameSession)
        case recap(SessionRecap)
        case invite(UUID)

        var id: UUID {
            switch self {
            case .replay(let draft): draft.id
            case .recap(let recap): recap.id
            case .invite(let sessionID): sessionID
            }
        }
    }

    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSavedSession) private var openSavedSession
    @Environment(FirstSaveSyncOffer.self) private var syncOffer: FirstSaveSyncOffer?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(SessionSelection.self) private var selection: SessionSelection?
    @State private var confirmingDeletion = false
    @State private var deletionError: String?
    @State private var sheet: Sheet?
    @State private var namePrompt: SharePreview?
    @State private var previewAfterPrompt: SharePreview?
    @State private var sessionToEdit: GameSession?
    @State private var savedSessionID: UUID?
    @State private var usage = DetailUsage()
    let sessionID: UUID
    var entry: DetailEntry = .unknown
    var keepsNavigationAfterEdit = false
    var playerRequestID: String?
    private var session: GameSession? { store.data.sessions.first { $0.id == sessionID } }
    var body: some View {
        Group {
            if let session {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        let metadata = selection != nil && !textSize.isAccessibilitySize
                            ? AnyLayout(HStackLayout(spacing: 22))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                        metadata {
                            Label(session.date.formatted(date: .long, time: .omitted), systemImage: "calendar")
                            PlayerCountLabel(count: session.entries.count)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        if let syncOffer, syncOffer.sessionID == sessionID, !store.syncEnabled,
                           let problem = syncOffer.problem {
                            SyncOfferProblem(status: problem) { syncOffer.problem = nil }
                        }
                        HostPlayerRequests(sessionID: sessionID, requestID: playerRequestID)
                        OwnerSessionSharingRow(session: session) { requestPreview(.invite) }
                        AutomaticAccess(session: session)
                        if !session.expansions.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Expansions played", systemImage: "square.3.layers.3d.top.filled")
                                    .font(.headline).foregroundStyle(Theme.forest)
                                Text(verbatim: session.expansionNames)
                            }
                        }
                        if !session.photos.isEmpty { SessionGallery(photos: session.photos) }
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Players & scores").font(.headline)
                            RecapScores(
                                players: session.entries.map {
                                    .init(displayName: store.playerLabel($0.playerID),
                                          score: session.finalScore(for: $0), isWinner: $0.isWinner)
                                },
                                categories: SharedSessionRecap.Category.rows(for: session),
                                spacing: 14
                            ) { index in
                                let entry = session.entries[index]
                                let finalScore = session.finalScore(for: entry)
                                let stacked = textSize.isAccessibilitySize && UIDevice.current.userInterfaceIdiom == .pad
                                let row = stacked
                                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                    : AnyLayout(HStackLayout(spacing: 12))
                                row {
                                    Image(systemName: entry.isWinner ? "trophy.fill" : "person.crop.circle")
                                        .foregroundStyle(entry.isWinner ? Theme.gold : Theme.forest.opacity(0.6))
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(store.playerLabel(entry.playerID)).font(.body.weight(.medium))
                                        if entry.isWinner { Text("Winner").font(.caption).foregroundStyle(Theme.gold) }
                                    }
                                    if !stacked { Spacer() }
                                    Text(finalScore ?? String(localized: "No score"))
                                        .font(finalScore == nil ? .caption : .title3.weight(.semibold))
                                        .foregroundStyle(finalScore == nil ? .secondary : Theme.ink)
                                }
                            }
                            if !session.entries.contains(where: \.isWinner) {
                                Text("No winner recorded").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(18).background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Session enjoyment").font(.headline)
                            if session.rating > 0 { Stars(rating: session.rating).font(.title3) }
                            else { Text("Not rated").foregroundStyle(.secondary) }
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Notes").font(.headline)
                            Text(session.notes.isEmpty ? "No notes for this session." : session.notes)
                                .foregroundStyle(session.notes.isEmpty ? .secondary : Theme.ink)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(22)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("session-detail-scroll")
                .onChange(of: entry, initial: true) { _, entry in
                    if let event = usage.appear(entry) { store.analytics.capture(event) }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Play Again", systemImage: "arrow.clockwise") {
                                let draft = session.playAgainDraft()
                                if let selection {
                                    selection.editor = .init(session: draft, creationSource: .playAgain)
                                } else {
                                    sheet = .replay(draft)
                                }
                                store.analytics.capture(.playAgainUsed)
                            }
                            .accessibilityHint("Opens a new session with the same game and players")

                            Button("Share recap", systemImage: "square.and.arrow.up") {
                                requestPreview(.image)
                            }

                            Button("Edit", systemImage: "pencil") {
                                if let selection {
                                    selection.editor = .init(session: session)
                                } else {
                                    sessionToEdit = session
                                }
                            }

                            Divider()
                            Button("Delete session", systemImage: "trash", role: .destructive) {
                                confirmingDeletion = true
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("Session actions")
                        .accessibilityIdentifier("session-actions")
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }
            .background(Theme.cream)
            .navigationTitle(session?.game ?? String(localized: "Session"))
            .navigationBarTitleDisplayMode(selection == nil ? .inline : .large)
            .toolbar(.visible, for: .navigationBar)
            .alert("Delete this session?", isPresented: $confirmingDeletion) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    do {
                        try store.deleteSession(sessionID)
                        if selection == nil { dismiss() }
                    }
                    catch { deletionError = error.localizedDescription }
                }
            } message: {
                Text("This removes the session and its attached photos from your journal.")
            }
            .alert("Couldn’t delete session", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
                Button("OK") { deletionError = nil }
            } message: { Text(deletionError ?? "") }
            // Finish closing the editor before replacing the History path.
            // Popping a nested destination and changing its parent stack in
            // the same update can leave the old list behind the saved detail.
            .fullScreenCover(item: $sessionToEdit, onDismiss: openSavedDetail) { session in
                NavigationStack {
                    SessionEditor(session: session, players: store.data.players) { savedSessionID = $0.id }
                }
            }
            .sheet(item: $namePrompt, onDismiss: resumePreview) { preview in
                ShareNameSheet {
                    UserDefaults.standard.set(true, forKey: shareNameChoiceKey)
                    previewAfterPrompt = preview
                    namePrompt = nil
                }
            }
            .sheet(item: $sheet, onDismiss: openSavedDetail) { sheet in
                switch sheet {
                case .replay(let draft):
                    NavigationStack {
                        SessionEditor(session: draft, players: store.data.players, creationSource: .playAgain) {
                            savedSessionID = $0.id
                        }
                    }
                case .invite(let sessionID):
                    GroupInvitationView(sessionID: sessionID)
                        .presentationDragIndicator(.visible)
                case .recap(let recap):
                    SessionRecapSheet(recap: recap, analytics: store.analytics)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
    }

    // One local decision per self-player, shared by all sessions and both formats.
    private var shareNameChoiceKey: String { "sessionShareNameChosen.\(store.me.id.uuidString)" }

    private func requestPreview(_ preview: SharePreview) {
        if store.me.usesDefaultSelfName && !UserDefaults.standard.bool(forKey: shareNameChoiceKey) {
            namePrompt = preview
        } else {
            openPreview(preview)
        }
    }

    // Wait for the name prompt to dismiss before presenting either share sheet.
    // Closing or swiping down without choosing leaves no preview queued.
    private func resumePreview() {
        guard let preview = previewAfterPrompt else { return }
        previewAfterPrompt = nil
        openPreview(preview)
    }

    private func openPreview(_ preview: SharePreview) {
        guard let session else { return }
        switch preview {
        case .image:
            PostHogSDK.shared.capture("session_recap_opened", properties: ["has_photo": !session.photos.isEmpty])
            sheet = .recap(SessionRecap(session: session, store: store))
        case .invite:
            sheet = .invite(session.id)
        }
    }

    private func openSavedDetail() {
        guard let savedSessionID else { return }
        self.savedSessionID = nil
        if keepsNavigationAfterEdit && savedSessionID == sessionID { return }
        openSavedSession(savedSessionID)
    }
}
struct PlayersView: View {
    var body: some View {
        NavigationStack {
            PlayersList()
                .navigationDestination(for: SessionRoute.self) { $0.destination }
        }
    }
}

private struct PlayersList: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    var window: Range<Date>? = nil

    var body: some View {
        let sessions = store.data.sessions(in: window)
        let logged = window.map { _ in PlayerStats.companionSessionCounts(store.me.id, sessions: sessions) }
        let shared = sharing?.confirmedPlays(calendar: .current, in: window) ?? []
        let linked = PlayerStats.sharedCompanionCounts(store.me.id, shared: shared)
        let connectedPlayerIDs = window == nil ? (sharing?.connectedPlayerIDs ?? []) : []
        let players = store.data.players
            .filter { !$0.isMe && (logged == nil || logged?[$0.id] != nil || linked[$0.id] != nil) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        List(players) { player in
            let local = logged.map { $0[player.id, default: 0] } ?? PlayerStats.calculate(player.id, sessions: sessions).played
            let name = player.displayName(in: store.data.players)
            let count = linked[player.id].map { Text("\(local) logged · \($0) shared") } ?? Text("\(local) games together")
            NavigationLink(value: SessionRoute.player(player, window: window)) {
                if connectedPlayerIDs.contains(player.id) {
                    ConnectedPlayerRow(name: name, count: count)
                } else {
                    HStack {
                        Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(Theme.forest)
                        VStack(alignment: .leading) {
                            Text(name).font(.headline)
                            count.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.55))
        }
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .overlay {
            if players.isEmpty {
                ContentUnavailableView("Your gaming circle", systemImage: "person.2",
                                       description: Text("Add players while logging a session. They’ll appear here automatically."))
            }
        }
        .navigationTitle("Players")
        .navigationBarTitleDisplayMode(.inline)
        .historyStatsSubtitle(for: window)
    }
}

private struct ConnectedPlayerRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 34
    let name: String
    let count: Text

    var body: some View {
        let title = Text(name).font(.headline)
        let connection = Text("Connected for sharing")
        let status = connection.fontWeight(.semibold).foregroundStyle(Theme.forest)
        let games = count.foregroundStyle(.secondary)
        let stacked = VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 6 : 2) {
            status
            games
        }

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        linkIcon
                        title
                    }
                    stacked
                }
            } else {
                HStack {
                    linkIcon.padding(3)
                    VStack(alignment: .leading) {
                        title
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                status
                                Text("·").foregroundStyle(.secondary)
                                games
                            }
                            stacked
                        }
                    }
                }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text("\(connection), \(count)"))
    }

    private var linkIcon: some View {
        let size = min(iconSize, 50)
        return Image(systemName: "link")
            .font(.body.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(Theme.forest)
            .frame(width: size, height: size)
            .background(Theme.sage, in: Circle())
    }
}

struct PlayerDetail: View {
    @Environment(JournalStore.self) var store
    @Environment(\.dismiss) private var dismiss
    var player: Player
    var window: Range<Date>? = nil
    @State private var confirmingDeletion = false
    @State private var deletionError: String?

    var body: some View {
        let sessions = store.data.sessions(in: window)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatsCard(player: player, sessions: sessions, period: window == nil ? "All time" : nil)
                Text("Win rates include sessions with a recorded winner. Ties and team wins count as wins for each selected winner.").font(.caption).foregroundStyle(.secondary)
                if !player.isMe {
                    let shared = sessions.filter { s in s.entries.contains { $0.playerID == player.id } && s.entries.contains { $0.playerID == store.me.id } }
                    let myWins = shared.filter { s in s.entries.contains { $0.playerID == store.me.id && $0.isWinner } && !s.entries.contains { $0.playerID == player.id && $0.isWinner } }.count
                    let theirWins = shared.filter { s in s.entries.contains { $0.playerID == player.id && $0.isWinner } && !s.entries.contains { $0.playerID == store.me.id && $0.isWinner } }.count
                    Text("Head-to-head").font(.headline)
                    Text("You won \(myWins) · \(player.name) won \(theirWins)").font(.subheadline)
                    Text(myWins + theirWins == 0 ? "No head-to-head results yet" : "Your head-to-head win rate: \(Int((Double(myWins) / Double(myWins + theirWins) * 100).rounded()))%") .font(.subheadline.bold())
                    Text("Shared wins and sessions without a winner are excluded. Team membership is not tracked in v1.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Session history").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("session-history-heading")
                ForEach(sessions.filter { $0.entries.contains { $0.playerID == player.id } }.sorted { $0.date > $1.date }) { session in
                    SessionLink(id: session.id, keepsNavigationAfterEdit: window != nil) {
                        SessionCard(session: .logged(session))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player-session-\(session.id.uuidString)")
                }
            }.padding(20)
        }
        .background(Theme.cream)
        .navigationTitle(player.name)
        .navigationBarTitleDisplayMode(.inline)
        .historyStatsSubtitle(for: window)
        .toolbar {
            if !player.isMe {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Delete player", systemImage: "trash", role: .destructive) { confirmingDeletion = true }
                }
            }
        }
        .alert("Delete this player?", isPresented: $confirmingDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                do { try store.deletePlayer(player.id); dismiss() }
                catch { deletionError = error.localizedDescription }
            }
        } message: {
            Text("Their sessions and scores stay in your journal. They’ll appear as Unknown player in those sessions.")
        }
        .alert("Couldn’t delete player", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
            Button("OK") { deletionError = nil }
        } message: { Text(deletionError ?? "") }
    }
}
