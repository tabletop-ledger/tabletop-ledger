import SwiftUI

struct AutomaticShareSelection {
    var enabled = true
    var skipped: Set<UUID> = []

    func selected(_ targets: [AutomaticTarget]) -> [AutomaticTarget] {
        enabled ? targets.filter { !skipped.contains($0.playerID) } : []
    }
}

struct InlineRecipients: View {
    @Environment(JournalStore.self) private var journal
    let targets: [AutomaticTarget]
    @Binding var selection: AutomaticShareSelection
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "paperplane").font(.title3).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Share this recap").font(.headline)
                        Text("Only players who opted in").font(.footnote).foregroundStyle(connectionSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
                Toggle("Share this recap", isOn: $selection.enabled)
                    .labelsHidden().tint(Theme.forest)
                    .accessibilityHint("Only players who opted in")
                    .accessibilityIdentifier("share-this-recap")
            }
            .padding(.bottom, 14)
            ForEach(targets) { target in
                let name = journal.playerLabel(target.playerID)
                let selected = selection.enabled && !selection.skipped.contains(target.playerID)
                Divider()
                Button {
                    if !selection.skipped.insert(target.playerID).inserted { selection.skipped.remove(target.playerID) }
                } label: {
                    let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
                    row {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(selected ? Theme.forest : Theme.ink.opacity(0.42))
                        Text(name).font(.body.weight(.medium)).foregroundStyle(selected ? Theme.ink : connectionSecondary)
                        if !size.isAccessibilitySize { Spacer(minLength: 4) }
                        if !selected { Text("Skipped").font(.footnote.weight(.medium)).foregroundStyle(connectionSecondary) }
                    }
                    .padding(.horizontal, 2).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(!selection.enabled)
                .accessibilityLabel(name)
                .accessibilityValue(selected ? "Included" : "Skipped")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider()
            Label("The read-only recap shows everyone’s name and score. Notes and photos stay private.", systemImage: "lock")
                .font(.subheadline).foregroundStyle(connectionSecondary).padding(.top, 12)
        }
        .connectionPanel()
    }
}

struct AutomaticOwnerCard: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dynamicTypeSize) private var size
    let sharing: SessionSharing
    let link: OwnerConnection
    var management = false

    var body: some View {
        let name = journal.playerLabel(link.playerID)
        let status = sharing.automaticStatus(link)
        VStack(alignment: .leading, spacing: 10) {
            if link.currentGrant?.offer == nil && !management {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.title3.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.sage.opacity(0.7), in: .rect(cornerRadius: 12))
                        .accessibilityHidden(true)
                    Text("Share future sessions automatically?").font(.headline)
                }
                Text("You’re connected with \(Text(name).bold()). If they accept, they’ll get a read-only recap each time you log a game together.")
                    .foregroundStyle(Theme.ink)
                Text("You can skip any game before saving. Either of you can stop sharing anytime.")
                    .foregroundStyle(connectionSecondary)
                let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Button { update(.dismiss) } label: {
                        Text("Dismiss").frame(maxWidth: .infinity, minHeight: 46)
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.forest.opacity(0.22)))
                            .contentShape(Rectangle())
                    }
                    Button { update(.offer) } label: {
                        Text("Offer automatic sharing").multilineTextAlignment(.center)
                            .padding(.horizontal, 12).frame(maxWidth: size.isAccessibilitySize ? .infinity : nil, minHeight: 46)
                            .background(Theme.sage, in: .rect(cornerRadius: 14))
                    }
                    .layoutPriority(1)
                }
                .font(.subheadline.weight(.semibold)).padding(.top, 4)
            } else {
                ConnectionHeading(title: Text(name)) {
                    if status == .pending {
                        Label("Pending", systemImage: "clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(red: 0.44, green: 0.27, blue: 0.07))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Theme.gold.opacity(0.15), in: Capsule())
                    }
                }
                if link.currentGrant?.offer == nil {
                    Text("If they accept, they’ll receive read-only recaps of games you log together. You can skip any game.")
                        .foregroundStyle(connectionSecondary)
                    Button("Offer automatic sharing") { update(.offer) }.fontWeight(.semibold).frame(minHeight: 44)
                } else {
                    Group {
                        switch status {
                        case .pending: Text("You offered to share future recaps automatically.")
                        case .enabled: Text("You send automatic recaps. Stopping keeps past recaps available.")
                        case .ended: Text("Automatic sharing is off.")
                        case nil: Text("Couldn’t verify automatic sharing. Use Invite to session instead.")
                        }
                    }.foregroundStyle(connectionSecondary)
                    Divider()
                    Button(role: .destructive) { update(.stop) } label: {
                        Text(status == .pending ? "Cancel offer" : status == .enabled ? "Stop automatic sharing" : "Clear offer")
                            .fontWeight(.semibold).foregroundStyle(Color(red: 0.65, green: 0.22, blue: 0.09))
                            .frame(minHeight: 44)
                    }
                }
            }
        }
        .font(.subheadline)
        .connectionPanel()
        .disabled(sharing.updatingConnection)
    }

    private func update(_ action: AutomaticAction) {
        Task {
            do { try await sharing.updateConnection(link, action: .automatic(action)) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

struct AutomaticConsentCard: View {
    let sharing: SessionSharing
    let request: AutomaticRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if request.status == .pending {
                Label("Receive automatic recaps?", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                Text("\(Text(request.sender).bold()) wants to send you a read-only recap whenever they log a game with you.")
                    .foregroundStyle(Theme.ink)
                Label("Connected as \(Text(request.name).bold())", systemImage: "link").font(.subheadline)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.7), in: .rect(cornerRadius: 12))
                Text("Recaps go straight to Inbox. Your own games stay private. Only plays you confirm count in your stats. You can stop sharing anytime.")
                    .font(.subheadline).foregroundStyle(connectionSecondary)
                ConnectionActions(secondary: "Decline", primary: "Accept", cancel: { respond(false) }, confirm: { respond(true) })
            } else {
                Text("Automatic recaps from \(request.sender)").font(.headline)
                Text("Stopping keeps past recaps available.").font(.subheadline).foregroundStyle(connectionSecondary)
                Button("Stop receiving recaps", role: .destructive) { respond(false) }.frame(minHeight: 44)
            }
        }
        .connectionPanel(highlighted: request.status == .pending)
        .disabled(sharing.updatingConnection)
    }

    private func respond(_ accept: Bool) {
        Task {
            do { try await sharing.answerAutomatic(request, accept: accept) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

struct NewRecapCard: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var size
    let session: ReceivedSession
    let markRead: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Image(systemName: "dice.fill").font(.title3).foregroundStyle(Theme.rust)
                    .frame(width: 46, height: 46).background(Theme.rust.opacity(0.12), in: .rect(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.recap.game).font(.title3.bold())
                    let date = session.recap.date(in: calendar) ?? session.recap.day
                    let day = date.formatted(.dateTime.month(.abbreviated).day())
                    Text(session.senderName.map { "\(day) · \($0)" } ?? day)
                        .font(.subheadline).foregroundStyle(connectionSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Unread").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(Color(red: 0.59, green: 0.22, blue: 0.09))
                    .background(Theme.rust.opacity(0.1), in: Capsule())
            }
            Divider()
            Label("Shared automatically", systemImage: "arrow.triangle.2.circlepath").font(.subheadline.weight(.semibold))
            Text("Read-only. This game won’t count in your stats unless you confirm you played.")
                .font(.subheadline).foregroundStyle(connectionSecondary)
            ConnectionActions(secondary: "Mark as read", primary: "Open recap", cancel: markRead, confirm: open)
        }
        .connectionPanel()
    }
}

struct AutomaticRecapHeader: View {
    let sharing: SessionSharing
    let session: ReceivedSession

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label("Read-only recap", systemImage: "eye").font(.subheadline.weight(.semibold))
                Group {
                    if let name = session.senderName { Text("Shared automatically by \(name)") }
                    else { Text("Shared automatically") }
                }
                .font(.footnote).foregroundStyle(connectionSecondary)
            }
            Spacer()
            NavigationLink {
                SharingConnectionsView()
            } label: {
                Text("Manage").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                    .background(Theme.sage.opacity(0.8), in: Capsule())
            }
        }
        .foregroundStyle(Theme.forest)
        .onAppear { sharing.inbox.markRead(session.id) }
    }
}

struct AutomaticAccess: View {
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @State private var removing: AutomaticDelivery?
    let session: GameSession

    var body: some View {
        if let sharing {
            let sent = sharing.deliveries(for: session.id)
            let pending = sharing.unconfirmed(for: session.id)
            let sending = sharing.sending.contains(session.id)
            if !sent.isEmpty || !pending.isEmpty || sending {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Automatic recaps", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                    if sending {
                        ProgressView("Sharing recap…")
                    } else if !pending.isEmpty {
                        let names = pending.map { journal.playerLabel($0.playerID) }.formatted()
                        Text("Session saved. Delivery to \(names) is unconfirmed. Check access or use Invite to session.")
                        let eligible = sharing.automaticTargets(in: session)
                        let retry = pending.filter(eligible.contains)
                        if !retry.isEmpty {
                            if retry.count < pending.count {
                                Text("Retry only for \(retry.map { journal.playerLabel($0.playerID) }.formatted()).")
                            }
                            Button("Retry sharing") { sharing.shareSavedSession(session.id, with: retry) }
                                .fontWeight(.semibold).frame(minHeight: 44)
                        }
                    }
                    ForEach(sent) { delivery in
                        Divider()
                        HStack {
                            Text(journal.playerLabel(delivery.target.playerID)).fontWeight(.medium)
                            Spacer()
                            Button("Remove access", role: .destructive) { removing = delivery }
                                .frame(minHeight: 44)
                                .disabled(sharing.offline || sharing.updatingConnection)
                        }
                    }
                    if !sent.isEmpty {
                        Text("Edits update this recap. Removing access affects only this game. Manage future sharing in Sharing connections.")
                            .foregroundStyle(connectionSecondary)
                    }
                }
                .font(.subheadline).connectionPanel()
                .confirmationDialog("Remove access to this recap?", isPresented: Binding(
                    get: { removing != nil }, set: { if !$0 { removing = nil } }
                ), presenting: removing) { delivery in
                    Button("Remove access", role: .destructive) {
                        Task {
                            do { try await sharing.revokeAutomatic(delivery) }
                            catch { sharing.reportOwnerError(error) }
                        }
                    }
                } message: { delivery in
                    Text("\(journal.playerLabel(delivery.target.playerID)) will lose access to this recap. Future sharing stays the same.")
                }
            }
        }
    }
}
