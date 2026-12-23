#if DEBUG
import Foundation
#if targetEnvironment(simulator)
import CloudKit
import Contacts
import UIKit
#endif

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    #if targetEnvironment(simulator)
    // Use the same atomic write and offer eligibility as the editor. Only a
    // fresh, UUID-backed scratch journal can request this first save.
    static func saveFirstSessionIfRequested(in store: JournalStore) -> JournalStore.SavedSession? {
        let environment = ProcessInfo.processInfo.environment
        guard let game = environment["TABLETOP_LEDGER_TEST_FIRST_SAVE"],
              environment["TABLETOP_LEDGER_TEST_JOURNAL"].flatMap(UUID.init(uuidString:)) != nil,
              store.data.sessions.isEmpty else { return nil }

        let session = GameSession(game: game, entries: [Entry(playerID: store.me.id)])
        do {
            return try store.save(session, players: [store.me])
        } catch {
            preconditionFailure("Could not save the first UI test session")
        }
    }

    static var simulatesGroupInvitations: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil &&
            environment["TABLETOP_LEDGER_TEST_GROUP"] == "1"
    }

    private static func fixtureURL(_ id: UUID) -> URL {
        URL.temporaryDirectory.appending(path: "ui-test-journal-\(id.uuidString).json")
    }

    private static func simulateInvitations(in sharing: SessionSharing, journal: JournalStore,
                                            session: GameSession, longAddress: Bool) throws {
        var group = InvitationGroup()
        let addresses = [longAddress ? "elm.game.night@example.com" : "elm@example.com", "oak@example.com", "ivy@example.com"]
        for (index, address) in addresses.enumerated() {
            try group.add(address)
            if index < 2 {
                try group.suggest(session.entries[index + 1], to: group.guests[index],
                                  session: session, ownerID: journal.me.id)
            }
            let share = CKRecord.ID(recordName: "share-\(index)")
            let key = CloudKitSessionSharing.recipientKey(shareID: share, participantID: "guest-\(index)")
            try group.bind(.init(shareName: share.recordName, recipientKey: key), to: group.guests[index])
        }
        sharing.simulateOwner(session.id, photoCount: nil, group: group)
        var refresh = 0
        sharing.simulatedOwnerRefresh = { [weak sharing] in
            refresh += 1
            var statuses: [UUID: InvitationStatus] = [:]
            for (index, guest) in group.guests.enumerated() {
                let participant = refresh == 3 && index == 0 ? "replacement" : "guest-\(index)"
                statuses[guest.id] = CloudKitSessionSharing.invitationStatus(
                    for: guest, shareID: CKRecord.ID(recordName: "share-\(index)"), participantID: participant,
                    role: .privateUser, permission: .readOnly, acceptance: index == 1 && refresh == 1 ? .pending : .accepted
                )
            }
            sharing?.simulateOwner(session.id, photoCount: nil, group: group, statuses: statuses)
        }
    }

    // Exercise the real activity controller's completion handler without sending a link.
    private static var invitationActivities = (ProcessInfo.processInfo.environment["TABLETOP_LEDGER_TEST_ACTIVITIES"] ?? "")
        .split(separator: ",")

    static func completeInvitationActivity(_ controller: UIActivityViewController) -> Bool {
        guard simulatesGroupInvitations, !invitationActivities.isEmpty else { return false }
        guard let complete = controller.completionWithItemsHandler else {
            preconditionFailure("Missing invitation activity handler")
        }
        switch invitationActivities.removeFirst() {
        case "share": complete(.message, true, nil, nil)
        case "copy": complete(.copyToPasteboard, true, nil, nil)
        case "cancel": complete(.copyToPasteboard, false, nil, nil)
        case "fail": complete(.message, true, nil, CocoaError(.fileWriteUnknown))
        default: preconditionFailure("Unknown synthetic invitation activity")
        }
        return true
    }

    /// A shared, in-memory fixture for two independent inboxes. Use the
    /// production row identity, review, decision and participation logic.
    @MainActor final class SyntheticMatch {
        let owner: JournalStore
        let sessionID: UUID
        let route = PlayerMatchRoute(container: "synthetic", owner: "synthetic-owner", guest: "synthetic-viewer",
                                     share: "synthetic-share", recipient: "synthetic-participant")
        let share = CKRecord.ID(recordName: "synthetic-share")
        let root = CKRecord.ID(recordName: "recap-synthetic",
                               zoneID: .init(zoneName: "synthetic-zone", ownerName: "synthetic-owner"))
        var recap: SharedSessionRecap
        var stamp: SessionShareDraft.Source
        var delivery: PlayerRequestDelivery?
        var revoked = false

        init(owner: JournalStore, session: GameSession) {
            self.owner = owner
            sessionID = session.id
            let draft = SessionShareDraft(session: session, journal: owner)
            stamp = draft.source
            recap = draft.recap(for: share)
            recap.updateMatches(from: nil, eligible: draft.requestableRows, active: [])
        }

        func received() -> ReceivedSession {
            var item = ReceivedSession(id: share.recordName, zone: root.zoneID, recap: recap,
                                       recipientKey: route.recipient, rootID: root, route: route)
            item.requestChecked = true
            item.pendingRequest = delivery?.intent
            return item
        }

        func post(_ offer: UUID) throws {
            guard delivery == nil, !revoked, received().canRequest, recap.requestRows.values.contains(offer) else {
                throw JournalCloudError.conflict
            }
            let intent = PlayerRequestIntent(id: UUID(), root: root.recordName, offer: offer)
            delivery = PlayerRequestDelivery(address: route.address, intent: intent)
        }

        func review() -> PlayerRequest? {
            guard !revoked, let delivery, let session = owner.data.sessions.first(where: { $0.id == sessionID }) else { return nil }
            let draft = SessionShareDraft(session: session, journal: owner)
            return draft.review(delivery, route: route, name: "Rowan Vale", session: session, published: recap,
                                shareID: share, stamp: stamp, guest: nil)
        }

        func answer(_ request: PlayerRequest, approve: Bool) throws {
            guard review() == request, let session = owner.data.sessions.first(where: { $0.id == sessionID }) else {
                throw JournalCloudError.conflict
            }
            try stamp.answer(request, approve: approve, route: route, session: session, ownerID: owner.me.id,
                             guest: nil, recap: &recap)
            delivery = nil
        }
    }

    final class SyntheticInbox: InboxTransport {
        var match: SyntheticMatch?
        weak var host: SessionSharing?
        var user = CKRecord.ID(recordName: "synthetic-viewer")
        var items: [InboxInvitation] = []
        var sessions: [String: ReceivedSession] = [:]
        var error: JournalCloudError?
        var incomplete = false
        var acceptedIDs: [String] = []

        func account() async throws -> CKRecord.ID {
            if let error { throw error }
            return user
        }

        func invitations(account: CKRecord.ID) async throws -> InboxSnapshot {
            guard user == account else { throw JournalCloudError.accountChanged }
            var snapshot = InboxSnapshot(invitations: items, incomplete: incomplete)
            if let match, let delivery = match.delivery, delivery.address.recipient == account.recordName {
                // A connection reply invalidates both sides. Recheck the fixture's
                // owned share too, so the independent player request stays visible.
                if let host, !host.checkedOwned, !match.revoked {
                    host.simulateOwner(match.sessionID, photoCount: nil)
                }
                snapshot.deliveries[delivery.address.id] = delivery
            }
            return snapshot
        }

        func changeRequest(in session: ReceivedSession, offer: UUID?, account: CKRecord.ID) async throws -> ReceivedSession {
            guard let match, !match.revoked, match.route.address.sender == account.recordName,
                  session == match.received() else { throw JournalCloudError.conflict }
            if let offer { try match.post(offer) }
            else { match.delivery = nil }
            return match.received()
        }

        func playerRequests(_ deliveries: [String: PlayerRequestDelivery], owned: CloudKitSessionSharing.OwnerInvitations,
                            journal: JournalStore, account: CKRecord.ID) async throws -> [PlayerRequest] {
            guard let match, let request = match.review(),
                  deliveries[request.delivery.address.id] == request.delivery else { return [] }
            return [request]
        }

        func answerRequest(_ request: PlayerRequest, approve: Bool, journal: JournalStore,
                           account: CKRecord.ID) async throws {
            guard let match, match.route.address.recipient == account.recordName else { throw JournalCloudError.conflict }
            try match.answer(request, approve: approve)
            if let host, let session = journal.data.sessions.first(where: { $0.id == match.sessionID }) {
                let reserved = try LegacyPlayerReservations(session: session,
                    draft: SessionShareDraft(session: session, journal: journal), shareID: match.share,
                    published: match.recap, nomination: match.stamp.nomination)
                host.simulateOwner(session.id, photoCount: nil, reservedEntryIDs: reserved.entryIDs)
            }
        }

        func resolve(_ item: InboxInvitation, account: CKRecord.ID) async throws -> SessionInvitation {
            if let error { throw error }
            guard account == user else { throw JournalCloudError.accountChanged }
            guard items.contains(item), let session = sessions[item.recapID] else {
                throw JournalCloudError.invalidRecord
            }
            return .fixture(session)
        }

        func verifyRecap(_ item: ReceivedSession, account: CKRecord.ID) async throws -> ReceivedSession {
            if let error { throw error }
            guard account == user else { throw JournalCloudError.accountChanged }
            if let match, item.id == match.share.recordName, !match.revoked { return match.received() }
            guard let session = sessions[item.id] else { throw JournalCloudError.invalidRecord }
            return session
        }

        func received(previous: [ReceivedSession], account: CKRecord.ID) async throws -> [ReceivedSession] {
            guard user == account else { throw JournalCloudError.accountChanged }
            guard account.recordName == "synthetic-viewer" || account.recordName == match?.route.address.recipient else {
                return []
            }
            return (acceptedIDs + previous.map(\.id)).compactMap { id in
                if let match, id == match.share.recordName, match.route.address.sender == account.recordName {
                    return match.revoked ? nil : match.received()
                }
                return sessions[id]
            }
        }

        func answerConnection(_ expected: GuestConnection, connect: Bool, account: CKRecord.ID) async throws {
            guard user == account, var current = sessions[expected.id], current.connection == expected,
                  expected.matches(current) else { throw JournalCloudError.conflict }
            if connect { current.connection?.accepted = true }
            else { current.connection = nil }
            sessions[expected.id] = current
        }

        func addRequest() -> ReceivedSession {
            let item = add("Birch Isles", from: "Hazel Brooke", daysAgo: 2, player: "Rowan")
            let original = sessions[item.recapID]!
            var recap = original.recap
            let proposal = SharedSessionRecap.Proposal(id: UUID(), row: 1, recipient: user.recordName)
            let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
            recap.proposal = proposal
            recap.connectionOffer = offer
            let root = CKRecord.ID(recordName: "synthetic-root", zoneID: original.zone)
            var session = ReceivedSession(id: original.id, zone: original.zone, recap: recap,
                                          recipientKey: proposal.recipient, rootID: root)
            session.senderName = item.sender
            session.shareID = CKRecord.ID(recordName: "recap-share", zoneID: original.zone)
            session.connection = GuestConnection(id: session.id, root: root,
                share: CKRecord.ID(recordName: "connection-share", zoneID: original.zone),
                offer: offer, proposal: proposal, player: recap.players[1], game: recap.game, day: recap.day,
                accepted: false, ownerName: item.sender)
            sessions[session.id] = session
            acceptedIDs.append(session.id)
            return session
        }

        func add(_ game: String, from sender: String?, daysAgo: Int, reference: Date = .now,
                 player: String = "Kit Grove") -> InboxInvitation {
            let names = ["Sage Ash", player, "Laurel Hill", "Piper Oak"]
            let entries = ["48", "63", "51", "42"].enumerated().map { index, score in
                Entry(playerID: UUID(), score: score, isWinner: index == 1)
            }
            let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: reference)!
            let session = GameSession(game: game, date: date, entries: entries)
            let roster = Dictionary(uniqueKeysWithValues: zip(entries.map(\.playerID), names))
            var recap = SharedSessionRecap(session: session, playerName: { roster[$0]! })
            recap.rowIDs = entries.map { _ in UUID().uuidString }
            let zone = CKRecordZone.ID(zoneName: "fixture", ownerName: "synthetic-sender")
            let id = CloudKitSessionSharing.opaqueKey([game, user.recordName])
            var received = ReceivedSession(id: id, zone: zone, recap: recap)
            received.senderName = sender
            sessions[id] = received
            let address = InvitationAddress(container: "synthetic", sender: zone.ownerName, recipient: user.recordName,
                                            id: "invite-" + id)
            let item = InboxInvitation(address: address, url: URL(string: "https://example.invalid/\(id)")!,
                                       recapID: id, date: date, sender: sender)
            items.append(item)
            return item
        }
    }

    private static func requestFixture(journal: JournalStore, url: URL, owner: Bool) -> SessionSharing {
        let transport = SyntheticInbox()
        let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url, inboxTransport: transport)
        let earlier = transport.add("Azure Tiles", from: "Leo Brooks", daysAgo: 7)
        let oldest = transport.add("Meadow Wings", from: "Ivy Wu", daysAgo: 11)
        var sessions = [earlier, oldest].compactMap { transport.sessions[$0.recapID] }
        let session = journal.data.sessions[0]
        let entry = session.entries[1]
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: entry.id, playerID: entry.playerID,
                                                     recipient: "synthetic-participant")
        let recap = SessionShareDraft(session: session, journal: journal, nomination: nomination).recap
        if owner {
            sharing.inbox.markRead(transport.add("Amber Trail", from: "June Park", daysAgo: 2).id)
            let request = OwnerConnection(sessionID: session.id, nomination: nomination,
                recipient: CKRecord.ID(recordName: "synthetic-guest"), state: .requested,
                context: ConnectionContext(recap), guestName: "Sam Rivera", guestRequest: UUID())
            sharing.simulateOwner(session.id, photoCount: nil, connections: [request])
        } else {
            let zone = CKRecordZone.ID(zoneName: "fixture", ownerName: "fixture-owner")
            var received = ReceivedSession(id: "synthetic-guest-play", zone: zone, recap: recap,
                                           recipientKey: nomination.recipient, rootID: .init(recordName: "recap-test", zoneID: zone))
            received.shareID = .init(recordName: "share-test", zoneID: zone)
            received.senderName = "Mira Patel"
            received.guestRequest = GuestRequest(session: received, container: "fixture", account: transport.user,
                                                 intent: GuestIntent())
            sessions.append(received)
            transport.sessions[received.id] = received
        }
        sharing.simulateRefresh(sessions, confirmed: ["synthetic-guest-play"])
        return sharing
    }

    private static func inboxFixture(journal: JournalStore, url: URL) -> SessionSharing {
        let transport = SyntheticInbox()
        let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url, inboxTransport: transport)
        if let side = ProcessInfo.processInfo.environment["TABLETOP_LEDGER_TEST_CONNECTIONS"] {
            let previous = transport.add("Willow Ferry", from: "Ember Moss", daysAgo: 6)
            transport.acceptedIDs = [previous.recapID]
            if side == "recipient" {
                _ = transport.add("Starling Ridge", from: "Piper Oak", daysAgo: 1)
                let request = transport.addRequest()
                transport.acceptedIDs.append(request.id) // A repeated delivery is one action.
            } else {
                let older = transport.add("Clover Cove", from: "Kit Grove", daysAgo: 9)
                transport.acceptedIDs.append(older.recapID)
                for session in journal.data.sessions {
                    let entry = session.entries[1]
                    let nomination = SessionShareDraft.Nomination(id: entry.id, entryID: entry.id,
                                                                  playerID: entry.playerID, recipient: "bound")
                    let link = OwnerConnection(sessionID: session.id, nomination: nomination,
                                               recipient: CKRecord.ID(recordName: "guest"), state: .available)
                    sharing.simulateOwner(session.id, photoCount: nil, connections: [link])
                }
            }
            return sharing
        }
        let first = transport.add("Moonlit Harbor", from: "Sage Ash", daysAgo: 0)
        transport.items.append(first)
        _ = transport.add("Starling Ridge", from: "Piper Oak", daysAgo: 1)
        sharing.inbox.markRead(transport.add("Cedar Trail", from: nil, daysAgo: 3).id)
        let previous = transport.add("Willow Ferry", from: "Ember Moss", daysAgo: 4)
        let older = transport.add("Clover Cove", from: "Bramble Lane", daysAgo: 8)
        sharing.simulateRefresh([previous, older].compactMap { transport.sessions[$0.recapID] })
        return sharing
    }

    private static func longInbox(journal: JournalStore, url: URL, caughtUp: Bool) -> SessionSharing {
        let transport = SyntheticInbox()
        let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url, inboxTransport: transport)
        let match = SyntheticMatch(owner: journal, session: journal.data.sessions[0])
        transport.user = CKRecord.ID(recordName: match.route.address.recipient)
        transport.host = sharing
        transport.match = match
        let games = [("Meadow Wings", "Ivy Bloom", 11), ("Willow Ferry", "Ember Moss", 2),
                     ("Azure Tiles", "Piper Oak", 15), ("Clover Cove", "Bram Lane", 4),
                     ("Autumn Fields", "Jules West", 19), ("Amber Trail", "June Park", 7),
                     ("Birch Isles", "Hazel Reed", 24)]
        var accepted = games.map { game, sender, age in
            let item = transport.add(game, from: sender, daysAgo: age)
            return transport.sessions[item.recapID]!
        }
        if !caughtUp {
            // The incoming connection belongs to the oldest recap, outside the preview.
            let old = accepted.removeLast()
            var recap = old.recap
            let proposal = SharedSessionRecap.Proposal(id: UUID(), row: 1, recipient: "fixture-recipient")
            let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
            recap.proposal = proposal
            recap.connectionOffer = offer
            let root = CKRecord.ID(recordName: "fixture-root", zoneID: old.zone)
            var session = ReceivedSession(id: old.id, zone: old.zone, recap: recap,
                                          recipientKey: proposal.recipient, rootID: root)
            session.senderName = old.senderName
            session.connection = GuestConnection(id: old.id, root: root,
                share: CKRecord.ID(recordName: "fixture-link", zoneID: old.zone), offer: offer, proposal: proposal,
                player: recap.players[1], game: recap.game, day: recap.day, accepted: false, ownerName: old.senderName)
            transport.sessions[old.id] = session
            accepted.append(session)
        }
        sharing.simulateRefresh(accepted, account: transport.user)
        guard !caughtUp else { return sharing }

        do { try match.post(match.recap.requestRows[2]!) }
        catch { preconditionFailure("Invalid synthetic player request") }
        sharing.simulateOwner(match.sessionID, photoCount: nil)
        for game in journal.data.sessions.dropFirst() {
            let row = game.entries[1]
            let nomination = SessionShareDraft.Nomination(id: row.id, entryID: row.id, playerID: row.playerID,
                                                         recipient: "fixture-participant")
            let recap = SessionShareDraft(session: game, journal: journal, nomination: nomination).recap
            let link = OwnerConnection(sessionID: game.id, nomination: nomination,
                                       recipient: CKRecord.ID(recordName: "fixture-guest"), state: .available,
                                       context: ConnectionContext(recap))
            sharing.simulateOwner(game.id, photoCount: nil, connections: [link])
        }
        _ = transport.add("Moonlit Harbor", from: "Sage Ash", daysAgo: 0)
        _ = transport.add("Lunar Market", from: "Mira Vale", daysAgo: 45)
        let opened = ["June Park", "Ivy Bloom", "Piper Oak", "Ember Moss", "Bram Lane",
                      "Faye Brook", "Cedar Robin", "Wren Stone", "Ari Fern", "Luna Field"]
        for (index, name) in opened.enumerated() {
            sharing.inbox.markRead(transport.add("Open game \(index)", from: name, daysAgo: index + 1).id)
        }
        return sharing
    }

    static func automaticFixture(_ mode: String, journal: JournalStore, url: URL) -> SessionSharing {
        let transport = SyntheticInbox()
        let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url, inboxTransport: transport)
        for (offset, game) in ["Willow Path", "Cobalt Bay", "Amber Valley"].enumerated() {
            let item = transport.add(game, from: ["River Gray", "Sage Lee", "Lane West"][offset], daysAgo: offset + 2)
            transport.acceptedIDs.append(item.recapID)
        }
        if mode == "consent" || mode == "recap" {
            var original = transport.addRequest()
            original.connection?.accepted = true
            let proposal = original.connection!.proposal
            let feed = AutomaticFeed(nonce: UUID(), proposalID: proposal.id, participant: proposal.recipient,
                                     connection: original.connection!.offer.id)
            let scope = try! feed.scope(container: "synthetic", owner: original.zone.ownerName, guest: transport.user.recordName)
            let share = CKRecord.ID(recordName: "synthetic-feed", zoneID: original.zone)
            original.automaticRequest = AutomaticRequest(
                root: original.rootID!, originalShare: original.shareID!, share: share, feed: feed, scope: scope,
                sender: original.senderName!, name: original.connection!.player.displayName, reply: GuestIntent(),
                status: mode == "recap" ? .enabled : .pending
            )
            transport.sessions[original.id] = original
            if mode == "recap" {
                let item = transport.add("Maple Crossing", from: original.senderName, daysAgo: 0, player: "Rowan")
                let raw = transport.sessions[item.recapID]!
                var recap = raw.recap
                recap.proposal = .init(id: UUID(), row: 1, recipient: "viewer")
                var received = ReceivedSession(id: raw.id, zone: raw.zone, recap: recap, recipientKey: "viewer",
                                               rootID: CKRecord.ID(recordName: "automatic-game", zoneID: raw.zone))
                received.senderName = original.senderName
                received.feed = feed
                received.shareID = share
                transport.sessions[received.id] = received
                transport.acceptedIDs.append(received.id)
            }
        } else if let session = journal.data.sessions.first {
            let links = session.entries.dropFirst().prefix(mode == "sender" ? 2 : 3).enumerated().map { index, entry in
                let guest = "synthetic-guest-\(index)"
                var nomination = SessionShareDraft.Nomination(id: UUID(), entryID: entry.id, playerID: entry.playerID,
                                                              recipient: guest)
                let request = UUID()
                if mode != "sender" || index != 0 {
                    nomination.automatic = AutomaticGrant(connection: request,
                        offer: .init(id: UUID(), url: URL(string: "https://example.invalid")!), shareName: guest)
                }
                return OwnerConnection(sessionID: session.id, nomination: nomination, recipient: CKRecord.ID(recordName: guest),
                                       state: .connected, guestRequest: request)
            }
            sharing.simulateOwner(session.id, photoCount: nil, connections: links)
            for link in links where link.feed != nil {
                sharing.simulateAutomatic(mode == "sender" ? .pending : .enabled, for: link.requestID)
            }
            if mode == "retry", let next = journal.data.sessions.last {
                let targets = Array(sharing.automaticTargets(in: next).prefix(2))
                sharing.simulateDeliveryFailure = true
                sharing.shareSavedSession(next.id, with: targets)
                Task {
                    while sharing.sending.contains(next.id) { await Task.yield() }
                    sharing.simulateDeliveryFailure = false
                    if let withdrawn = targets.last { sharing.simulateAutomatic(.ended, for: withdrawn.connection) }
                }
            }
        }
        transport.items = []
        return sharing
    }

    static func sessionSharing(journal: JournalStore) -> SessionSharing {
        let environment = ProcessInfo.processInfo.environment
        if let mode = environment["TABLETOP_LEDGER_TEST_AUTOMATIC"],
           let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)) {
            let url = URL.temporaryDirectory.appending(path: "automatic-\(id.uuidString).json")
            return automaticFixture(mode, journal: journal, url: url)
        }
        if simulatesGroupInvitations, let mode = environment["TABLETOP_LEDGER_TEST_CONNECTIONS"],
           let source = journal.data.sessions.last, source.entries.count > 1 {
            let incoming = mode == "guest-request"
            let sharing = SessionSharing(journal: journal, containerID: nil, inboxTransport: incoming ? SyntheticInbox() : nil)
            let entry = source.entries[1]
            let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: entry.id, playerID: entry.playerID,
                                                         recipient: "synthetic-connected")
            let link = OwnerConnection(sessionID: source.id, nomination: nomination,
                                       recipient: CKRecord.ID(recordName: "synthetic-connected"), state: .connected)
            sharing.simulateOwner(source.id, photoCount: nil, connections: [link])
            if mode == "accepted" || incoming, let game = journal.data.sessions.first, game.entries.count == 3 {
                var group = InvitationGroup()
                var links: [OwnerConnection] = []
                do {
                    try group.addConnected(entry.playerID, label: journal.playerLabel(entry.playerID))
                    try group.add("iris@example.org")
                    for (index, guest) in group.guests.enumerated() {
                        try group.suggest(game.entries[index + 1], to: guest, session: game, ownerID: journal.me.id)
                        try group.bind(.init(shareName: "share-\(index)", recipientKey: "account-\(index)"),
                                       to: group.guests[index])
                        guard let nomination = group.guests[index].boundNomination else { preconditionFailure() }
                        let requested = incoming && index == 1
                        let recap = SessionShareDraft(session: game, journal: journal, nomination: nomination).recap
                        links.append(OwnerConnection(sessionID: game.id, nomination: nomination,
                            recipient: index == 0 ? link.recipient : CKRecord.ID(recordName: "synthetic-new"),
                            state: requested ? .requested : .available, context: ConnectionContext(recap),
                            guestName: requested ? "Iris Reed" : nil, guestRequest: requested ? UUID() : nil,
                            guestID: guest.id))
                    }
                } catch { preconditionFailure("Invalid synthetic invitations") }
                let statuses = Dictionary(uniqueKeysWithValues: group.guests.map { ($0.id, InvitationStatus.accepted) })
                sharing.simulateOwner(game.id, photoCount: nil, connections: links, group: group, statuses: statuses)
            }
            return sharing
        }
        if simulatesGroupInvitations, let addresses = environment["TABLETOP_LEDGER_TEST_RECIPIENTS"],
           let session = journal.data.sessions.first {
            let sharing = SessionSharing(journal: journal, containerID: nil)
            var group = InvitationGroup()
            do {
                for address in addresses.split(separator: ",") { try group.add(String(address)) }
            } catch { preconditionFailure("Invalid invitation recipients") }
            sharing.simulateOwner(session.id, photoCount: nil, group: group)
            return sharing
        }
        guard environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil,
              let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)),
              environment["TABLETOP_LEDGER_TEST_MATCH"] != nil ||
              environment["TABLETOP_LEDGER_TEST_INBOX"] != nil ||
              environment["TABLETOP_LEDGER_TEST_INVITATION"] == "1" || environment["TABLETOP_LEDGER_TEST_GALLERY"] != nil ||
                environment["TABLETOP_LEDGER_TEST_CONNECTIONS"] != nil ||
                environment["TABLETOP_LEDGER_TEST_GROUP_STATUSES"] != nil else {
            return SessionSharing(journal: journal, containerID: nil)
        }
        let url = URL.temporaryDirectory.appending(path: "ui-test-removals-\(id.uuidString).json")
        if let mode = environment["TABLETOP_LEDGER_TEST_MATCH"] {
            let transport = SyntheticInbox()
            let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url, inboxTransport: transport)
            let owner = mode == "host" ? journal : JournalStore(url: fixtureURL(UUID()))
            do {
                if mode != "host" {
                    let guests = [Player(name: "Rowan"), Player(name: "Rowan"), Player(name: "Finch")]
                    try owner.renameMe("Hazel")
                    let entries = [Entry(playerID: owner.me.id, score: "56"),
                                   Entry(playerID: guests[0].id, score: "48"),
                                   Entry(playerID: guests[1].id, score: "63", isWinner: true),
                                   Entry(playerID: guests[2].id, score: "39")]
                    try owner.save(GameSession(game: "Lantern Grove", entries: entries), players: guests)
                }
                let match = SyntheticMatch(owner: owner, session: owner.data.sessions[0])
                transport.match = match
                if mode != "guest" { try match.post(match.recap.requestRows[2]!) }
                if mode == "host" {
                    transport.host = sharing
                    transport.user = CKRecord.ID(recordName: match.route.address.recipient)
                    sharing.inbox.markRead(transport.add("Cedar Trail", from: "Piper Oak", daysAgo: 1).id)
                    let previous = transport.add("Willow Ferry", from: "Ember Moss", daysAgo: 4)
                    let older = transport.add("Clover Cove", from: "Sage Ash", daysAgo: 8)
                    sharing.simulateRefresh([previous, older].compactMap { transport.sessions[$0.recapID] }, account: transport.user)
                    sharing.simulateOwner(match.sessionID, photoCount: nil)
                } else {
                    if mode == "approved" { try match.answer(match.review()!, approve: true) }
                    SessionSharingAppDelegate.inbox.invitation = .fixture(match.received())
                }
            } catch { preconditionFailure("Invalid synthetic player request") }
            return sharing
        }
        if let mode = environment["TABLETOP_LEDGER_TEST_INBOX"] {
            if mode == "mixed" || mode == "caught-up" {
                return longInbox(journal: journal, url: url, caughtUp: mode == "caught-up")
            }
            if mode == "sender" || mode == "guest" {
                return requestFixture(journal: journal, url: url, owner: mode == "sender")
            }
            return inboxFixture(journal: journal, url: url)
        }
        let sharing = SessionSharing(journal: journal, containerID: nil, removalsURL: url)
        if let mode = environment["TABLETOP_LEDGER_TEST_GROUP_STATUSES"],
           let saved = journal.data.sessions.first, saved.entries.count >= 3 {
            do {
                try simulateInvitations(in: sharing, journal: journal, session: saved, longAddress: mode == "large")
            } catch { preconditionFailure("Invalid UI test group invitation fixture") }
            return sharing
        }
        if let mode = environment["TABLETOP_LEDGER_TEST_CONNECTIONS"],
           let saved = journal.data.sessions.first, saved.entries.count > 1 {
            let states: [OwnerConnection.State] = mode == "requests" ? [.available, .pending, .connected]
                : [mode == "ask" ? .available : .connected]
            for (session, state) in zip(journal.data.sessions, states) {
                let entry = session.entries[1]
                let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: entry.id, playerID: entry.playerID,
                                                             recipient: "synthetic-viewer")
                let link = OwnerConnection(sessionID: session.id, nomination: nomination,
                                           recipient: CKRecord.ID(recordName: "synthetic-\(entry.playerID)"), state: state)
                sharing.simulateOwner(session.id, photoCount: nil, connections: [link])
            }
            if mode != "ask" {
                var another = saved
                another.game = "Birch Isles"
                another.date = Calendar.current.date(byAdding: .day, value: -3, to: saved.date)!
                let owner = mode == "requests" ? "Hazel Brooke" : nil
                var recap = SharedSessionRecap(session: another) { id in
                    if let owner, id == saved.entries[0].playerID { return owner }
                    if owner != nil, id == saved.entries[1].playerID { return "Rowan" }
                    return journal.name(id)
                }
                let proposal = SharedSessionRecap.Proposal(id: UUID(), row: 1, recipient: "synthetic-viewer")
                let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
                recap.proposal = proposal
                recap.connectionOffer = offer
                let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
                let root = CKRecord.ID(recordName: "synthetic-root", zoneID: zone)
                var received = ReceivedSession(id: "synthetic-share", zone: zone, recap: recap,
                                               recipientKey: proposal.recipient, rootID: root)
                received.connection = GuestConnection(id: received.id, root: root,
                    share: CKRecord.ID(recordName: "synthetic-link", zoneID: zone), offer: offer, proposal: proposal,
                    player: recap.players[1], game: recap.game, day: recap.day, accepted: mode == "connected",
                    ownerName: owner)
                sharing.simulateRefresh([received])
            }
            return sharing
        }
        if let mode = environment["TABLETOP_LEDGER_TEST_GALLERY"], let saved = journal.data.sessions.first {
            if mode == "owner" {
                sharing.simulateOwner(saved.id, photoCount: saved.photos.count)
            } else if mode == "offline" {
                var recap = SharedSessionRecap(session: saved, playerName: journal.name)
                let tokens = saved.photos.map { _ in UUID() }
                recap.photoIDs = tokens
                let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
                sharing.simulateRefresh([ReceivedSession(id: "synthetic-share", zone: zone, recap: recap)])
                if let gallery = sharing.galleries["synthetic-share"] {
                    for (index, token) in tokens.enumerated() where index != 1 {
                        gallery.finish(token, data: saved.photos[index].data, attempt: gallery.attempt)
                    }
                }
                Task { await sharing.connectivityChanged(connected: false) }
            }
            return sharing
        }
        if let ownerID = environment["TABLETOP_LEDGER_TEST_INVITING_JOURNAL_ID"].flatMap(UUID.init(uuidString:)) {
            // Rebuild the outgoing payload from the host's actual save, then open it in a separate journal.
            let owner = JournalStore(url: fixtureURL(ownerID))
            guard let game = owner.data.sessions.first else { preconditionFailure("Missing host fixture") }
            let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
            let share = CKRecord.ID(recordName: "synthetic-share", zoneID: zone)
            let recap = SessionShareDraft(session: game, journal: owner).recap(for: share)
            let received = ReceivedSession(id: share.recordName, zone: zone, recap: recap)
            SessionSharingAppDelegate.inbox.invitation = .fixture(received)
            return sharing
        }
        if let fixture = environment["TABLETOP_LEDGER_TEST_INVITED_GROUP"],
           let bytes = Data(base64Encoded: fixture),
           let owner = try? JSONDecoder().decode(JournalData.self, from: bytes), let game = owner.sessions.first {
            var recap = SharedSessionRecap(session: game, playerName: { id in
                owner.players.first { $0.id == id }?.name ?? ""
            })
            recap.proposal = .init(id: id, row: 2, recipient: "synthetic-viewer")
            let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
            let invitation = ReceivedSession(id: "synthetic-group", zone: zone, recap: recap, recipientKey: "synthetic-viewer")
            SessionSharingAppDelegate.inbox.invitation = .fixture(invitation)
            return sharing
        }
        let date = Calendar.current.date(byAdding: .day, value: -1, to: historyReferenceDate ?? .now)!
        let linkFixture = environment["TABLETOP_LEDGER_TEST_PLAYER_LINKS"] == "1"
        let names = linkFixture ? ["Marin", "Finch", "Marin", "Rowan"] : ["Briar Lake", "Finch Moss"]
        let scores = ["58", "42", "39", "35"]
        let entries = names.indices.map { Entry(playerID: UUID(), score: scores[$0], isWinner: $0 == 0) }
        let session = GameSession(game: "Lantern Grove", date: date, entries: entries,
                                  notes: "Synthetic owner notes", photos: [SessionPhoto(data: Data([1, 2]))])
        let roster = Dictionary(uniqueKeysWithValues: zip(entries.map(\.playerID), names))
        var recap = SharedSessionRecap(session: session, playerName: { roster[$0]! })
        recap.rowIDs = entries.map { _ in UUID().uuidString }
        if environment["TABLETOP_LEDGER_TEST_PROPOSAL"] == "1" {
            recap.proposal = .init(id: id, row: 1, recipient: "synthetic-viewer")
        }
        let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
        let received = ReceivedSession(id: "synthetic-share", zone: zone, recap: recap, recipientKey: "synthetic-viewer")
        SessionSharingAppDelegate.inbox.invitation = .fixture(received)
        return sharing
    }

    // Scratch journals never use the public catalog, even while UI tests type.
    static var gameCatalog: BGDBClient? {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        let titles = environment["TABLETOP_LEDGER_TEST_CATALOG"]
        let expansions = environment["TABLETOP_LEDGER_TEST_EXPANSIONS"]
        guard titles != nil || expansions != nil else { return nil }
        return BGDBClient(report: { failure in
            precondition(expansions == "offline" && failure == .init(.transport, endpoint: .game),
                         "Invalid catalog fixture")
        }) { request in
            let url = request.url!
            let fixture: String?
            if url.path == "/v1/suggest" {
                fixture = titles
            } else {
                precondition(url.path.hasPrefix("/v1/games/"))
                if expansions == "offline" { throw URLError(.notConnectedToInternet) }
                fixture = expansions
            }
            let response = HTTPURLResponse(url: url, statusCode: fixture == nil ? 204 : 200,
                                           httpVersion: nil, headerFields: nil)!
            return (Data((fixture ?? "").utf8), response)
        }
        #else
        return nil
        #endif
    }

    static var usesSyntheticPhotoSources: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil &&
            environment["TABLETOP_LEDGER_TEST_PHOTOS"] == "1"
    }

    static func libraryPhotos() -> [UIImage] {
        [photo(number: 1, color: .systemTeal), photo(number: 2, color: .systemIndigo)]
    }

    static func cameraPhoto(number: Int) -> UIImage {
        photo(number: number, color: .systemOrange)
    }

    private static func photo(number: Int, color: UIColor) -> UIImage {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        return UIGraphicsImageRenderer(size: bounds.size).image { context in
            color.setFill()
            context.fill(bounds)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 100, weight: .bold), .foregroundColor: UIColor.white
            ]
            (String(number) as NSString).draw(at: CGPoint(x: 128, y: 56), withAttributes: attributes)
        }
    }

    static let historyReferenceDate: Date? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil,
              let value = environment["TABLETOP_LEDGER_TEST_HISTORY_DATE"] else { return nil }
        guard let seconds = TimeInterval(value), seconds.isFinite else {
            preconditionFailure("Invalid UI test History reference date")
        }
        return Date(timeIntervalSince1970: seconds)
    }()

    static var playerContacts: PlayerContacts {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil ||
                environment["XCTestConfigurationFilePath"] != nil else { return .device }

        // Scratch journals never read the simulator's Contacts store.
        let bytes = Data((environment["TABLETOP_LEDGER_TEST_CONTACTS"] ?? "[]").utf8)
        guard let names = try? JSONDecoder().decode([String].self, from: bytes) else {
            preconditionFailure("Invalid UI test Contacts fixture")
        }
        let contacts = names.enumerated().map { PlayerSearch.Contact(id: String($0.offset), name: $0.element) }
        let limited = environment["TABLETOP_LEDGER_TEST_CONTACTS_ACCESS"] == "limited"
        let access: CNAuthorizationStatus
        if #available(iOS 18.0, *), limited {
            access = .limited
        } else {
            access = limited || !contacts.isEmpty ? .authorized : .denied
        }
        return PlayerContacts(authorization: { access }, requestPermission: {}, fetchNames: { contacts },
                              fetchEmails: { limited ? limitedEmails : [] })
    }

    nonisolated private static var limitedEmails: [ContactEmail] {
        let first = CNMutableContact()
        first.givenName = "Mira"
        first.familyName = "Chen"
        first.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "mira.chen@example.com"),
                                CNLabeledValue(label: CNLabelWork, value: "mchen@example.org")]
        let second = CNMutableContact()
        second.givenName = "Mira"
        second.familyName = "Patel"
        second.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "mira.patel@example.net")]
        return [first, second].flatMap(PlayerContacts.emails(from:))
    }
    #endif

    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        let journal = environment["TABLETOP_LEDGER_TEST_JOURNAL"]

        #if targetEnvironment(simulator)
        if journal == "temporary",
           let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)) {
            let url = URL.temporaryDirectory.appending(path: "ledger-ui-test-\(id.uuidString).json")
            return openScratchJournal(at: url, id: id, environment: environment)
        }

        if let journal, let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] {
            guard let id = UUID(uuidString: fixtureID),
                  let bytes = Data(base64Encoded: journal) else {
                preconditionFailure("Invalid UI test journal fixture")
            }

            return openFixture(bytes, at: fixtureURL(id), verifyOnly: environment["TABLETOP_LEDGER_VERIFY_JOURNAL"] == "1") {
                try analytics(for: id, environment: environment)
            }
        }

        if let run = environment["LEDGER_UI_TEST_RUN"].flatMap(UUID.init(uuidString:)) {
            let url = URL.temporaryDirectory.appending(path: "ledger-ui-\(run.uuidString).json")
            return JournalStore(url: url)
        }

        if journal == nil, environment["XCTestConfigurationFilePath"] != nil {
            let url = URL.temporaryDirectory.appending(path: "ledger-hosted-\(UUID()).json")
            return JournalStore(url: url)
        }
        #endif

        guard let journal else { return nil }

        // A journal UUID lets persistence tests reopen the same scratch file.
        let journalID = UUID(uuidString: journal)
        let id = journalID ?? UUID()
        let url = URL.temporaryDirectory.appending(path: "test-journal-\(id.uuidString).json")
        #if targetEnvironment(simulator)
        if let journalID {
            return openScratchJournal(at: url, id: journalID, environment: environment)
        }
        if journal != "empty", journal != "temporary" {
            return openFixture(Data(journal.utf8), at: url, verifyOnly: false)
        }
        #endif
        return JournalStore(url: url)
    }

    #if targetEnvironment(simulator)
    private static func openScratchJournal(at url: URL, id: UUID, environment: [String: String]) -> JournalStore {
        do {
            if let seed = environment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"],
               !FileManager.default.fileExists(atPath: url.path) {
                try Data(seed.utf8).write(to: url, options: .atomic)
            }
            return JournalStore(url: url, analytics: try analytics(for: id, environment: environment))
        } catch {
            preconditionFailure("Could not prepare the UI test journal or its analytics")
        }
    }

    private static func openFixture(_ bytes: Data, at url: URL, verifyOnly: Bool,
                                    analytics: () throws -> ProductAnalytics = { .disabled }) -> JournalStore {
        do {
            if verifyOnly {
                let saved = try Data(contentsOf: url)
                precondition(saved == bytes, "The UI test journal bytes changed")
            } else {
                try bytes.write(to: url, options: .atomic)
            }
            let store = JournalStore(url: url, analytics: try analytics())
            precondition(store.error == nil, "The UI test journal could not be decoded")
            return store
        } catch {
            preconditionFailure("Could not open the UI test journal at its scratch URL")
        }
    }

    private final class ConsentTestSink: AnalyticsSink {
        func capture(_ event: ProductEvent) {}
        func captureWriteFailure(_ operation: JournalWriteOperation) {}
        func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {}
        func captureCatalogFailure(_ failure: CatalogFailure) {}
        func stopAndDiscard() {}
    }

    private struct CapturedEvent: Codable {
        struct Properties: Codable {
            let source: String?
            let gameNameSource: String?
            let searchOutcome: String?
            let outcome: String?
            let stage: String?
            let kind: String?
            let action: String?
            let entryPoint: String?
        }
        let event: String
        let properties: Properties
    }

    private static func analytics(for id: UUID, environment: [String: String]) throws -> ProductAnalytics {
        switch environment["TABLETOP_LEDGER_TEST_ANALYTICS"] {
        case "consent":
            guard let defaults = UserDefaults(suiteName: "ledger-ui-test-consent-\(id.uuidString)") else {
                preconditionFailure("Could not open synthetic consent preferences")
            }
            if environment["TABLETOP_LEDGER_TEST_LEGACY_OPT_IN"] == "1" {
                defaults.set(true, forKey: ProductAnalytics.preferenceKey)
            }
            return ProductAnalytics(consent: AnalyticsConsent(defaults: defaults) { ConsentTestSink() })
        case "record":
            let url = URL.temporaryDirectory.appending(path: "ui-test-analytics-\(id.uuidString).json")
            if let expected = environment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] {
                let captured = try JSONDecoder().decode([CapturedEvent].self, from: Data(contentsOf: url))
                let events = captured.map { event in
                    [event.event, event.properties.source, event.properties.gameNameSource, event.properties.searchOutcome,
                     event.properties.outcome, event.properties.stage, event.properties.kind, event.properties.action,
                     event.properties.entryPoint]
                        .compactMap { $0 }.joined(separator: "/")
                }
                precondition(events == expected.split(separator: ",").map(String.init), "Unexpected synthetic analytics events")
                try FileManager.default.removeItem(at: url)
                return .disabled
            }

            var captured: [CapturedEvent] = []
            try JSONEncoder().encode(captured).write(to: url, options: .atomic)
            return ProductAnalytics { event in
                let value = event.sdkCapture
                captured.append(CapturedEvent(event: value.name, properties: .init(
                    source: value.properties["source"] as? String,
                    gameNameSource: value.properties["game_name_source"] as? String,
                    searchOutcome: value.properties["catalog_search_outcome"] as? String,
                    outcome: value.properties["outcome"] as? String,
                    stage: value.properties["stage"] as? String,
                    kind: value.properties["kind"] as? String,
                    action: value.properties["action"] as? String,
                    entryPoint: value.properties["entry_point"] as? String
                )))
                do {
                    try JSONEncoder().encode(captured).write(to: url, options: .atomic)
                } catch {
                    preconditionFailure("Could not record the synthetic analytics event")
                }
            }
        default:
            return .disabled
        }
    }
    #endif
}
#endif
