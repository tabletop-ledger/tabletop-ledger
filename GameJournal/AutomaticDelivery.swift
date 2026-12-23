import CloudKit
import Foundation

/// Pinned at the editor button. Refresh and retry may remove a target, never
/// add one or substitute a different account, connection, row or consent.
struct AutomaticTarget: Identifiable, Equatable, Codable {
    let sessionID: UUID
    let playerID: UUID
    let entryID: UUID
    let connection: UUID
    let feed: AutomaticFeed
    let account: String
    var id: UUID { playerID }

    init?(session: GameSession, link: OwnerConnection, status: AutomaticStatus?, account: String) {
        guard status == .enabled, session.id != link.sessionID,
              let row = link.invitation(in: session), let feed = link.feed else { return nil }
        self.sessionID = session.id
        self.playerID = row.playerID
        self.entryID = row.entryID
        self.connection = row.requestID
        self.feed = feed
        self.account = account
    }
}

extension OwnerConnection {
    var feed: AutomaticFeed? {
        guard let grant = currentGrant, let offer = grant.offer, let recipient = nomination.recipient else { return nil }
        return AutomaticFeed(nonce: offer.id, proposalID: nomination.id, participant: recipient,
                             connection: grant.connection)
    }
}

/// One permanent owner-only stamp per session and recipient. Even after a
/// revocation a delayed retry cannot recreate the child or grant it elsewhere.
struct AutomaticDelivery: Identifiable, Codable, Equatable {
    let id: String
    let target: AutomaticTarget
    let shareName: String
    let guest: String
    let participant: String
    let proposal: UUID
    var revoked = false

    static func key(account: String, sessionID: UUID, guest: String) -> String {
        "delivery-" + CloudKitSessionSharing.opaqueKey([account, sessionID.uuidString, guest])
    }

    func child(in zone: CKRecordZone.ID) -> CKRecord.ID {
        .init(recordName: "automatic-" + CloudKitSessionSharing.opaqueKey([id, shareName]), zoneID: zone)
    }

    @MainActor func draft(_ session: GameSession, journal: JournalStore, day: Date? = nil) -> SessionShareDraft? {
        guard !revoked, session.id == target.sessionID,
              journal.data.players.contains(where: { $0.id == target.playerID && !$0.isMe }),
              session.entries.filter({ $0.playerID == target.playerID }).count == 1,
              session.entries.contains(where: { $0.id == target.entryID && $0.playerID == target.playerID }) else { return nil }
        let nomination = SessionShareDraft.Nomination(id: proposal, entryID: target.entryID, playerID: target.playerID,
                                                     recipient: participant)
        return SessionShareDraft(session: session, journal: journal, keepingDay: day, nomination: nomination)
    }
}

private struct DeliveryStamp: Codable {
    var delivery: AutomaticDelivery
    var source: SessionShareDraft.Source
}

extension CloudKitSessionSharing {
    func automaticAccount(_ account: CKRecord.ID) -> String { Self.opaqueKey([containerID, account.recordName]) }

    private func readStamp(_ record: CKRecord, account: CKRecord.ID) throws -> DeliveryStamp {
        try validateOwner(of: record, account: account)
        guard record.recordType == Self.sourceType, record.parent == nil, record.share == nil,
              let bytes = record[Self.sourceField] as? Data else { throw JournalCloudError.invalidRecord }
        let stamp = try JSONDecoder().decode(DeliveryStamp.self, from: bytes)
        let delivery = stamp.delivery
        guard delivery.target.account == automaticAccount(account), delivery.id == record.recordID.recordName,
              delivery.id == AutomaticDelivery.key(account: delivery.target.account,
                                                    sessionID: delivery.target.sessionID, guest: delivery.guest) else {
            throw JournalCloudError.invalidRecord
        }
        return stamp
    }

    private func feedShare(_ marker: CKRecord, feed: AutomaticFeed, name: String, guest: String,
                           account: CKRecord.ID) async throws -> (CKShare, CKShare.Participant) {
        try validateOwner(of: marker, account: account)
        guard marker.recordID == feed.root(in: ownerZone(account)), marker.recordType == Self.markerType,
              marker.parent == nil, let id = marker.share?.recordID, id.recordName == name,
              id.zoneID == marker.recordID.zoneID else { throw JournalCloudError.invalidRecord }
        let share = try Self.privateShare(await container.privateCloudDatabase.record(for: id))
        let audience = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
        guard audience.count == 1, let person = audience.first, person.role == .privateUser,
              person.permission == .readOnly, !person.participantID.isEmpty,
              person.userIdentity.userRecordID?.recordName == guest, guest != account.recordName else {
            throw JournalCloudError.invalidRecord
        }
        return (share, person)
    }

    private func permission(for link: OwnerConnection, marker: CKRecord, account: CKRecord.ID) async throws
        -> (status: AutomaticStatus, share: CKShare, participant: String) {
        guard let feed = link.feed, let name = link.currentGrant?.shareName else { throw JournalCloudError.conflict }
        let guest = link.recipient.recordName
        let (share, person) = try await feedShare(marker, feed: feed, name: name, guest: guest, account: account)
        let scope = try feed.scope(container: containerID, owner: account.recordName, guest: guest)
        let reply = try await guestIntent(scope)
        guard share.url == link.currentGrant?.offer?.url,
              let state = AutomaticStatus.resolve(offer: feed.nonce, acceptance: person.acceptanceStatus, reply: reply)
        else { throw JournalCloudError.invalidRecord }
        return (state, share, Self.recipientKey(shareID: share.recordID, participantID: person.participantID))
    }

    private func encodeChild(_ draft: SessionShareDraft, into child: CKRecord, delivery: AutomaticDelivery) throws {
        let zone = child.recordID.zoneID
        let recap = draft.recap(for: child.recordID)
        guard child.recordID == delivery.child(in: zone), child.recordType == Self.recapType,
              child.parent?.recordID == delivery.target.feed.root(in: zone),
              recap.isAutomaticPayload(for: delivery.participant), recap.proposal?.id == delivery.proposal else {
            throw JournalCloudError.invalidRecord
        }
        child[Self.recapField] = try JSONEncoder().encode(recap)
    }

    func sendAutomatic(_ target: AutomaticTarget, link: OwnerConnection, groupSource: CKRecord.ID?,
                       journal: JournalStore, account: CKRecord.ID) async throws -> AutomaticDelivery {
        try await requireAccount(account)
        let zone = ownerZone(account)
        let database = container.privateCloudDatabase
        guard target.account == automaticAccount(account),
              let session = journal.data.sessions.first(where: { $0.id == target.sessionID }) else {
            throw JournalCloudError.accountChanged
        }
        let key = AutomaticDelivery.key(account: target.account, sessionID: session.id, guest: link.recipient.recordName)
        let stampID = CKRecord.ID(recordName: key, zoneID: zone)
        if let previous = try await recordIfPresent(stampID, in: database) {
            let saved = try readStamp(previous, account: account).delivery
            guard saved.target == target, !saved.revoked,
                  try await recordIfPresent(saved.child(in: zone), in: database) != nil else {
                throw JournalCloudError.conflict
            }
            return saved
        }

        let verified = try await verifiedConnection(link, groupSource: groupSource, in: journal, account: account)
        let marker = try await database.record(for: target.feed.root(in: zone))
        let grant = try await permission(for: link, marker: marker, account: account)
        guard AutomaticTarget(session: session, link: link, status: grant.status, account: target.account) == target else {
            throw JournalCloudError.conflict
        }

        let delivery = AutomaticDelivery(id: key, target: target, shareName: grant.share.recordID.recordName,
                                         guest: link.recipient.recordName, participant: grant.participant, proposal: UUID())
        guard let draft = delivery.draft(session, journal: journal) else { throw JournalCloudError.conflict }
        let stamp = CKRecord(recordType: Self.sourceType, recordID: stampID)
        stamp[Self.sourceField] = try JSONEncoder().encode(DeliveryStamp(delivery: delivery, source: draft.source))
        let child = CKRecord(recordType: Self.recapType, recordID: delivery.child(in: zone))
        child.setParent(marker)
        try encodeChild(draft, into: child, delivery: delivery)
        try await requireAccount(account)
        guard journal.error == nil, journal.data.sessions.contains(session),
              journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else {
            throw JournalCloudError.conflict
        }
        // Include change tags for the live roster and both consent paths in
        // the atomic write. A concurrent owner cancellation must win.
        var saving = [verified.source, verified.invitation, grant.share, child, stamp]
        if let markerShare = verified.markerShare { saving.append(markerShare) }
        _ = try await modify(saving, in: database)
        return delivery
    }

    func revokeAutomatic(_ delivery: AutomaticDelivery, account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let zone = ownerZone(account)
        let database = container.privateCloudDatabase
        let record = try await database.record(for: .init(recordName: delivery.id, zoneID: zone))
        var stamp = try readStamp(record, account: account)
        guard stamp.delivery == delivery else { throw JournalCloudError.conflict }
        stamp.delivery.revoked = true
        record[Self.sourceField] = try JSONEncoder().encode(stamp)
        try await requireAccount(account)
        _ = try await modify([record], deleting: [delivery.child(in: zone)], in: database)
    }

    func reconcileAutomatic(_ owned: inout OwnerInvitations, records: [String: CKRecord],
                            journal: JournalStore, account: CKRecord.ID) async throws {
        guard journal.error == nil,
              journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else { return }
        for link in OwnerConnection.confirmed(owned.connections).values {
            guard let feed = link.feed, let marker = records[feed.recordName] else { continue }
            do {
                owned.automatic[link.requestID] = try await permission(for: link, marker: marker, account: account).status
            } catch {
                if SessionInbox.accountLost(error) || Task.isCancelled { throw error }
                // Missing or ambiguous permissions cannot opt a player in.
            }
        }
        for record in records.values where record.recordID.recordName.hasPrefix("delivery-") {
            var stamp = try readStamp(record, account: account)
            let delivery = stamp.delivery
            let target = delivery.target
            guard !delivery.revoked, let child = records[delivery.child(in: ownerZone(account)).recordName],
                  child.parent?.recordID == target.feed.root(in: ownerZone(account)) else { continue }
            try validateOwner(of: child, account: account)
            if journal.version(for: .session(target.sessionID))?.deleted == true {
                try await revokeAutomatic(delivery, account: account)
                continue
            }
            guard let session = journal.data.sessions.first(where: { $0.id == target.sessionID }) else { continue }
            let day = stamp.source.date == session.date ? (try? Self.decodeChild(child, for: delivery.participant))?.day : nil
            guard let draft = delivery.draft(session, journal: journal, day: day) else {
                if SessionShareDraft(session: session, journal: journal).source.canReplace(stamp.source) {
                    try await revokeAutomatic(delivery, account: account)
                }
                continue
            }
            owned.deliveries.append(delivery)
            guard draft.source.isNewer(than: stamp.source), let marker = records[target.feed.recordName] else { continue }
            // Corrections only update existing children, even after opting out.
            let share: CKShare
            let person: CKShare.Participant
            do {
                (share, person) = try await feedShare(marker, feed: target.feed, name: delivery.shareName,
                                                      guest: delivery.guest, account: account)
            } catch {
                if SessionInbox.accountLost(error) || Task.isCancelled { throw error }
                continue
            }
            guard person.acceptanceStatus == .accepted,
                  Self.recipientKey(shareID: share.recordID, participantID: person.participantID) == delivery.participant
            else { continue }
            try encodeChild(draft, into: child, delivery: delivery)
            stamp.source = draft.source
            record[Self.sourceField] = try JSONEncoder().encode(stamp)
            try await requireAccount(account)
            guard journal.error == nil, journal.data.sessions.contains(session),
                  journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else {
                throw JournalCloudError.conflict
            }
            _ = try await modify([share, child, record], in: container.privateCloudDatabase)
        }
        try await requireAccount(account)
    }
}

extension SharedSessionRecap {
    func isAutomaticPayload(for recipient: String) -> Bool {
        guard let proposal, !recipient.isEmpty, proposal.recipient == recipient,
              players.indices.contains(proposal.row), let rowIDs, rowIDs.count == players.count,
              Set(rowIDs).count == players.count, !rowIDs.contains(""),
              photoIDs == nil, matches == nil, connectionOffer == nil, automaticOffer == nil,
              connectionReceipt == nil else { return false }
        return true
    }
}

extension CloudKitSessionSharing {
    static func decodeChild(_ record: CKRecord, for recipient: String) throws -> SharedSessionRecap {
        guard record.recordType == recapType, record.recordID.recordName.hasPrefix("automatic-"),
              record.parent?.recordID.zoneID == record.recordID.zoneID,
              record.allKeys() == [recapField], let bytes = record[recapField] as? Data else {
            throw JournalCloudError.invalidRecord
        }
        let recap = try JSONDecoder().decode(SharedSessionRecap.self, from: bytes)
        guard recap.isAutomaticPayload(for: recipient) else { throw JournalCloudError.invalidRecord }
        return recap
    }

    private func readFeed(_ marker: CKRecord, children: [CKRecord], account: CKRecord.ID) async throws -> [ReceivedSession] {
        let zone = marker.recordID.zoneID
        guard let feed = AutomaticFeed(recordName: marker.recordID.recordName), marker.parent == nil,
              marker.recordType == Self.markerType, let id = marker.share?.recordID, id.zoneID == zone,
              zone.zoneName == Self.zonePrefix + Self.opaqueKey([containerID, zone.ownerName]) else {
            throw JournalCloudError.invalidRecord
        }
        let share = try Self.privateShare(await container.sharedCloudDatabase.record(for: id))
        guard let viewer = share.currentUserParticipant, viewer.role == .privateUser,
              viewer.permission == .readOnly, viewer.acceptanceStatus == .accepted, !viewer.participantID.isEmpty,
              viewer.userIdentity.userRecordID.map({ $0 == account || $0.recordName == CKCurrentUserDefaultName }) ?? true,
              share.participants.filter({ $0.role != .owner && $0.acceptanceStatus != .removed }).count == 1 else {
            throw JournalCloudError.invalidRecord
        }
        let scope = try feed.scope(container: containerID, owner: zone.ownerName, guest: account.recordName)
        guard try await guestIntent(scope).request == feed.nonce else { throw JournalCloudError.invalidRecord }
        let participant = Self.recipientKey(shareID: id, participantID: viewer.participantID)
        return children.compactMap { child in
            guard child.parent?.recordID == marker.recordID, child.recordID.zoneID == zone,
                  let recap = try? Self.decodeChild(child, for: participant) else { return nil }
            let key = Self.opaqueKey([containerID, account.recordName, zone.ownerName, zone.zoneName,
                                      id.recordName, child.recordID.recordName])
            var item = ReceivedSession(id: key, zone: zone, recap: recap, recipientKey: participant, rootID: child.recordID)
            item.feed = feed
            item.shareID = id
            item.senderName = Self.displayName(share.owner.userIdentity)
            return item
        }
    }

    static func cachedFeed(_ previous: [ReceivedSession], marker: CKRecord.ID, share: CKRecord.ID,
                           children: Set<CKRecord.ID>, after error: Error) -> [ReceivedSession] {
        guard error is CKError, !SessionInbox.accessEnded(error), !SessionInbox.accountLost(error) else { return [] }
        return previous.filter { item in
            guard let child = item.rootID else { return false }
            return item.zone == marker.zoneID && item.feed?.root(in: item.zone) == marker &&
                item.shareID == share && children.contains(child)
        }
    }

    func automaticRecaps(in records: [String: CKRecord], account: CKRecord.ID,
                         previous: [ReceivedSession]) async throws -> (items: [ReceivedSession], complete: Bool) {
        var complete = true
        let children = records.values.filter { $0.recordID.recordName.hasPrefix("automatic-") && $0.parent != nil }
        var result: [ReceivedSession] = []
        for (parent, items) in Dictionary(grouping: children, by: { $0.parent?.recordID.recordName }) {
            guard let parent, let marker = records[parent] else { continue }
            do { result += try await readFeed(marker, children: items, account: account) }
            catch {
                if SessionInbox.accountLost(error) || Task.isCancelled { throw error }
                guard !SessionInbox.accessEnded(error), let share = marker.share?.recordID else { continue }
                complete = false
                // Only retain children still present in this exact hierarchy.
                let ids = items.filter { $0.parent?.recordID == marker.recordID }.map(\.recordID)
                result += Self.cachedFeed(previous, marker: marker.recordID, share: share,
                                          children: Set(ids), after: error)
            }
        }
        return (result, complete)
    }

    func verifyAutomaticRecap(_ item: ReceivedSession, account: CKRecord.ID) async throws -> ReceivedSession {
        try await requireAccount(account)
        guard let feed = item.feed, let id = item.rootID, id.zoneID == item.zone else {
            throw JournalCloudError.invalidRecord
        }
        let database = container.sharedCloudDatabase
        let marker = try await database.record(for: feed.root(in: item.zone))
        let child = try await database.record(for: id)
        guard let current = try await readFeed(marker, children: [child], account: account).first,
              item.id == current.id, item.shareID == current.shareID else { throw JournalCloudError.invalidRecord }
        try await requireAccount(account)
        return current
    }
}
