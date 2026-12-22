import Contacts
import SwiftUI

extension SharedSessionRecap {
    func playerLabel(at row: Int) -> String {
        let player = players[row]
        let score = player.score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
        return "\(row + 1). \(player.displayName) · \(score)"
    }
}

struct GroupInvitationView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dismiss) private var dismiss
    @State private var draft = InvitationDraft()
    @State private var includePhotos = false
    @State private var adding = false
    @State private var editing: InvitationGroup.Guest?
    @State private var review: InvitationReview?
    @State private var delivery: Delivery?
    @State private var linkActions: [UUID: InvitationLinkAction] = [:]
    @State private var saving = false
    @State private var refreshing = false
    @State private var errorMessage: String?
    let sessionID: UUID

    private struct Delivery: Identifiable {
        let id = UUID()
        let guests: Set<UUID>
        var created = false
    }

    private var existing: OwnedSessionShare? { sharing.groups[sessionID] }
    private var original: OwnedSessionShare? { sharing.legacyShares[sessionID] }
    private var managing: Bool { existing != nil || original != nil }

    var body: some View {
        NavigationStack {
            Group {
                if let session = journal.data.sessions.first(where: { $0.id == sessionID }) {
                    content(session, recap: SharedSessionRecap(session: session, playerName: journal.name))
                } else {
                    ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
                }
            }
            .background(Theme.cream)
            .navigationTitle("Invite to session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.disabled(saving)
                }
                if existing != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await refresh() }
                        } label: {
                            if refreshing { ProgressView() }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .accessibilityLabel("Refresh invitation statuses")
                        .accessibilityIdentifier("refresh-invitation-statuses")
                        .disabled(refreshing || saving)
                    }
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            )) {
                if let review {
                    InvitationReviewView(review: review, saving: saving) { create(review) }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .sheet(item: $delivery, onDismiss: {
            review = nil
            Task { await refresh() }
        }) { links in
            InvitationDelivery(sessionID: sessionID, guestIDs: links.guests, created: links.created,
                               linkActions: $linkActions)
        }
        .onChange(of: existing?.settings) { _, _ in
            editing = nil
            if delivery == nil && !saving { review = nil }
        }
        .alert("Couldn’t update invitations", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") {} } message: { Text(errorMessage ?? "") }
        .task { await refresh() }
    }

    private func refresh() async {
        guard !saving, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await sharing.refresh()
    }

    private func content(_ session: GameSession, recap: SharedSessionRecap) -> some View {
        let connections = sharing.connectionsByPlayer.filter { $0.value.invitation(in: session) != nil }
        let statuses = sharing.invitationStatuses(for: sessionID)
        let group = existing?.group ?? InvitationGroup()
        let originalEntries = original?.reservedEntryIDs ?? []
        let reserved = originalEntries.union(group.guests.compactMap { $0.suggestion?.entryID })
        let rows = session.entries.indices.filter {
            let entry = session.entries[$0]
            return entry.playerID != journal.me.id && !reserved.contains(entry.id)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InvitationHeader(recap: recap)
                if managing {
                    heading("Current invitations")
                    if let original {
                        LegacyAccessButton(sessionID: session.id)
                        OwnerConnectionPrompt(sharing: sharing, session: session)
                        photoControl(original, session: session, original: true)
                    }
                    if let existing {
                        if group.guests.contains(where: { statuses[$0.id] == nil }) {
                            Label("Couldn’t verify every invitation status.", systemImage: "info.circle")
                                .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.76))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("invitation-status-unavailable")
                        }
                        ForEach(Array(group.guests.enumerated()), id: \.element.id) { index, guest in
                            CurrentInvitation(guest: guest, index: index, session: session, recap: recap,
                                              status: statuses[guest.id], edit: { editing = guest },
                                              deliver: { delivery = Delivery(guests: [guest.id]) })
                        }
                        photoControl(existing, session: session, original: false)
                    }
                }
                if !rows.isEmpty || managing {
                    heading(managing ? "New invitations" : "Choose players")
                }
                if original != nil {
                    Text("Use Manage access for the original invitation. New guests get separate links.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.74))
                }
                ForEach(rows, id: \.self) { row in
                    let entry = session.entries[row]
                    InvitationPlayerRow(entry: entry, row: row, recap: recap, connections: connections,
                                        draft: $draft)
                }
                ForEach(Array(draft.viewers.guests.enumerated()), id: \.element.id) { index, guest in
                    Button {
                        do { try draft.viewers.remove(guest) }
                        catch { errorMessage = "Review your latest selections and try again." }
                    } label: {
                        HStack(spacing: 12) {
                            InvitationAvatar(name: nil, row: nil)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: guest.label).font(.headline).foregroundStyle(Theme.ink)
                                Text("View only").font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "minus.circle").font(.title3)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(14).modifier(InvitationPanel())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Remove from draft")
                    .accessibilityIdentifier("draft-viewer-\(index)")
                }
                Button { adding = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "eye").font(.title3.weight(.medium))
                        Text("Add a view-only guest").font(.headline)
                        Spacer()
                        Image(systemName: "plus").font(.headline)
                    }
                    .padding(.horizontal, 18).frame(minHeight: 54)
                    .modifier(InvitationPanel())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("add-group-guest")
                if existing == nil && !session.photos.isEmpty && (original == nil || draft.count > 0) {
                    GalleryShareOption(photos: session.photos, includePhotos: $includePhotos)
                }
                if !managing {
                    GroupNotice(icon: "lock", title: "Private, read-only links",
                                message: "Players choose what counts in their stats.", compact: true)
                }
            }
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 6)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable { await refresh() }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !group.guests.isEmpty && draft.count == 0 {
                InvitationFooter(message: "Share each private link separately.") {
                    Button {
                        delivery = Delivery(guests: Set(group.guests.map(\.id)))
                    } label: {
                        Label("Private links", systemImage: "square.and.arrow.up").modifier(PrimaryButton())
                    }
                    .accessibilityIdentifier("show-invitation-links")
                }
            } else {
                let valid = draft.players.values.allSatisfy {
                    $0.connection != nil || InvitationGroup.validatedEmail($0.email) != nil
                } && draft.count > 0
                InvitationFooter(message: managing ? "Existing links and access stay the same." :
                                    "No one gets access until you create an invitation.") {
                    Button {
                        do {
                            review = try draft.review(session: session, journal: journal, existing: existing,
                                                      connections: connections, includePhotos: includePhotos)
                        } catch { report(error) }
                    } label: {
                        HStack {
                            if draft.count == 0 { Text("Review invitations") }
                            else if draft.count == 1 { Text("Review 1 invitation") }
                            else { Text("Review \(draft.count) invitations") }
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }
                        .modifier(PrimaryButton(color: valid ? Theme.forest : Theme.ink.opacity(0.64)))
                    }
                    .accessibilityIdentifier("group-invitations")
                    .disabled(!valid)
                }
            }
        }
        .disabled(saving)
        .onChange(of: originalEntries) { _, reserved in
            draft.players = draft.players.filter { !reserved.contains($0.key) }
            review = nil
            editing = nil
        }
        .onChange(of: session.entries) { _, _ in
            draft.players = [:]
            review = nil
            editing = nil
        }
        .onChange(of: session.photos) { _, _ in
            review = nil
            includePhotos = false
        }
        .sheet(isPresented: $adding) {
            AddGroupGuest(group: draft.viewers) { updated in
                draft.viewers = updated
                adding = false
            }
        }
        .sheet(item: $editing) { guest in
            PlayerSuggestionSheet(guest: guest, group: group, session: session, recap: recap,
                                  ownerID: journal.me.id, originalEntries: originalEntries) { updated in
                editing = nil
                save(updated, session: session, previous: existing)
            }
        }
    }

    @ViewBuilder private func photoControl(_ share: OwnedSessionShare, session: GameSession, original: Bool) -> some View {
        if !session.photos.isEmpty || share.includesPhotos {
            InvitationPhotoControl(session: session, share: share, original: original)
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    private func save(_ group: InvitationGroup, session: GameSession, previous: OwnedSessionShare?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sharing.saveGroup(group, replacing: previous, session: session,
                                            includePhotos: previous?.includesPhotos == true)
            } catch { report(error) }
        }
    }

    private func create(_ snapshot: InvitationReview) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sharing.createInvitations(snapshot)
                draft = InvitationDraft()
                includePhotos = false
                delivery = Delivery(guests: Set(snapshot.additions.map(\.id)), created: true)
            } catch {
                review = nil
                report(error)
            }
        }
    }

    private func report(_ error: Error) {
        if let problem = error as? InvitationGroup.Problem {
            errorMessage = problem.localizedDescription
        } else if error as? JournalCloudError == .conflict {
            errorMessage = "A player, invitation or connection changed. Check your selections and try again."
        } else {
            errorMessage = "Check your iCloud account, connection and latest sharing settings, then try again."
        }
    }
}

private struct InvitationPhotoControl: View {
    @State private var presented = false
    let session: GameSession
    let share: OwnedSessionShare
    let original: Bool

    var body: some View {
        Button { presented = true } label: {
            SessionSharingRow(title: original ? Text("Original invitation photos") : Text("Photo sharing"),
                              detail: share.includesPhotos ? Text("On · All current and future photos") : Text("Off · Photos stay private"),
                              icon: "photo.stack")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("manage-session-photos")
        .sheet(isPresented: $presented) {
            ManageSessionPhotos(session: session, share: share)
        }
    }
}

private struct InvitationFooter<Content: View>: View {
    let message: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 10) {
            Text(message).font(.footnote).foregroundStyle(Theme.ink.opacity(0.74))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            content().buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Theme.cream)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct InvitationHeader: View {
    let recap: SharedSessionRecap

    var body: some View {
        NavigationLink {
            ScrollView { SharedRecapCard(recap: recap).padding(20) }
                .accessibilityIdentifier("invitation-preview")
                .background(Theme.cream)
                .navigationTitle("What they’ll see").navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: recap.game).font(.title2.bold())
                    Text(verbatim: recap.dateLabel).font(.subheadline).opacity(0.9)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.bold())
                    .frame(width: 32, height: 32).background(Theme.forest.opacity(0.72), in: Circle())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 19).padding(.vertical, 16)
            .frame(minHeight: 84)
            .background {
                ZStack {
                    GeometryReader { size in
                        ForestArtwork().frame(height: max(139, size.size.height))
                    }
                    LinearGradient(stops: [.init(color: Theme.forest, location: 0),
                                           .init(color: Theme.forest.opacity(0.94), location: 0.35),
                                           .init(color: Theme.forest.opacity(0.76), location: 0.53),
                                           .init(color: .clear, location: 0.82)],
                                   startPoint: .leading, endPoint: .trailing)
                }
                .background(Color(red: 0.91, green: 0.82, blue: 0.64))
            }
            .clipShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Preview the read-only recap")
        .accessibilityIdentifier("preview-invitation")
    }
}

private struct InvitationAvatar: View {
    let name: String?
    let row: Int?

    var body: some View {
        let gold = row.map { $0.isMultiple(of: 2) } == true
        Group {
            if let name { Text(verbatim: name.prefix(1).uppercased()).font(.system(.title3, design: .rounded).bold()) }
            else { Image(systemName: "eye").font(.title3.weight(.medium)) }
        }
        .foregroundStyle(gold ? Color(red: 0.48, green: 0.26, blue: 0.06) : Theme.forest)
        .frame(width: 42, height: 42)
        .background(gold ? Color(red: 0.99, green: 0.88, blue: 0.70) : Theme.sage.opacity(name == nil ? 0.55 : 1), in: Circle())
        .accessibilityHidden(true)
    }
}

private struct ConnectedBadge: View {
    var body: some View {
        Label("Connected", systemImage: "link").font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Theme.sage.opacity(0.76), in: Capsule())
    }
}

private extension SharedSessionRecap {
    func rowDetail(_ row: Int) -> String {
        let score = players[row].score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
        return String(localized: "Player \(row + 1) · \(score)")
    }
}

private struct InvitationPlayerRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: Entry
    let row: Int
    let recap: SharedSessionRecap
    let connections: [UUID: OwnerConnection]
    @Binding var draft: InvitationDraft

    var body: some View {
        let selected = draft.players[entry.id]
        let connection = connections[entry.playerID]
        let name = recap.players[row].displayName
        return VStack(spacing: 10) {
            Button {
                draft.toggle(entry, connections: connections)
            } label: {
                HStack(spacing: 12) {
                    InvitationAvatar(name: name, row: row)
                    VStack(alignment: .leading, spacing: 4) {
                        let nameLayout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 7))
                        nameLayout {
                            Text(verbatim: name).font(.headline).foregroundStyle(Theme.ink)
                            if connection != nil && (selected == nil || selected?.connection == connection) { ConnectedBadge() }
                        }
                        Text(verbatim: recap.rowDetail(row)).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: selected == nil ? "circle" : "checkmark.circle.fill")
                        .font(.title2).foregroundStyle(selected == nil ? Theme.ink.opacity(0.55) : Theme.forest)
                        .frame(minWidth: 30, minHeight: 44)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .multilineTextAlignment(.leading)
            .accessibilityAddTraits(selected != nil ? .isSelected : [])
            .accessibilityIdentifier("invite-player-\(row)")
            if let selected {
                if selected.connection == nil {
                    // Return can dismiss the keyboard before this row renders the last edit.
                    RecipientEmailField(email: Binding(
                        get: { draft.players[entry.id]?.email ?? "" },
                        set: { draft.players[entry.id]?.email = $0 }
                    ), row: row)
                    if !selected.email.isEmpty && InvitationGroup.validatedEmail(selected.email) == nil {
                        Text("Enter a valid Apple Account email.").font(.footnote).foregroundStyle(Theme.rust)
                    }
                } else if selected.connection != connection {
                    Text("Connection changed. Deselect this player and choose them again.")
                        .font(.footnote).foregroundStyle(Theme.rust)
                }
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
                layout {
                    option(Text("Suggest \(name)"), selected: !selected.viewOnly, viewOnly: false)
                    option(Text("View only"), selected: selected.viewOnly, viewOnly: true)
                }
                .padding(3).background(Theme.sage.opacity(0.53), in: .rect(cornerRadius: 14))
            }
        }
        .padding(.vertical, 11).padding(.horizontal, 14)
        .modifier(InvitationPanel())
        .overlay {
            if selected != nil {
                RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.5), lineWidth: 1.4)
                    .allowsHitTesting(false)
            }
        }
    }

    private func option(_ label: Text, selected: Bool, viewOnly: Bool) -> some View {
        Button { draft.players[entry.id]?.viewOnly = viewOnly } label: {
            label.font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.forest : Theme.ink.opacity(0.76))
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(selected ? .white : .clear, in: .rect(cornerRadius: 11))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("invite-\(viewOnly ? "viewer" : "suggest")-\(row)")
    }
}

private extension InvitationStatus {
    var title: String { self == .accepted ? String(localized: "Accepted") : String(localized: "Pending") }
}

private struct InvitationBadge: View {
    let status: InvitationStatus

    var body: some View {
        let accepted = status == .accepted
        // Reserve the wider label at the current text size so acceptance
        // never pushes the address or the badge onto a different line.
        ZStack {
            label(accepted ? .pending : .accepted).hidden()
            label(status)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(accepted ? Theme.forest : Color(red: 0.45, green: 0.30, blue: 0.10))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(accepted ? Theme.sage.opacity(0.76) : Theme.gold.opacity(0.16), in: Capsule())
    }

    private func label(_ value: InvitationStatus) -> some View {
        let accepted = value == .accepted
        return HStack(spacing: 4) {
            Image(systemName: accepted ? "checkmark.circle.fill" : "clock")
                .accessibilityHidden(true)
            Text(verbatim: value.title)
        }
    }
}

private struct CurrentInvitation: View {
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var failed = false
    @State private var asking: OwnerConnection?
    let guest: InvitationGroup.Guest
    let index: Int
    let session: GameSession
    let recap: SharedSessionRecap
    let status: InvitationStatus?
    let edit: () -> Void
    let deliver: () -> Void

    var body: some View {
        let row = guest.row(in: session)
        let link = sharing.ownerConnections.first { $0.sessionID == session.id && $0.guestID == guest.id }
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                Button(action: edit) {
                    HStack(spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            InvitationAvatar(name: row.map { recap.players[$0].displayName }, row: row)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: guest.label.replacingOccurrences(of: "@", with: "\u{200B}@"))
                                .font(.headline).foregroundStyle(Theme.ink)
                            Text(verbatim: guest.detail(session, recap)).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .multilineTextAlignment(.leading)
                .accessibilityLabel(Text(verbatim: [guest.label, guest.detail(session, recap), status?.title]
                    .compactMap { $0 }.joined(separator: ", ")))
                .accessibilityHint("Change suggestion or remove access")
                .accessibilityIdentifier("group-guest-\(index)")
                Button(action: deliver) {
                    Image(systemName: "square.and.arrow.up").font(.title3)
                        .frame(width: 44, height: 44).background(Theme.sage.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Private link for \(guest.label)")
            }
            if let status {
                Divider()
                layout {
                    InvitationBadge(status: status).accessibilityHidden(true)
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    if status == .accepted {
                        if let link, sharing.connectionsByPlayer[link.playerID]?.recipient == link.recipient {
                            ConnectedBadge()
                        } else if link?.state == .pending {
                            Text("Connection requested")
                        } else if let candidate = sharing.candidate(for: session, guestID: guest.id) {
                            Button { asking = candidate } label: {
                                Label("Ask to connect", systemImage: "link.badge.plus").fontWeight(.semibold)
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("ask-guest-\(index)")
                        }
                    }
                }
                .font(.subheadline)
                if let link, link.state == .requested {
                    OwnerRequestCard(sharing: sharing, link: link)
                } else if let link, link.state == .pending {
                    EndConnectionButton(title: Text(verbatim: guest.label), pending: true) { update(link) }
                }
            }
        }
        .buttonStyle(.plain)
        .padding(14).modifier(InvitationPanel())
        .alert("Ask to connect?", isPresented: Binding(
            get: { asking != nil }, set: { if !$0 { asking = nil } }
        ), presenting: asking) { candidate in
            Button("Cancel", role: .cancel) {}
            Button("Ask to connect") { update(candidate) }
        } message: { _ in
            Text("Ask \(guest.label) to confirm \(guest.detail(session, recap)) for future invitations? This won’t change stats or share other sessions.")
        }
        .alert("Couldn’t update the connection", isPresented: $failed) {
            Button("OK") {}
        } message: { Text("Check the latest invitation and try again.") }
    }

    private func update(_ link: OwnerConnection) {
        Task {
            do { try await sharing.updateConnection(link) }
            catch { failed = true }
        }
    }
}

private extension InvitationGroup.Guest {
    func detail(_ session: GameSession, _ recap: SharedSessionRecap) -> String {
        guard let row = row(in: session) else { return String(localized: "View only") }
        return connectedPlayerID == suggestion?.playerID ? recap.rowDetail(row) : recap.playerLabel(at: row)
    }
}

private struct InvitationReviewView: View {
    let review: InvitationReview
    let saving: Bool
    let create: () -> Void

    var body: some View {
        let recap = review.recap
        let count = review.additions.count
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                InvitationHeader(recap: recap)
                Text("Recipients").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(review.additions) { guest in
                        if guest.id != review.additions.first?.id { Divider().padding(.leading, 68) }
                        let row = guest.row(in: review.session)
                        HStack(alignment: .top, spacing: 12) {
                            InvitationAvatar(name: row.map { recap.players[$0].displayName }, row: row)
                            VStack(alignment: .leading, spacing: 6) {
                                let name = Text(verbatim: guest.label).font(.headline).foregroundStyle(Theme.ink)
                                if guest.connectedPlayerID != nil {
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 7) { name; ConnectedBadge() }.fixedSize()
                                        VStack(alignment: .leading) { name; ConnectedBadge() }
                                    }
                                } else { name }
                                if let row {
                                    Text("“Did you play as \(recap.players[row].displayName)?”")
                                        .font(.subheadline.weight(.semibold))
                                    Text(verbatim: recap.rowDetail(row))
                                        .font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
                                } else {
                                    Label("View only", systemImage: "eye").font(.subheadline.weight(.semibold))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(16)
                    }
                }
                .modifier(InvitationPanel())
                GroupNotice(icon: "lock", title: "Private, read-only recap",
                            message: review.includePhotos
                            ? "Invitees can see all current and future photos. Notes stay private. Players decide if the play counts."
                            : "Only the intended player sees each question. They decide if the play counts. Notes and photos stay private.")
            }
            .foregroundStyle(Theme.forest)
            .padding(20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            InvitationFooter(message: "Creating grants access. Guests may see the invitation in their Inbox right away.") {
                Button(action: create) {
                    HStack {
                        if saving { ProgressView().tint(.white) }
                        else { Image(systemName: "lock").accessibilityHidden(true) }
                        if count == 1 { Text("Create 1 invitation") }
                        else { Text("Create \(count) invitations") }
                    }
                    .modifier(PrimaryButton())
                }
                .accessibilityIdentifier("create-invitations")
            }
        }
        .disabled(saving)
        .background(Theme.cream)
        .navigationTitle("Review invitations").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
    }
}

private struct InvitationPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.white.opacity(0.76))
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.10)).allowsHitTesting(false) }
    }
}

private struct GroupNotice: View {
    let icon: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.headline).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.semibold)
                Text(message).font(compact ? .footnote : .subheadline).foregroundStyle(Theme.ink.opacity(0.84))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(Theme.forest)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, compact ? 11 : 16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
    }
}

private struct AddGroupGuest: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var problem: String?
    let group: InvitationGroup
    let add: (InvitationGroup) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Apple Account email")
                        .font(.headline)
                        .foregroundStyle(Theme.forest)
                        .accessibilityHidden(true)
                    RecipientEmailField(email: $email, autofocus: true)
                    if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.rust) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "eye").foregroundStyle(Theme.forest).frame(width: 21).accessibilityHidden(true)
                        guidance.foregroundStyle(Theme.ink.opacity(0.78))
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(Theme.cream)
            .navigationTitle("Add a view-only guest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        var updated = group
                        do {
                            try updated.add(email)
                            add(updated)
                        } catch { problem = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(InvitationGroup.validatedEmail(email) == nil)
                    .accessibilityIdentifier("save-group-guest")
                }
            }
            .onChange(of: email) { problem = nil }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var guidance: Text {
        Text("This guest can view the recap without a player suggestion. You’ll review the invitation before creating it.")
    }
}

private struct RecipientEmailField: View {
    @Environment(\.playerContacts) private var contacts
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var requestingPermission = false
    @State private var revision = 0
    @State private var addresses: [ContactEmail] = []
    @Binding var email: String
    var row: Int?
    var autofocus = false

    private var searching: Bool {
        (requestingPermission || (focused && scenePhase == .active))
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        let matches = searching ? ContactEmail.matches(addresses, query: email) : []
        VStack(alignment: .leading, spacing: 0) {
            input
            if !matches.isEmpty {
                Divider().padding(.horizontal, 13)
                Text("From Contacts")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.ink.opacity(0.72))
                    .padding(.horizontal, 14).padding(.top, 9).padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(matches, id: \.email) { match in
                        if match.email != matches.first?.email {
                            Divider().padding(.leading, 57).padding(.trailing, 13)
                        }
                        suggestion(match)
                    }
                }
            }
        }
        .background(Theme.cream.opacity(0.52), in: shape)
        .overlay {
            shape.strokeBorder(focused ? Theme.forest : Theme.ink.opacity(0.2), lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .onAppear { if autofocus { focused = true } }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange).receive(on: RunLoop.main)) { _ in
            if !requestingPermission { revision += 1 }
        }
        // Load once per active search, never on opening the sheet or on each keystroke.
        .task(id: searching ? revision : nil) {
            addresses = []
            guard searching else { return }
            if contacts.needsPermission() {
                requestingPermission = true
                await contacts.requestPermission()
                requestingPermission = false
                guard !Task.isCancelled else { return }
                // The system prompt can temporarily take focus away from the field.
                focused = true
            }
            let loaded = await contacts.loadEmails()
            guard !Task.isCancelled else { return }
            addresses = loaded
        }
    }

    private var input: some View {
        HStack(spacing: 10) {
            Image(systemName: focused ? "magnifyingglass" : "envelope")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.forest)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            TextField("Apple Account email", text: $email, prompt: Text("Apple Account email"))
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .foregroundStyle(Theme.ink)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { focused = false }
                .accessibilityLabel(row.map { Text("Apple Account email for player \($0 + 1)") } ?? Text("Apple Account email"))
                .accessibilityIdentifier(row.map { "invite-email-\($0)" } ?? "group-email")
                .frame(minHeight: 44)
            if !email.isEmpty {
                Button {
                    email = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.ink.opacity(0.5))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear recipient email")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, email.isEmpty ? 13 : 0)
    }

    private func suggestion(_ match: ContactEmail) -> some View {
        let nameLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 7))
        return Button {
            email = match.email
            focused = false
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.rectangle")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Theme.sage, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    nameLayout {
                        Text(match.name ?? String(localized: "Contact"))
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.ink)
                        if let label = match.label, !label.isEmpty {
                            Text(verbatim: label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.sage.opacity(0.72), in: Capsule())
                        }
                    }
                    Text(verbatim: match.email).foregroundStyle(Theme.ink.opacity(0.84))
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left").font(.subheadline.bold()).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .font(.subheadline)
            .padding(.horizontal, 13).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Fills the email field")
        .accessibilityIdentifier("group-email-suggestion")
    }
}

private struct PlayerSuggestionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection: UUID?
    @State private var correcting = false
    @State private var removing = false
    @State private var failed = false
    let guest: InvitationGroup.Guest
    let group: InvitationGroup
    let session: GameSession
    let recap: SharedSessionRecap
    let ownerID: UUID
    let originalEntries: Set<UUID>
    let apply: (InvitationGroup) -> Void

    init(guest: InvitationGroup.Guest, group: InvitationGroup, session: GameSession, recap: SharedSessionRecap,
         ownerID: UUID, originalEntries: Set<UUID>, apply: @escaping (InvitationGroup) -> Void) {
        self.guest = guest
        self.group = group
        self.session = session
        self.recap = recap
        self.ownerID = ownerID
        self.originalEntries = originalEntries
        self.apply = apply
        _selection = State(initialValue: guest.suggestion?.entryID)
    }

    private var rows: [Int] { session.entries.indices.filter { session.entries[$0].playerID != ownerID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(correcting ? "Change suggestion?" : "Suggest a player")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(verbatim: guest.label).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.body.bold())
                            .frame(width: 36, height: 36).background(.white.opacity(0.76), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                if correcting { confirmation } else { picker }
            }
            .foregroundStyle(Theme.forest)
            .padding(20).padding(.top, 10)
        }
        .background(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize || (!correcting && rows.count > 4)
                             ? [.large] : [.height(correcting ? 465 : 515), .large])
        .alert("Remove access?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { commit(remove: true) }
        } message: {
            Text("This guest will lose access and the play will stop counting in their stats. Other guests keep access.")
        }
        .alert("This invitation changed", isPresented: $failed) {
            Button("OK") { dismiss() }
        } message: { Text("Review the latest recipients and try again.") }
    }

    @ViewBuilder private var picker: some View {
        VStack(spacing: 0) {
            option(row: nil)
            ForEach(rows, id: \.self) { row in
                Divider().padding(.horizontal, 16)
                option(row: row)
            }
        }
        .modifier(InvitationPanel())
        Text("You can suggest each player to one guest.")
            .font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
        Button {
            if selection == guest.suggestion?.entryID { dismiss() }
            else { correcting = true }
        } label: { Text("Done").modifier(PrimaryButton()) }
        .buttonStyle(.plain)
        .accessibilityIdentifier("save-player-suggestion")
        Button(role: .destructive) { removing = true } label: {
            Text("Remove access").font(.subheadline).foregroundStyle(Theme.rust)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityIdentifier("remove-group-guest")
    }

    private func option(row: Int?) -> some View {
        let entry = row.map { session.entries[$0] }
        let reserved = entry.flatMap { group.reservation(for: $0, except: guest) }
        let original = entry.map { originalEntries.contains($0.id) } ?? false
        let unavailable = reserved != nil || original
        let selected = selection == entry?.id
        return Button { selection = entry?.id } label: {
            HStack(spacing: 12) {
                Image(systemName: unavailable ? "lock.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(!unavailable ? .title3 : .body)
                    .foregroundStyle(selected ? Theme.forest : Theme.ink.opacity(!unavailable ? 0.4 : 0.72))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.map(recap.playerLabel(at:)) ?? String(localized: "View only"))
                        .font(.headline)
                        .foregroundStyle(unavailable ? Theme.ink.opacity(0.72) : selected ? Theme.forest : Theme.ink)
                    if original {
                        Text("Reserved for the original invitation").font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
                    } else if let reserved {
                        Text("Reserved for \(reserved.label)").font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if row == nil { Image(systemName: "eye").accessibilityHidden(true) }
            }
            .padding(16)
            .frame(minHeight: 56)
            .background(Theme.sage.opacity(selected ? 0.58 : 0), in: .rect(cornerRadius: 18))
            .contentShape(.rect)
        }
        .buttonStyle(SuggestionOptionStyle())
        .disabled(unavailable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(row.map { "group-player-\($0)" } ?? "group-view-only")
    }

    @ViewBuilder private var confirmation: some View {
        VStack(spacing: 0) {
            comparison("Current", row: guest.row(in: session))
            Divider().padding(.leading, 16)
            comparison("New", row: rows.first { session.entries[$0].id == selection })
        }
        .modifier(InvitationPanel())
        if selection == nil {
            GroupNotice(icon: "eye", title: "This guest will be view only",
                        message: "The play will stop counting in their stats. Everyone keeps read-only access.")
        } else if guest.suggestion == nil {
            GroupNotice(icon: "person.crop.circle", title: "This guest decides whether to count the play",
                        message: "Their stats stay the same until they confirm. Everyone keeps read-only access.")
        } else {
            GroupNotice(icon: "arrow.triangle.2.circlepath", title: "Only this guest needs to confirm again",
                        message: "The play won’t count in their stats until they confirm the new player. Everyone keeps read-only access.")
        }
        Button { commit() } label: { Text("Change suggestion").modifier(PrimaryButton()) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("confirm-player-change")
        Button("Cancel") { dismiss() }.frame(maxWidth: .infinity, minHeight: 44)
    }

    private func comparison(_ label: LocalizedStringKey, row: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                .frame(minWidth: 66, alignment: .leading)
            Text(row.map(recap.playerLabel(at:)) ?? String(localized: "View only"))
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
    }

    private func commit(remove: Bool = false) {
        var updated = group
        do {
            if remove {
                try updated.remove(guest)
            } else {
                let entry = session.entries.first { $0.id == selection }
                guard selection == nil || entry != nil else { throw JournalCloudError.conflict }
                try updated.suggest(entry, to: guest, session: session, ownerID: ownerID)
            }
            apply(updated)
        } catch { failed = true }
    }
}

// Preserve the reservation explanation's contrast even when the control is disabled.
private struct SuggestionOptionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private enum InvitationLinkAction {
    case shared, copied

    var label: String { self == .copied ? String(localized: "Link copied") : String(localized: "Link shared") }
}

private struct InvitationDelivery: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dismiss) private var dismiss
    @State private var loading: UUID?
    @State private var failed = false
    @State private var presenter = SharePresenter()
    let sessionID: UUID
    let guestIDs: Set<UUID>
    let created: Bool
    @Binding var linkActions: [UUID: InvitationLinkAction]

    var body: some View {
        let guests = sharing.groups[sessionID]?.group?.guests.filter { guestIDs.contains($0.id) } ?? []
        NavigationStack {
            ScrollView {
                if let session = journal.data.sessions.first(where: { $0.id == sessionID }), !guests.isEmpty {
                    let recap = SharedSessionRecap(session: session, playerName: journal.name)
                    VStack(alignment: .leading, spacing: 20) {
                        InvitationHeader(recap: recap)
                        VStack(alignment: .leading, spacing: 8) {
                            if created {
                                Text(guests.count == 1 ? "Invitation created" : "Invitations created").font(.title2.bold())
                            }
                            Text("If an invitation hasn’t appeared in Inbox, share its private link. Only the invited Apple Account can accept it.")
                                .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.74))
                        }
                        ForEach(guests) { guest in
                            card(guest, session: session, recap: recap)
                                .overlay { if loading == guest.id { ProgressView() } }
                        }
                        .disabled(loading != nil)
                        if guests.contains(where: { linkActions[$0.id] != nil }) {
                            Label("These labels describe your last action. They don’t confirm delivery or acceptance.",
                                  systemImage: "info.circle")
                                .font(.footnote).foregroundStyle(Theme.ink.opacity(0.75))
                        }
                        GroupNotice(icon: "clock", title: "Send later",
                                    message: "Reopen Invite to session to get these links again. Closing this sheet leaves access in place.")
                    }
                    .foregroundStyle(Theme.forest)
                    .padding(20)
                } else {
                    ContentUnavailableView("Invitation unavailable", systemImage: "lock")
                }
            }
            .background(Theme.cream)
            .navigationTitle("Private links").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(loading != nil) }
            }
            .alert("Invitation unavailable", isPresented: $failed) {
                Button("OK") {}
            } message: { Text("Check your connection and this guest’s access, then try again.") }
            .background(SharePresentationAnchor(presenter: presenter))
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(loading != nil)
    }

    private func card(_ guest: InvitationGroup.Guest, session: GameSession, recap: SharedSessionRecap) -> some View {
        let row = guest.row(in: session)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        let action = linkActions[guest.id]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                InvitationAvatar(name: row.map { recap.players[$0].displayName }, row: row)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: guest.label).font(.headline).foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("link-recipient")
                    Text(verbatim: guest.detail(session, recap)).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                }
            }
            if let action { Text(verbatim: action.label).font(.footnote.weight(.semibold)) }
            layout {
                Button { send(guest, copy: true) } label: {
                    Label("Copy link", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.sage.opacity(0.55), in: .rect(cornerRadius: 12))
                }
                .accessibilityLabel("Copy link for \(guest.label)")
                Button { send(guest, copy: false) } label: {
                    Label(action == nil ? "Share link" : "Share again", systemImage: "square.and.arrow.up")
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.forest, in: .rect(cornerRadius: 12))
                }
                .accessibilityLabel(action == nil ? Text("Share invitation for \(guest.label)") :
                                        Text("\(action?.label ?? "") · Share again for \(guest.label)"))
            }
            .buttonStyle(.plain).font(.subheadline.weight(.semibold))
        }
        .padding(15).modifier(InvitationPanel())
    }

    private func send(_ guest: InvitationGroup.Guest, copy: Bool) {
        loading = guest.id
        Task {
            defer { loading = nil }
            do {
                let url = try await sharing.invitationURL(for: guest, sessionID: sessionID)
                if copy {
                    UIPasteboard.general.url = url
                    linkActions[guest.id] = .copied
                    return
                }
                // Distribute only the already-addressed URL.
                let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                var completion = ShareCompletion()
                controller.completionWithItemsHandler = { [id = guest.id] activity, completed, _, error in
                    completion.finish(.invitation, sessionID: sessionID, completed: completed && activity != nil,
                                      error: error, analytics: journal.analytics)
                    guard let activity, completed, error == nil else { return }
                    linkActions[id] = activity == .copyToPasteboard ? .copied : .shared
                }
                #if DEBUG && targetEnvironment(simulator)
                if UITestJournal.completeInvitationActivity(controller) { return }
                #endif
                presenter.present(controller)
            } catch { failed = true }
        }
    }
}
