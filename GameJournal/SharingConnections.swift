import CloudKit
import Foundation

/// Stored only beside the saved entry and player IDs in the private source.
/// The account digest binds this particular invitation to both iCloud users.
struct ConnectionBinding: Codable, Equatable {
    let offer: SharedSessionRecap.ConnectionOffer
    let shareName: String
    let accounts: String
}

struct OwnerConnection: Identifiable, Equatable {
    enum State { case available, pending, requested, connected }

    let sessionID: UUID
    var nomination: SessionShareDraft.Nomination
    let recipient: CKRecord.ID
    var state: State
    var context: ConnectionContext?
    var guestName: String?
    var guestRequest: UUID?
    var declined = false
    var guestID: UUID? // nil for an original Apple-managed invitation

    var id: UUID { nomination.id }
    var playerID: UUID { nomination.playerID }
    var requestID: UUID { nomination.connection?.offer.id ?? guestRequest ?? nomination.id }

    func suggestionKey(container: String, sender: CKRecord.ID) -> String {
        "suggestion-" + CloudKitSessionSharing.opaqueKey([container, sender.recordName, playerID.uuidString, recipient.recordName])
    }

    static func candidates(_ links: [OwnerConnection]) -> [OwnerConnection] {
        let active = links.filter { $0.state != .available }
        let players = Set(active.map(\.playerID))
        let recipients = Set(active.map(\.recipient))
        return links.filter {
            $0.state == .available && !players.contains($0.playerID) && !recipients.contains($0.recipient)
        }
    }

    static func confirmed(_ links: [OwnerConnection]) -> [UUID: OwnerConnection] {
        let active = links.filter { $0.state != .available }
        let byRecipient = Dictionary(grouping: active, by: \.recipient)
        return Dictionary(grouping: active, by: \.playerID).compactMapValues { matches in
            guard matches.count == 1, let link = matches.first, link.state == .connected,
                  byRecipient[link.recipient]?.count == 1 else { return nil }
            return link
        }
    }

    // Pin the selected connection to the current session’s row. The connection's
    // original nomination and participant binding belong to a different share.
    struct Invitation: Hashable {
        let requestID: UUID
        let playerID: UUID
        let entryID: UUID
    }

    func invitation(in session: GameSession) -> Invitation? {
        guard state == .connected else { return nil }
        let matches = session.entries.filter { $0.playerID == playerID }
        guard matches.count == 1, let entry = matches.first,
              session.entries.filter({ $0.id == entry.id }).count == 1 else { return nil }
        return Invitation(requestID: requestID, playerID: playerID, entryID: entry.id)
    }

    func matches(_ session: GameSession) -> Bool {
        session.id == sessionID && session.entries.contains {
            $0.id == nomination.entryID && $0.playerID == playerID
        }
    }
}

struct GuestConnection: Identifiable, Equatable {
    let id: String // Account-scoped received session
    let root: CKRecord.ID
    let share: CKRecord.ID
    let offer: SharedSessionRecap.ConnectionOffer
    let proposal: SharedSessionRecap.Proposal
    let player: SharedSessionRecap.PlayerScore
    let game: String
    let day: Date
    var accepted: Bool
    var ownerName: String?

    func matches(_ session: ReceivedSession) -> Bool {
        let recap = session.recap
        return id == session.id && root == session.rootID && root.zoneID == session.zone &&
            share.zoneID == session.zone && !proposal.recipient.isEmpty &&
            proposal == recap.proposal && offer == recap.connectionOffer &&
            recap.players.indices.contains(proposal.row) && recap.players[proposal.row] == player &&
            game == recap.game && day == recap.day
    }
}

extension SharedSessionRecap.ConnectionOffer {
    func markerID(proposal: UUID, zone: CKRecordZone.ID) -> CKRecord.ID {
        Self.markerID(id, proposal: proposal, zone: zone)
    }

    static func markerID(_ token: UUID, proposal: UUID, zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "connection-\(proposal.uuidString)-\(token.uuidString)", zoneID: zone)
    }
}

/// A recap is read-only. Ask creates a second, empty read-only hierarchy for
/// exactly its nominated participant. Only Connect accepts that invitation.
/// Leaving this share cannot revoke the recap, affect photos, or count a play.
extension CloudKitSessionSharing {
    static let markerType = "LedgerSharingConnection"

    // Only a marker referenced by this private nomination is eligible for
    // cleanup. Never follow an arbitrary shared reference for deletion.
    static func connectionMarker(_ nomination: SessionShareDraft.Nomination?, zone: CKRecordZone.ID,
                                 records: [String: CKRecord]) -> CKRecord? {
        guard let nomination, let binding = nomination.connection else { return nil }
        let id = binding.offer.markerID(proposal: nomination.id, zone: zone)
        guard let record = records[id.recordName], record.recordID == id,
              record.recordType == markerType, record.parent == nil,
              record.share == nil || record.share?.recordID.recordName == binding.shareName else { return nil }
        return record
    }

    static func connectionState(binding: ConnectionBinding?, account: CKRecord.ID, guest: CKRecord.ID,
                                participant: CKRecord.ID?, status: CKShare.ParticipantAcceptanceStatus) -> OwnerConnection.State? {
        guard guest != account, !guest.recordName.isEmpty, guest.recordName != CKCurrentUserDefaultName else { return nil }
        guard let binding else { return .available }
        guard guest == participant,
              binding.accounts == opaqueKey([account.recordName, guest.recordName, binding.offer.id.uuidString]) else {
            return nil
        }
        switch status {
        case .accepted: return .connected
        case .pending: return .pending
        default: return nil
        }
    }

    /// Resolve the consent hierarchy separately from the recap. A participant
    /// leaving it ends only this request, without removing the suggestion.
    func resolveConnection(_ nomination: inout SessionShareDraft.Nomination, share: CKShare,
                           recap: SharedSessionRecap, session: GameSession, journal: JournalStore,
                           records: [String: CKRecord], shares: [CKRecord.ID: Result<CKRecord, Error>],
                           account: CKRecord.ID, guestID: UUID? = nil) async throws -> OwnerConnection? {
        let marker = Self.connectionMarker(nomination, zone: share.recordID.zoneID, records: records)
        var link: CKShare?
        if let id = marker?.share?.recordID {
            guard let result = shares[id] else { return nil }
            do {
                let current = try Self.privateShare(result.get())
                link = current
                if !Self.hasInvitees(current) { nomination.connection = nil }
            } catch where Self.accessLost(error) {
                nomination.connection = nil
            } catch {
                // An unverified share is neither a new candidate nor a revocation.
                return nil
            }
        } else {
            nomination.connection = nil
        }
        guard let verified = try ownerConnection(session: session, journal: journal, share: share, recap: recap,
                                                nomination: nomination, account: account, marker: marker, link: link,
                                                guestID: guestID) else {
            return nil
        }
        return try await reconcileDecline(&nomination, verified: verified, recapShare: share.recordID, account: account,
                                          lookup: hasDecline)
    }

    // Only a verified receipt for this pending offer may retire it. Both
    // single and grouped recaps already save the two pointers and delete
    // just that guest's consent marker in one conflict-checked transaction.
    func reconcileDecline(_ nomination: inout SessionShareDraft.Nomination, verified: OwnerConnection,
                          recapShare: CKRecord.ID, account: CKRecord.ID,
                          lookup: (ConnectionDecline) async throws -> Bool) async throws -> OwnerConnection? {
        guard verified.nomination == nomination else { throw JournalCloudError.conflict }
        guard verified.state == .pending, let binding = nomination.connection else { return verified }
        let decline = ConnectionDecline(container: containerID, owner: account.recordName, recipient: verified.recipient,
                                        recapShare: recapShare.recordName, proposal: nomination.id, offer: binding.offer.id)
        do {
            guard try await lookup(decline) else { return verified }
        } catch {
            if SessionInbox.accountLost(error) || Task.isCancelled { throw error }
            // A failed lookup isn't a decline. Keep the verified pending
            // state reserved until the next refresh.
            return verified
        }
        nomination.connection = nil
        return nil
    }

    private func ownerConnection(session: GameSession, journal: JournalStore, share: CKShare, recap: SharedSessionRecap,
                                 nomination: SessionShareDraft.Nomination, account: CKRecord.ID,
                                 marker: CKRecord?, link: CKShare?, guestID: UUID?) throws -> OwnerConnection? {
        // Check the published row and context, including the stable entry ID.
        // Don't present a local edit as the recap that the guest accepted.
        let draft = SessionShareDraft(session: session, journal: journal, keepingDay: recap.day, nomination: nomination)
        var published = recap
        published.photoIDs = nil
        published.matches = nil
        guard journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]),
              journal.data.players.contains(where: { $0.id == nomination.playerID && !$0.isMe }),
              published == (published.rowIDs == nil ? draft.recap : draft.recap(for: share.recordID)).updating(recap),
              let proposal = recap.proposal, proposal.id == nomination.id,
              proposal.recipient == nomination.recipient, recap.players.indices.contains(proposal.row),
              recap.connectionOffer == nomination.connection?.offer,
              share.recordID.zoneID == ownerZone(account),
              let participant = share.participants.first(where: {
                  $0.role == .privateUser && $0.permission == .readOnly && $0.acceptanceStatus == .accepted &&
                  !$0.participantID.isEmpty &&
                  Self.recipientKey(shareID: share.recordID, participantID: $0.participantID) == proposal.recipient
              }), let guest = participant.userIdentity.userRecordID else { return nil }

        var response: CKShare.Participant?
        if let binding = nomination.connection {
            let id = binding.offer.markerID(proposal: nomination.id, zone: share.recordID.zoneID)
            guard let marker, marker.recordID == id, marker.recordType == Self.markerType, marker.parent == nil,
                  let link, marker.share?.recordID == link.recordID, link.recordID.recordName == binding.shareName,
                  link.recordID != share.recordID, link.recordID.zoneID == id.zoneID,
                  link.url == binding.offer.url else { return nil }
            try validateOwner(of: marker, account: account)
            let guests = link.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            guard guests.count == 1, guests[0].role == .privateUser, guests[0].permission == .readOnly else { return nil }
            response = guests[0]
        }
        guard let state = Self.connectionState(binding: nomination.connection, account: account, guest: guest,
                                               participant: response?.userIdentity.userRecordID,
                                               status: response?.acceptanceStatus ?? .unknown) else { return nil }
        return OwnerConnection(sessionID: session.id, nomination: nomination, recipient: guest, state: state,
                               context: ConnectionContext(recap), guestName: Self.displayName(participant.userIdentity),
                               guestID: guestID)
    }

    struct VerifiedConnection {
        let session: GameSession
        let guest: InvitationGroup.Guest?
        let root: CKRecord
        let source: CKRecord
        let stamp: SessionShareDraft.Source
        let recap: SharedSessionRecap
        let invitation: CKShare
        let markerShare: CKShare?
    }

    // Both consent changes and new deliveries require a fresh verification of
    // the exact connection, original private source and accepted participant.
    func verifiedConnection(_ expected: OwnerConnection, groupSource: CKRecord.ID?,
                            in journal: JournalStore, account: CKRecord.ID) async throws -> VerifiedConnection {
        try await requireAccount(account)
        let database = container.privateCloudDatabase
        let canonical = rootID(expected.sessionID, account: account)
        let originalSource = sourceID(for: canonical)
        guard (expected.guestID != nil) == (groupSource != nil),
              groupSource == nil || groupSource == originalSource || groupSource == additionalSourceID(for: canonical) else {
            throw JournalCloudError.conflict
        }
        let sourceRecord = try await database.record(for: groupSource ?? originalSource)
        try validateOwner(of: sourceRecord, account: account)
        let stamp = try source(from: sourceRecord)
        let guest = stamp.group?.guests.first { $0.id == expected.guestID }
        let id: CKRecord.ID
        if expected.guestID != nil {
            guard let guest, guest.boundNomination == expected.nomination else {
                throw JournalCloudError.conflict
            }
            id = Self.guestRoot(guest, canonical: canonical)
        } else {
            guard stamp.group == nil, stamp.nomination == expected.nomination else { throw JournalCloudError.conflict }
            id = canonical
        }
        let root = try await database.record(for: id)
        try validateOwner(of: root, account: account)
        let recap = try Self.recap(from: root)
        let nomination = expected.nomination
        guard let originalID = root.share?.recordID,
              guest == nil || guest?.binding?.shareName == originalID.recordName,
              let session = journal.data.sessions.first(where: { $0.id == expected.sessionID }),
              stamp.date == session.date, expected.matches(session) else {
            throw JournalCloudError.conflict
        }
        let original = try Self.privateShare(await database.record(for: originalID))
        if let guest, Self.authorizedParticipant(guest, share: original) == nil {
            throw JournalCloudError.conflict
        }
        var marker: CKRecord?
        var link: CKShare?
        if let binding = nomination.connection {
            let markerID = binding.offer.markerID(proposal: nomination.id, zone: id.zoneID)
            marker = try await database.record(for: markerID)
            if let shareID = marker?.share?.recordID {
                link = try Self.privateShare(await database.record(for: shareID))
            }
        }
        let scope = try expected.scope(container: containerID, account: account)
        let intent = try await guestIntent(scope)
        guard let verified = try ownerConnection(session: session, journal: journal, share: original, recap: recap,
                                                 nomination: nomination, account: account, marker: marker, link: link,
                                                 guestID: guest?.id),
              verified.resolving(intent, in: scope) == expected else { throw JournalCloudError.conflict }
        return VerifiedConnection(session: session, guest: guest, root: root, source: sourceRecord,
                                  stamp: stamp, recap: recap, invitation: original, markerShare: link)
    }

    @discardableResult
    func updateConnection(_ expected: OwnerConnection, groupSource: CKRecord.ID?,
                          in journal: JournalStore, account: CKRecord.ID,
                          action: SessionSharing.OwnerAction = .manage, recordSuggestion: Bool = false,
                          approve: Bool? = nil, settling: Bool = false, revision: CKRecord? = nil) async throws
        -> SessionShareDraft.Nomination {
        let verified = try await verifiedConnection(expected, groupSource: groupSource, in: journal, account: account)
        let database = container.privateCloudDatabase
        let session = verified.session
        let guest = verified.guest
        let root = verified.root
        let id = root.recordID
        let sourceRecord = verified.source
        var stamp = verified.stamp
        var recap = verified.recap
        var nomination = expected.nomination
        let scope = try expected.scope(container: containerID, account: account)
        guard (expected.state == .requested) == (approve != nil),
              !(settling && approve == true),
              (expected.state != .available && approve != true) || revision != nil else {
            throw JournalCloudError.conflict
        }

        var saving = [root, sourceRecord]
        if let revision { saving.append(revision) }
        if recordSuggestion {
            let key = expected.suggestionKey(container: containerID, sender: account)
            let id = CKRecord.ID(recordName: key, zoneID: ownerZone(account))
            let handled = CKRecord(recordType: Self.markerType, recordID: id)
            if action == .dismissSuggestion {
                try await requireAccount(account)
                _ = try await modify([handled], in: database)
                return nomination
            }
            // The same private marker also prevents concurrent first asks
            // from publishing two offers for different recaps of this pair.
            saving.append(handled)
        }
        guard action != .dismissSuggestion else { throw JournalCloudError.conflict }

        var deletes: [CKRecord.ID] = []
        if case .automatic(let command) = action {
            nomination.automatic = try await updatedGrant(for: expected, action: command, account: account)
        } else {
            if !settling { nomination.automatic = nil }
            if let request = expected.guestRequest {
                // An explicit answer acknowledges exactly the reviewed nonce.
                // Disconnect and crossed offers close it without accepting it.
                nomination.receipt = scope.receipt(for: request, approved: approve == true)
            }
            if let binding = nomination.connection, !settling || expected.declined {
                // Stop just the connection. Delete the marker atomically with both
                // pointers so another device cannot revive it from an older stamp.
                deletes.append(binding.offer.markerID(proposal: nomination.id, zone: id.zoneID))
                nomination.connection = nil
            } else if expected.state == .available {
                let guest = try await container.shareParticipant(forUserRecordID: expected.recipient)
                guard guest.userIdentity.userRecordID == expected.recipient else { throw JournalCloudError.invalidRecord }
                guest.permission = .readOnly
                let token = UUID()
                let markerID = SharedSessionRecap.ConnectionOffer.markerID(token, proposal: nomination.id, zone: id.zoneID)
                let marker = CKRecord(recordType: Self.markerType, recordID: markerID)
                let link = CKShare(rootRecord: marker)
                link.publicPermission = .none
                link[CKShare.SystemFieldKey.title] = "Tabletop Ledger connection"
                link.addParticipant(guest)
                try await requireAccount(account)
                let saved = try await modify([marker, link], in: database)
                guard let record = saved[link.recordID], let url = try Self.privateShare(record).url else {
                    throw JournalCloudError.invalidRecord
                }
                nomination.connection = ConnectionBinding(
                    offer: .init(id: token, url: url), shareName: link.recordID.recordName,
                    accounts: Self.opaqueKey([account.recordName, expected.recipient.recordName, token.uuidString])
                )
            }
        }
        if let guest {
            try stamp.group?.setConnection(nomination, for: guest)
        } else {
            stamp.nomination = nomination
        }
        recap.automaticOffer = nomination.automatic?.offer
        recap.connectionOffer = nomination.connection?.offer
        recap.connectionReceipt = nomination.receipt
        try Self.encode(recap, into: root)
        try encode(stamp, into: sourceRecord)
        try await requireAccount(account)
        guard journal.data.sessions.contains(session), journal.error == nil,
              journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else {
            throw JournalCloudError.conflict
        }
        _ = try await modify(saving, deleting: deletes, in: database)
        try await requireAccount(account)
        return nomination
    }

    private static func declineID(session: String, offer: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "declined-" + Self.opaqueKey([session, offer.uuidString]))
    }

    private func connectionMetadata(_ offer: SharedSessionRecap.ConnectionOffer, proposal: UUID,
                                    zone: CKRecordZone.ID) async throws -> CKShare.Metadata {
        // The URL is remote input. Never open it in a browser or follow it
        // outside CloudKit. Require the exact owner, zone and proposed row.
        guard offer.url.scheme == "https", let host = offer.url.host,
              host == "icloud.com" || host.hasSuffix(".icloud.com"),
              offer.url.user == nil, offer.url.password == nil, offer.url.port == nil else { throw JournalCloudError.invalidRecord }
        let metadata = try await container.shareMetadata(for: offer.url)
        guard metadata.containerIdentifier == containerID, metadata.share.publicPermission == .none,
              metadata.ownerIdentity.userRecordID.map({ $0.recordName == zone.ownerName }) ?? true,
              metadata.hierarchicalRootRecordID == offer.markerID(proposal: proposal, zone: zone),
              metadata.share.recordID.zoneID == zone, metadata.participantRole == .privateUser,
              metadata.participantPermission == .readOnly,
              metadata.participantStatus == .pending || metadata.participantStatus == .accepted else {
            throw JournalCloudError.invalidRecord
        }
        return metadata
    }

    func guestConnection(for session: ReceivedSession, recapShare: CKShare?,
                         account: CKRecord.ID) async throws -> GuestConnection? {
        guard let recapShare, let root = session.rootID, let offer = session.recap.connectionOffer,
              let proposal = session.recap.proposal, session.recap.players.indices.contains(proposal.row) else { return nil }
        let metadata = try await connectionMetadata(offer, proposal: proposal.id, zone: session.zone)
        guard session.shareID == recapShare.recordID, root.zoneID == session.zone,
              session.zone.ownerName != account.recordName, session.zone.ownerName != CKCurrentUserDefaultName,
              session.zone.zoneName == Self.zonePrefix + Self.opaqueKey([containerID, session.zone.ownerName]),
              metadata.share.recordID != recapShare.recordID,
              metadata.share.currentUserParticipant?.userIdentity.userRecordID.map({
                  $0 == account || $0.recordName == CKCurrentUserDefaultName
              }) ?? true else { throw JournalCloudError.invalidRecord }
        if metadata.participantStatus == .pending {
            let id = Self.declineID(session: session.id, offer: offer.id)
            if try await recordIfPresent(id, in: container.privateCloudDatabase) != nil {
                try? await sendDecline(for: session, account: account, retry: true)
                return nil
            }
            guard let scope = ConnectionScope(container: containerID, owner: session.zone.ownerName,
                                              guest: account.recordName, proposal: proposal.id, recipient: proposal.recipient),
                  try await guestIntent(scope).declinedOffer != offer.id else { return nil }
        }
        try await requireAccount(account)
        return GuestConnection(id: session.id, root: root, share: metadata.share.recordID, offer: offer,
                               proposal: proposal, player: session.recap.players[proposal.row],
                               game: session.recap.game, day: session.recap.day,
                               accepted: metadata.participantStatus == .accepted,
                               ownerName: Self.ownerName(recapShare.owner.userIdentity.nameComponents)
                                   ?? Self.ownerName(metadata.ownerIdentity.nameComponents))
    }

    static func ownerName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let name = components.formatted().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    func answerConnection(_ expected: GuestConnection, connect: Bool, account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let database = container.sharedCloudDatabase
        let root = try await database.record(for: expected.root)
        guard let share = root.share?.recordID, share != expected.share else { throw JournalCloudError.conflict }
        let current = try await fetchAccepted(expected.root, shareID: share, account: account)
        guard current.connection == expected else { throw JournalCloudError.conflict }
        if connect {
            guard !expected.accepted else { throw JournalCloudError.conflict }
            let metadata = try await connectionMetadata(expected.offer, proposal: expected.proposal.id, zone: current.zone)
            guard metadata.share.recordID == expected.share, metadata.participantStatus == .pending else {
                throw JournalCloudError.conflict
            }
            try await requireAccount(account)
            _ = try await container.accept(metadata)
        } else {
            try await requireAccount(account)
            var queueReceipt = false
            if !expected.accepted {
                guard let scope = ConnectionScope(container: containerID, owner: current.zone.ownerName,
                                                  guest: account.recordName, proposal: expected.proposal.id,
                                                  recipient: expected.proposal.recipient) else {
                    throw JournalCloudError.invalidRecord
                }
                // Use the same signal as guest requests. Only queue a separate
                // receipt if delivery is interrupted, never for a stale or invalid reply.
                do {
                    try await writeIntent(in: scope, account: account, replacing: nil) {
                        $0.declinedOffer = expected.offer.id
                    }
                } catch let error as CKError where [.networkUnavailable, .networkFailure, .serviceUnavailable,
                                                    .requestRateLimited].contains(error.code) {
                    try await requireAccount(account)
                    queueReceipt = true
                }
            }
            try await Self.declineOrDisconnect(expected, savePrivate: container.privateCloudDatabase.save,
                                               deleteShared: database.deleteRecord(withID:))
            if queueReceipt { try? await sendDecline(for: current, account: account, retry: false) }
        }
        try await requireAccount(account)
    }

    static func declineOrDisconnect(_ connection: GuestConnection,
                                    savePrivate: (CKRecord) async throws -> CKRecord,
                                    deleteShared: (CKRecord.ID) async throws -> CKRecord.ID) async throws {
        if connection.accepted {
            _ = try await deleteShared(connection.share)
        } else {
            // A pending consent share is absent from the guest's shared database.
            // Every guest device can suppress the offer using this decision.
            // Only the replying device queues the receipt for delivery.
            let id = declineID(session: connection.id, offer: connection.offer.id)
            _ = try await savePrivate(CKRecord(recordType: markerType, recordID: id))
        }
    }
}
