import SwiftUI

extension JournalStore {
    func playerLabel(_ id: UUID) -> String {
        guard let player = data.players.first(where: { $0.id == id }) else { return name(id) }
        return PlayerSearch.label(for: player, in: data.players)
    }
}

struct OwnerConnectionPrompt: View {
    @State private var dismissed: Set<UUID> = []
    let sharing: SessionSharing
    let session: GameSession

    var body: some View {
        // Individually addressed guests have controls on their own invitation rows.
        if let request = sharing.requestsToReview.first(where: { $0.sessionID == session.id && $0.guestID == nil }) {
            OwnerRequestCard(sharing: sharing, link: request)
        }
        if let link = sharing.candidate(for: session), !dismissed.contains(link.id) {
            OwnerConnectionCard(sharing: sharing, link: link, session: session, inSession: true) {
                dismissed.insert(link.id)
            }
        }
        if let pending = sharing.ownerConnections.first(where: {
            $0.sessionID == session.id && $0.guestID == nil && $0.state == .pending
        }) {
            OwnerConnectionCard(sharing: sharing, link: pending, session: session, inSession: true)
        }
    }
}

private struct OwnerConnectionCard: View {
    @Environment(JournalStore.self) private var journal
    let sharing: SessionSharing
    let link: OwnerConnection
    let session: GameSession
    var inSession = false
    var dismiss: (() -> Void)?

    var body: some View {
        if let row = session.entries.firstIndex(where: { $0.id == link.nomination.entryID }) {
            let entry = session.entries[row]
            let title = Text(journal.playerLabel(link.playerID))
            VStack(alignment: .leading, spacing: 10) {
                if let dismiss {
                    Label {
                        Text("Remember \(title)?").accessibilityAddTraits(.isHeader)
                    } icon: { Image(systemName: "link") }
                    .font(.title3.bold())
                    rowSummary(index: row, score: session.finalScore(for: entry), winner: entry.isWinner)
                        .font(.subheadline.weight(.semibold))
                    explanation
                    ConnectionActions(secondary: "Not now", primary: "Ask to connect", cancel: dismiss, confirm: update)
                } else {
                    ConnectionHeader(title: title, state: link.state)
                    VStack(alignment: .leading, spacing: 3) {
                        if !inSession {
                            Text("\(session.game) · \(session.date, format: .dateTime.month().day().year())")
                                .fontWeight(.medium).foregroundStyle(Theme.ink)
                        }
                        if link.state != .connected {
                            rowSummary(index: row, score: session.finalScore(for: entry), winner: entry.isWinner)
                                .foregroundStyle(connectionSecondary)
                        }
                    }
                    .font(.subheadline)
                    if link.state == .available {
                        explanation
                        Button(action: update) {
                            Label("Ask to connect", systemImage: "person.badge.plus")
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                                .background(Theme.sage.opacity(0.8), in: .rect(cornerRadius: 14))
                        }
                        .accessibilityHint(Text("Ask the guest who played as \(title) in \(session.game)."))
                    } else {
                        EndConnectionButton(title: title, pending: link.state == .pending, action: update)
                    }
                }
            }
            .connectionPanel(highlighted: dismiss != nil)
            .disabled(sharing.updatingConnection)
        }
    }

    private var explanation: some View {
        Text("If this guest confirms they’re \(journal.name(link.playerID)), you can select their connection in future invitations.")
            .font(.subheadline).foregroundStyle(connectionSecondary)
    }

    private func update() {
        Task {
            do { try await sharing.updateConnection(link, surface: inSession ? .recap : .connections) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

struct InboxOwnerConnection: View {
    @Environment(JournalStore.self) private var journal
    let sharing: SessionSharing
    let link: OwnerConnection

    var body: some View {
        if let session = journal.data.sessions.first(where: { $0.id == link.sessionID }),
           let row = session.entries.firstIndex(where: { $0.id == link.nomination.entryID }) {
            let entry = session.entries[row]
            let player = Text(verbatim: journal.playerLabel(link.playerID))
            let game = Text("\(session.game) · \(session.date, format: .dateTime.month(.abbreviated).day())")
            VStack(alignment: .leading, spacing: 12) {
                if link.state == .pending {
                    ConnectionHeader(title: Text("\(Image(systemName: "person.badge.clock")) \(player)"), state: .pending)
                    Text("You asked to connect for future invites.")
                        .font(.subheadline).foregroundStyle(connectionSecondary)
                    game.font(.subheadline.weight(.medium))
                    EndConnectionButton(title: player, pending: true) { update() }
                } else {
                    Label {
                        Text("Remember \(player) for future invites?").accessibilityAddTraits(.isHeader)
                    } icon: { Image(systemName: "person.badge.plus") }
                    .font(.headline)
                    Text("Your guest accepted this invitation. Ask them to confirm they’re \(journal.name(link.playerID)).")
                        .foregroundStyle(connectionSecondary)
                    InboxConnectionContext(game: game, row: rowSummary(index: row, score: session.finalScore(for: entry),
                                                                       winner: entry.isWinner))
                    ConnectionActions(secondary: "Dismiss", primary: "Ask to connect",
                                      cancel: { update(.dismissSuggestion) }, confirm: { update(.askFromInbox) },
                                      quiet: true)
                    .onAppear { sharing.presentedSuggestion(link) }
                }
            }
            .connectionPanel()
            .disabled(sharing.updatingConnection)
        }
    }

    private func update(_ action: SessionSharing.OwnerAction = .manage) {
        Task {
            do { try await sharing.updateConnection(link, action: action, surface: .inbox) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

private struct InboxConnectionContext: View {
    let game: Text
    let row: Text
    var opensRecap = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "dice").font(.title3).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                game.font(.subheadline.weight(.semibold))
                row.font(.footnote).foregroundStyle(connectionSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if opensRecap {
                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
            }
        }
        .padding(13)
        .background(opensRecap ? Color.white.opacity(0.8) : Theme.sage.opacity(0.4), in: .rect(cornerRadius: 14))
    }
}

struct GuestConnectionPrompt: View {
    var surface: UsageSurface = .recap
    let sharing: SessionSharing
    let link: GuestConnection
    var includesRecap = false
    var openRecap: (() -> Void)?
    var onConnected: (() -> Void)?

    var body: some View {
        let name = Text(link.player.displayName).bold()
        let owner = link.ownerName.map { Text($0).bold() } ?? Text("The session owner").bold()
        let row = rowSummary(index: link.proposal.row, score: link.player.score, winner: link.player.isWinner)
        let inInbox = openRecap != nil
        VStack(alignment: .leading, spacing: inInbox ? 10 : 12) {
            Label(inInbox ? "Connect for sharing" : "Connect for sharing?", systemImage: "link")
                .font(inInbox ? .headline : .title3.bold())
                .accessibilityAddTraits(.isHeader)
            Text("\(owner) wants to remember you as \(name) for future invites.")
                .font(inInbox ? .subheadline : .body)
                .foregroundStyle(Theme.ink)
            if let openRecap {
                var date: Date.FormatStyle {
                    var format = Date.FormatStyle.dateTime.month(.abbreviated).day()
                    format.timeZone = .gmt
                    return format
                }
                let game = Text("\(link.game) · \(link.day, format: date)")
                Button(action: openRecap) {
                    InboxConnectionContext(game: game, row: row, opensRecap: true)
                }
                .accessibilityLabel("View recap for \(link.game)")
                .accessibilityValue(Text("\(link.day, format: guestDate) · \(row)"))
            } else if includesRecap {
                NavigationLink {
                    ReceivedSessionView(id: link.id)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        ConnectionHeading(title: Text(link.game)) {
                            HStack(spacing: 6) {
                                Text("View recap")
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        Text("\(link.day, format: guestDate) · \(row)")
                            .font(.footnote).foregroundStyle(connectionSecondary)
                    }
                    .padding(13)
                    .background(.white.opacity(0.8), in: .rect(cornerRadius: 14))
                }
                .accessibilityLabel("View recap for \(link.game)")
                .accessibilityValue(Text("\(link.day, format: guestDate) · \(row)"))
            } else {
                row.font(.subheadline.weight(.semibold))
            }
            Text(inInbox ? "No other sessions are shared. Your stats stay the same."
                         : "Connecting won’t share other sessions or change your stats.")
                .font(inInbox ? .footnote : .subheadline)
                .foregroundStyle(connectionSecondary)
            ConnectionActions(secondary: "Decline", primary: "Connect",
                              cancel: { answer(false) }, confirm: { answer(true) })
        }
        .connectionPanel(highlighted: true)
        .disabled(sharing.updatingConnection)
    }

    private func answer(_ connect: Bool) {
        Task {
            do {
                try await sharing.answerConnection(link, connect: connect, surface: surface)
                if connect { onConnected?() }
            } catch { sharing.reportOwnerError(error) }
        }
    }
}

let connectionSecondary = Theme.ink.opacity(0.76)

var guestDate: Date.FormatStyle {
    var style = Date.FormatStyle.dateTime.month().day().year()
    style.timeZone = .gmt
    return style
}

private func rowSummary(index: Int, score: String?, winner: Bool) -> Text {
    let value = score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
    let row = index + 1
    return winner ? Text("Player \(row) · \(value) · Winner") : Text("Player \(row) · \(value)")
}

extension View {
    func connectionPanel(highlighted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return self
            .buttonStyle(.plain)
            .foregroundStyle(Theme.forest)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(highlighted ? Theme.sage.opacity(0.8) : Color.white.opacity(0.8), in: shape)
            .overlay(shape.strokeBorder(Theme.forest.opacity(highlighted ? 0.08 : 0.07)))
    }
}

struct ConnectionHeading<Status: View>: View {
    let title: Text
    @ViewBuilder let status: () -> Status

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                title.font(.headline)
                Spacer(minLength: 8)
                status()
            }
            VStack(alignment: .leading, spacing: 6) {
                title.font(.headline)
                status()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ConnectionHeader: View {
    let title: Text
    let state: OwnerConnection.State

    var body: some View {
        ConnectionHeading(title: title) {
            switch state {
            case .available:
                Label("Private invite accepted", systemImage: "checkmark.circle")
            case .requested:
                Label("Needs your reply", systemImage: "link")
            case .pending:
                Label("Pending", systemImage: "clock")
                    .foregroundStyle(Color(red: 0.44, green: 0.27, blue: 0.07))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.gold.opacity(0.15), in: Capsule())
            case .connected:
                Label("Connected", systemImage: "link")
            }
        }
        .font(.footnote.weight(.medium))
    }
}

struct ConnectionActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let secondary: LocalizedStringKey
    let primary: LocalizedStringKey
    let cancel: () -> Void
    let confirm: () -> Void
    var quiet = false

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button(action: cancel) {
                Text(secondary).font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.forest.opacity(quiet ? 0.22 : 0.45)))
                    .contentShape(Rectangle())
            }
            Button(action: confirm) {
                Text(primary).font(.headline).foregroundStyle(quiet ? Theme.forest : .white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(quiet ? Theme.sage : Theme.forest, in: .rect(cornerRadius: 14))
            }
        }
    }
}

struct EndConnectionButton: View {
    let title: Text
    let pending: Bool
    let action: () -> Void

    var body: some View {
        Divider()
        Button(role: .destructive, action: action) {
            Text(pending ? "Cancel request" : "Disconnect")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(red: 0.64, green: 0.23, blue: 0.12))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .padding(.vertical, -8)
        .accessibilityLabel(pending ? Text("Cancel request for \(title)") : Text("Disconnect from \(title)"))
    }
}

struct SharingConnectionsView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing: SessionSharing?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let sharing, !sharing.offline {
                    sections(sharing)
                } else {
                    Text("Connect to iCloud to manage sharing connections.")
                }
                Label("Disconnecting stops future sharing. Existing recaps and stats stay unchanged.", systemImage: "lock")
                    .font(.subheadline).foregroundStyle(connectionSecondary)
                    .padding(.horizontal, 4)
            }
            .foregroundStyle(Theme.forest)
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.cream)
        .navigationTitle("Sharing connections")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .refreshable { await sharing?.refresh() }
        .task { await sharing?.refresh() }
    }

    @ViewBuilder private func sections(_ sharing: SessionSharing) -> some View {
        let incoming = sharing.incomingConnections
        let toReview = sharing.requestsToReview
        let requests = sharing.guestRequests
        let outgoing = requests.filter { $0.state == .pending }
        let remembered = requests.filter { $0.state == .connected }
        let candidates = sharing.playersToAsk
        let owners = sharing.ownerConnections
        let sent = owners.filter { $0.state == .pending }
        let connected = owners.filter { $0.state == .connected }
        let guests = sharing.guestConnections.values.filter(\.accepted).sorted { $0.day > $1.day }
        if sharing.updatingConnection {
            ProgressView("Updating connection…")
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else if owners.isEmpty && guests.isEmpty && incoming.isEmpty && outgoing.isEmpty && remembered.isEmpty {
            Text(sharing.checkedOwned ? "No sharing connections yet." : "Sharing connections are unavailable. Check iCloud and try again.")
        }
        if !incoming.isEmpty || !toReview.isEmpty {
            section("Needs your reply") {
                ForEach(toReview) { request in
                    OwnerRequestCard(surface: .connections, sharing: sharing, link: request)
                }
                ForEach(incoming) { link in
                    GuestConnectionPrompt(surface: .connections, sharing: sharing, link: link, includesRecap: true)
                }
            }
        }
        ownerSection("Players you can ask", candidates, sharing)
        if !sent.isEmpty || !outgoing.isEmpty {
            section("Sent requests") {
                ForEach(outgoing) { request in
                    GuestRequestControl(surface: .connections, sharing: sharing, request: request)
                }
                ownerCards(sent, sharing)
            }
        }
        if (!incoming.isEmpty || !toReview.isEmpty || !candidates.isEmpty || !sent.isEmpty || !outgoing.isEmpty) &&
            (!connected.isEmpty || !guests.isEmpty || !remembered.isEmpty) {
            Divider()
        }
        ownerSection("Players you invite", connected, sharing)
        if !guests.isEmpty || !remembered.isEmpty {
            section("People who invite you") {
                ForEach(remembered) { request in
                    guestCard(sharing, owner: request.ownerName, game: request.context.game,
                              day: request.context.day, player: request.context.player.displayName) {
                        try await sharing.changeGuestRequest(request, surface: .connections)
                    }
                }
                ForEach(guests) { link in
                    guestCard(sharing, owner: link.ownerName, game: link.game, day: link.day,
                              player: link.player.displayName) {
                        try await sharing.answerConnection(link, connect: false, surface: .connections)
                    }
                }
            }
        }
        if !sharing.automaticConnections.isEmpty || !sharing.automaticRequests.isEmpty {
            section("Automatic sharing") {
                ForEach(sharing.automaticRequests) { request in
                    AutomaticConsentCard(sharing: sharing, request: request)
                }
                ForEach(sharing.automaticConnections) { link in
                    AutomaticOwnerCard(sharing: sharing, link: link, management: true)
                }
            }
        }
    }

    private func guestCard(_ sharing: SessionSharing, owner: String?, game: String, day: Date,
                           player: String, disconnect: @escaping () async throws -> Void) -> some View {
        let title = owner.map { Text($0) } ?? Text("Owner of \(game)")
        return VStack(alignment: .leading, spacing: 10) {
            ConnectionHeader(title: title, state: .connected)
            Text("\(game) · \(day, format: guestDate)").font(.subheadline.weight(.medium))
            Text("You connected as \(player)").font(.subheadline).foregroundStyle(connectionSecondary)
            EndConnectionButton(title: title, pending: false) {
                Task {
                    do { try await disconnect() }
                    catch { sharing.reportOwnerError(error) }
                }
            }
        }
        .connectionPanel()
        .disabled(sharing.updatingConnection)
    }

    @ViewBuilder private func ownerSection(_ title: LocalizedStringKey, _ links: [OwnerConnection], _ sharing: SessionSharing) -> some View {
        if !links.isEmpty {
            section(title) { ownerCards(links, sharing) }
        }
    }

    private func ownerCards(_ links: [OwnerConnection], _ sharing: SessionSharing) -> some View {
        ForEach(links) { link in
            if let session = journal.data.sessions.first(where: { $0.id == link.sessionID }) {
                OwnerConnectionCard(sharing: sharing, link: link, session: session)
            }
        }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader).padding(.leading, 2)
            content()
        }
    }
}
