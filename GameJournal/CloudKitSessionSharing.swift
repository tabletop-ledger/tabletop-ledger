import CloudKit
import CryptoKit
import Foundation

struct ReceivedSession: Identifiable, Equatable {
    let id: String
    let zone: CKRecordZone.ID
    let recap: SharedSessionRecap
    let rootID: CKRecord.ID?
    var connection: GuestConnection?
    var guestRequest: GuestRequest?
    var shareID: CKRecord.ID?
    var senderName: String?
    var automaticRequest: AutomaticRequest?
    var feed: AutomaticFeed?
    let connectionProposal: SharedSessionRecap.Proposal?
    let matchRoute: PlayerMatchRoute?
    let matchApproved: Bool
    var requestChecked = false
    var pendingRequest: PlayerRequestIntent?

    var canRequest: Bool {
        matchRoute != nil && requestChecked && pendingRequest == nil &&
            recap.proposal == nil && !recap.requestRows.isEmpty
    }

    var requestDeclined: Bool {
        guard let matchRoute, requestChecked, pendingRequest == nil, recap.proposal == nil else { return false }
        return recap.matches?.answers[matchRoute.answerKey] != nil
    }

    init(id: String, zone: CKRecordZone.ID, recap: SharedSessionRecap, recipientKey: String? = nil,
         rootID: CKRecord.ID? = nil, route: PlayerMatchRoute? = nil) {
        self.id = id
        self.zone = zone
        self.rootID = rootID
        var visible = recap
        if recipientKey == nil || recipientKey != recap.proposal?.recipient {
            visible.proposal = nil
            visible.connectionOffer = nil
            visible.automaticOffer = nil
            visible.connectionReceipt = nil
        }
        // A legacy player match may add a proposal locally for participation.
        // Only the owner's published nomination can receive a connection request.
        connectionProposal = visible.proposal
        matchRoute = route?.recipient == recipientKey ? route : nil
        if let matchRoute {
            let answers = visible.matches?.answers.filter { $0.key == matchRoute.answerKey }
            visible.matches?.answers = answers ?? [:]
            matchApproved = visible.applyMatch(for: matchRoute)
        } else {
            visible.matches = nil
            matchApproved = false
        }
        self.recap = visible
    }
}

struct SessionShareDraft {
    /// Bind a row to its original participant once, before delivering an
    /// addressed link or after Apple's sheet chooses a legacy recipient.
    struct Nomination: Codable, Equatable {
        let id: UUID
        let entryID: UUID
        let playerID: UUID
        var recipient: String?
        var connection: ConnectionBinding?
        var receipt: String?
        var automatic: AutomaticGrant?

        func bound(to invitees: [String]) -> Self? {
            if let recipient { return invitees.contains(recipient) ? self : nil }
            guard invitees.count == 1 else { return nil }
            var result = self
            result.recipient = invitees[0]
            return result
        }
    }

    struct Source: Codable {
        let version: JournalVersion?
        let date: Date

        // Older stamps omitted this field. A nil value within the map is a
        // participating player with no version yet (such as the default Me).
        let playerVersions: [String: JournalVersion?]?
        var nomination: Nomination?

        var gallery: SharedGalleryGrant?
        var group: InvitationGroup?

        func canReplace(_ previous: Source) -> Bool {
            if let prior = previous.version {
                guard let version, version >= prior else { return false }
            }
            guard let previousPlayers = previous.playerVersions else { return true }
            guard let playerVersions else { return false }
            // An edit may remove players, but must not roll back a retained name.
            for (key, prior) in previousPlayers {
                guard let prior, let current = playerVersions[key] else { continue }
                guard let current, current >= prior else { return false }
            }
            return true
        }

        func isNewer(than previous: Source) -> Bool {
            let changed = version != previous.version || playerVersions != previous.playerVersions ||
                nomination != previous.nomination
            return changed && canReplace(previous)
        }
    }

    let sessionID: UUID
    let recap: SharedSessionRecap
    let source: Source
    let requestableRows: Set<Int>
    let gallery: SessionGallerySnapshot?
    private let rowSeeds: [String]

    func recap(for shareID: CKRecord.ID) -> SharedSessionRecap {
        var result = recap
        result.rowIDs = rowSeeds.map { CloudKitSessionSharing.opaqueKey([shareID.recordName, $0]) }
        return result
    }

    @MainActor init(session: GameSession, journal: JournalStore, keepingDay: Date? = nil,
                    nomination: Nomination? = nil, includePhotos: Bool = false) {
        gallery = includePhotos && !session.photos.isEmpty ? SessionGallerySnapshot(session: session, journal: journal) : nil
        sessionID = session.id
        let profileID = journal.me.id
        let players = Set(journal.data.players.filter { !$0.isMe }.map(\.id))
        // An owner’s Me ID is local to each device. Use the same canonical ID
        // as journal sync so corrections from another device retain the link.
        rowSeeds = session.entries.map { entry in
            let player = entry.playerID == profileID ? JournalRecordValue.profileID : entry.playerID
            return "\(entry.id.uuidString):\(player.uuidString)"
        }
        var playerVersions: [String: JournalVersion?] = [:]
        for entry in session.entries {
            let key: JournalRecordKey = entry.playerID == profileID ? .profile : .player(entry.playerID)
            playerVersions.updateValue(journal.version(for: key), forKey: key.name)
        }
        var recap = SharedSessionRecap(session: session, playerName: journal.name, keepingDay: keepingDay)
        var selection: Nomination?
        if let nomination, nomination.playerID != profileID,
           let row = session.entries.firstIndex(where: { $0.id == nomination.entryID && $0.playerID == nomination.playerID }) {
            selection = nomination
            if let recipient = nomination.recipient {
                recap.proposal = .init(id: nomination.id, row: row, recipient: recipient)
                recap.connectionOffer = nomination.connection?.offer
                recap.automaticOffer = nomination.automatic?.offer
                recap.connectionReceipt = nomination.receipt
            }
        }
        requestableRows = Set(session.entries.indices.filter {
            let entry = session.entries[$0]
            return players.contains(entry.playerID) && entry.id != selection?.entryID
        })
        source = Source(version: journal.version(for: .session(session.id)), date: session.date,
                        playerVersions: playerVersions, nomination: selection)
        self.recap = recap
    }
}

@MainActor protocol ParticipationStorage {
    func choices(for ids: Set<String>, account: CKRecord.ID) async throws -> [String: ParticipationChoice]
    func saveChoice(_ choice: ParticipationChoice, for id: String, replacing previous: ParticipationChoice?,
                    account: CKRecord.ID) async throws
}

@MainActor final class CloudKitSessionSharing: ParticipationStorage {
    static let title = "Tabletop Ledger session"
    static let shareType = "app.luis.GameJournal.shared-session"
    static let zonePrefix = "LedgerSessionShares-"
    static let recapType = "LedgerSharedRecap"
    static let recapField = "recap"

    private static let choiceType = "LedgerSharedParticipation"
    static let sourceType = "LedgerSharedRecapSource"
    static let sourceField = "source"
    let containerID: String
    lazy var container = CKContainer(identifier: containerID)

    init(containerID: String) { self.containerID = containerID }

    func account() async throws -> CKRecord.ID {
        try Task.checkCancellation()
        return try await container.userRecordID()
    }

    func requireAccount(_ expected: CKRecord.ID) async throws {
        guard try await account() == expected else { throw JournalCloudError.accountChanged }
        try Task.checkCancellation()
    }

    func existingShare(for sessionID: UUID, account: CKRecord.ID) async throws -> CKShare? {
        let database = container.privateCloudDatabase
        let root = try await recordIfPresent(rootID(sessionID, account: account), in: database)
        guard let root, let reference = root.share else { return nil }
        try validateOwner(of: root, account: account)
        let share = try await database.record(for: reference.recordID)
        try await requireAccount(account)
        return try Self.privateShare(share)
    }

    private func ensureZone(account: CKRecord.ID) async throws {
        let database = container.privateCloudDatabase
        let zone = ownerZone(account)
        try await requireAccount(account)
        do { _ = try await database.recordZone(for: zone) }
        catch CKError.zoneNotFound {
            try await requireAccount(account)
            _ = try await database.save(CKRecordZone(zoneID: zone))
        }
    }

    private static func photoChildren(of root: CKRecord.ID, in records: [String: CKRecord]) -> [CKRecord.ID] {
        records.values.compactMap {
            $0.recordType == SharedPhotoAsset.recordType && $0.parent?.recordID == root ? $0.recordID : nil
        }
    }

    // Change the manifest, private grant and actual shared children in the
    // same conflict-checked operation. Hiding a key alone would leave access.
    private func saveHierarchy(root: CKRecord, source: CKRecord, recap: SharedSessionRecap,
                               stamp: SessionShareDraft.Source, photos: [SessionPhoto], records: [String: CKRecord],
                               account: CKRecord.ID) async throws -> [CKRecord.ID: CKRecord] {
        let staging = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        let previous = try? self.source(from: source)
        let children = Self.photoChildren(of: root.recordID, in: records)
        var changes = try await hierarchyChanges(root: root, source: source, recap: recap, stamp: stamp,
                                                 photos: photos, children: children, staging: staging)
        if previous?.nomination?.connection != stamp.nomination?.connection,
           let marker = Self.connectionMarker(previous?.nomination, zone: root.recordID.zoneID, records: records) {
            try validateOwner(of: marker, account: account)
            changes.deleting.append(marker.recordID)
        }
        try await requireAccount(account)
        let result = try await modify(changes.saving, deleting: changes.deleting, in: container.privateCloudDatabase)
        try await requireAccount(account)
        return result
    }

    func hierarchyChanges(root: CKRecord, source: CKRecord, recap: SharedSessionRecap, stamp: SessionShareDraft.Source,
                          photos: [SessionPhoto], children: [CKRecord.ID], staging: URL) async throws
        -> (saving: [CKRecord], deleting: [CKRecord.ID]) {
        var recap = recap
        recap.photoIDs = stamp.gallery?.tokens
        try Self.encode(recap, into: root)
        try encode(stamp, into: source)
        let assets = try await photoChanges(root: root, gallery: stamp.gallery, photos: photos,
                                            children: children, staging: staging)
        return ([root, source] + assets.saving, assets.deleting)
    }

    private func photoChanges(root: CKRecord, gallery: SharedGalleryGrant?, photos: [SessionPhoto],
                              children: [CKRecord.ID], staging: URL) async throws
        -> (saving: [CKRecord], deleting: [CKRecord.ID]) {
        var saving: [CKRecord] = []
        var deleting = Set(children)
        for item in gallery?.items ?? [] {
            if deleting.remove(SharedPhotoAsset.id(item.token, root: root.recordID)) != nil { continue }
            guard let photo = photos.first(where: { $0.id == item.localID }) else { throw JournalCloudError.conflict }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            saving.append(try await SharedPhotoAsset.makeRecord(photo: photo, token: item.token,
                                                                root: root.recordID, directory: staging))
        }
        return (saving, Array(deleting))
    }

    func setPhotoSharing(for id: UUID, expected: OwnedSessionShare, photos: [SessionPhoto]?,
                         in journal: JournalStore, account: CKRecord.ID) async throws -> OwnedSessionShare {
        let database = container.privateCloudDatabase
        let records = try await records(in: ownerZone(account), database: database)
        if expected.group != nil {
            guard let session = journal.data.sessions.first(where: { $0.id == id }),
                  let result = try await updateGroup(.photos(expected, photos), session: session, journal: journal,
                                                     records: records, account: account) else {
                throw JournalCloudError.unavailable
            }
            return result
        }
        let rootID = rootID(id, account: account)
        guard let root = records[rootID.recordName], root.share?.recordID == expected.id,
              let source = records[sourceID(for: rootID).recordName],
              Self.hasInvitees(try Self.privateShare(await database.record(for: expected.id))),
              let session = journal.data.sessions.first(where: { $0.id == id }) else {
            throw JournalCloudError.unavailable
        }
        try validateOwner(of: root, account: account)
        try validateOwner(of: source, account: account)
        let recap = try Self.recap(from: root)
        var stamp = try self.source(from: source)
        guard expected.includesPhotos == (recap.photoIDs != nil) else { throw JournalCloudError.conflict }
        if let photos {
            guard !photos.isEmpty, photos == session.photos, !expected.includesPhotos else {
                throw JournalCloudError.conflict
            }
            stamp.gallery = SharedGalleryGrant(shareName: expected.id.recordName,
                                               snapshot: SessionGallerySnapshot(session: session, journal: journal))
        } else {
            stamp.gallery = nil
        }
        _ = try await saveHierarchy(root: root, source: source, recap: recap, stamp: stamp,
                                    photos: photos ?? [], records: records,
                                    account: account)
        var updated = expected
        updated.photoCount = stamp.gallery?.items.count
        return updated
    }

    struct OwnerInvitations: Equatable {
        var legacy: [UUID: OwnedSessionShare] = [:]
        var groups: [UUID: OwnedSessionShare] = [:]
        var handledSuggestions: Set<String> = []
        var automatic: [UUID: AutomaticStatus] = [:]
        var deliveries: [AutomaticDelivery] = []

        var connections: [OwnerConnection] {
            legacy.values.flatMap(\.connections) + groups.values.flatMap(\.connections)
        }

        // A session can have both an original share and an addressed group.
        // Route a reply or retirement back to the source that supplied it.
        subscript(link: OwnerConnection) -> OwnedSessionShare? {
            get { link.guestID == nil ? legacy[link.sessionID] : groups[link.sessionID] }
            set {
                if link.guestID == nil { legacy[link.sessionID] = newValue }
                else { groups[link.sessionID] = newValue }
            }
        }

        func groupSource(for link: OwnerConnection) -> CKRecord.ID? {
            link.guestID == nil ? nil : groups[link.sessionID]?.id
        }
    }

    func reconcileOwned(in journal: JournalStore, account: CKRecord.ID) async throws -> OwnerInvitations {
        let database = container.privateCloudDatabase
        guard journal.error == nil else { return OwnerInvitations() }
        let records: [String: CKRecord]
        do { records = try await self.records(in: ownerZone(account), database: database) }
        catch where Self.accessLost(error) { return OwnerInvitations() }
        let shares = try await reconcileShares(records, in: journal, account: account)
        var result = try await reconcileRequests(shares, in: journal, account: account)
        try await reconcileAutomatic(&result, records: records, journal: journal, account: account)
        return result
    }

    private func reconcileShares(_ records: [String: CKRecord], in journal: JournalStore,
                                 account: CKRecord.ID) async throws -> OwnerInvitations {
        let database = container.privateCloudDatabase
        let handled = Set(records.values.compactMap { record -> String? in
            guard record.recordType == Self.markerType, record.parent == nil, record.share == nil,
                  record.recordID.recordName.hasPrefix("suggestion-") else { return nil }
            return record.recordID.recordName
        })

        for key in journal.syncKeys {
            guard case .session(let id) = key, journal.version(for: key)?.deleted == true else { continue }
            let rootID = rootID(id, account: account)
            let sourceID = sourceID(for: rootID)
            let roots = records.values.filter {
                $0.recordType == Self.recapType && ($0.recordID == rootID ||
                    $0.recordID.recordName.hasPrefix(rootID.recordName + Self.guestSuffix))
            }
            var deletes: [CKRecord.ID] = []
            for root in roots {
                try validateOwner(of: root, account: account)
                deletes.append(root.recordID)
                deletes += Self.photoChildren(of: root.recordID, in: records)
            }
            for sourceID in [sourceID, additionalSourceID(for: rootID)] {
                guard let stamp = records[sourceID.recordName] else { continue }
                try validateOwner(of: stamp, account: account)
                deletes.append(sourceID)
                if let previous = try? source(from: stamp) {
                    let nominations = [previous.nomination] + (previous.group?.guests.map(\.boundNomination) ?? [])
                    for nomination in nominations {
                        if let marker = Self.connectionMarker(nomination, zone: rootID.zoneID, records: records) {
                            try validateOwner(of: marker, account: account)
                            deletes.append(marker.recordID)
                        }
                    }
                }
            }
            guard !deletes.isEmpty else { continue }
            try await requireAccount(account)
            // Deleting the hierarchy root stops its CloudKit share as well.
            _ = try await modify([], deleting: deletes, in: database)
        }

        await deliver(Array(records.values), account: account)
        var owned = OwnerInvitations(handledSuggestions: handled)
        var roots: [(UUID, CKRecord, CKRecord.ID)] = []
        for session in journal.data.sessions {
            let canonical = rootID(session.id, account: account)
            let groupID = try groupSourceID(for: canonical, records: records)
            if let stamp = records[groupID.recordName], try source(from: stamp).group != nil {
                owned.groups[session.id] = try await updateGroup(.refresh, session: session, journal: journal,
                                                                 records: records, account: account)
                if groupID == sourceID(for: canonical) { continue }
            }
            guard let root = records[canonical.recordName] else { continue }
            if let share = root.share {
                roots.append((session.id, root, share.recordID))
            } else if var recap = try? Self.recap(from: root),
                      recap.photoIDs != nil || recap.connectionOffer != nil || recap.connectionReceipt != nil || recap.automaticOffer != nil ||
                      recap.matches != nil,
                      let stamp = records[sourceID(for: root.recordID).recordName] {
                // Stopping a CKShare revokes access but leaves private records in the zone.
                try validateOwner(of: root, account: account)
                try validateOwner(of: stamp, account: account)
                var previous = try source(from: stamp)
                previous.gallery = nil
                previous.nomination?.connection = nil
                previous.nomination?.receipt = nil
                previous.nomination?.automatic = nil
                recap.automaticOffer = nil
                recap.connectionReceipt = nil
                recap.connectionOffer = nil
                recap.matches = nil
                _ = try await saveHierarchy(root: root, source: stamp, recap: recap, stamp: previous, photos: [],
                                            records: records, account: account)
            }
        }
        guard !roots.isEmpty else {
            try await requireAccount(account)
            return owned
        }
        // Read current participant lists in batches, including the separate
        // consent shares. Zone changes don't always include CKShare records.
        let connections = records.values.compactMap { record in
            record.recordType == Self.markerType ? record.share?.recordID : nil
        }
        let ids = Array(Set(roots.map { $0.2 } + connections))
        var shares: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start...].prefix(200))
            shares.merge(try await database.records(for: batch)) { _, next in next }
        }
        for (id, root, shareID) in roots {
            guard let result = shares[shareID] else { throw JournalCloudError.unavailable }
            if case .failure(let error) = result, Self.accessLost(error) { continue }
            let shareRecord = try result.get()
            guard let share = try? Self.privateShare(shareRecord),
                  let recap = try? Self.recap(from: root) else { continue }
            try validateOwner(of: root, account: account)
            if Self.hasInvitees(share) {
                owned.legacy[id] = OwnedSessionShare(id: shareID, photoCount: recap.photoIDs?.count)
            } else if recap.connectionOffer == nil && recap.matches == nil {
                continue
            }
            guard let session = journal.data.sessions.first(where: { $0.id == id }),
                  let stamp = records[sourceID(for: root.recordID).recordName] else { continue }
            try validateOwner(of: stamp, account: account)
            let previous = try source(from: stamp)
            let invitees = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            let keys = invitees.map { Self.recipientKey(shareID: shareID, participantID: $0.participantID) }
            var nomination = previous.nomination?.bound(to: keys)
            var connection: OwnerConnection?
            if var current = nomination {
                connection = try await resolveConnection(&current, share: share, recap: recap, session: session,
                                                         journal: journal, records: records, shares: shares, account: account)
                nomination = current
            }
            let draft = SessionShareDraft(session: session, journal: journal,
                                          keepingDay: previous.date == session.date ? recap.day : nil,
                                          nomination: nomination)
            if draft.source.nomination == previous.nomination, previous.date == session.date, let connection {
                owned.legacy[id]?.connections = [connection]
            }
            let newer = draft.source.isNewer(than: previous)
            // Backfill legacy shares only from the matching owner snapshot.
            var preview = recap
            preview.photoIDs = nil
            preview.matches = nil
            let needsRows = recap.rowIDs == nil && draft.source.canReplace(previous) && preview == draft.recap.updating(recap)
            var published = newer || needsRows ? draft.recap(for: shareID).updating(recap) : recap
            if !Self.hasInvitees(share) {
                published.matches = nil
            } else if draft.source.canReplace(previous), published.rowIDs == draft.recap(for: shareID).rowIDs {
                let active = matchRoutes(share, account: account).map { $0.route.answerKey }
                let eligible = draft.eligibleRows(in: session, group: owned.groups[id]?.group)
                published.updateMatches(from: recap.matches, eligible: eligible, active: Set(active))
            }
            owned.legacy[id]?.reservedEntryIDs = try LegacyPlayerReservations(
                session: session, draft: draft, shareID: shareID, published: published, nomination: draft.source.nomination
            ).entryIDs
            let updateRecap = newer || needsRows || published.matches != recap.matches
            var next = newer ? draft.source : previous
            next.gallery = nil
            if var grant = previous.gallery, grant.shareName == shareID.recordName, grant.tokens == recap.photoIDs {
                grant.reconcile(SessionGallerySnapshot(session: session, journal: journal))
                next.gallery = grant
            }
            let children = Self.photoChildren(of: root.recordID, in: records)
            let expected = (next.gallery?.tokens ?? []).map { SharedPhotoAsset.id($0, root: root.recordID) }
            guard updateRecap || next.gallery != previous.gallery || recap.photoIDs != next.gallery?.tokens ||
                    Set(children) != Set(expected) else { continue }
            do {
                _ = try await saveHierarchy(root: root, source: stamp, recap: published, stamp: next,
                                            photos: session.photos, records: records, account: account)
                if Self.hasInvitees(share) {
                    owned.legacy[id]?.photoCount = next.gallery?.items.count
                    owned.legacy[id]?.connections = []
                    // The first successful binding can already be accepted.
                    // Don't require another poll before the sender can ask.
                    if var current = next.nomination, next.date == session.date, journal.data.sessions.contains(session),
                       let verified = try await resolveConnection(&current, share: share, recap: published, session: session,
                                                                  journal: journal, records: records, shares: shares, account: account) {
                        owned.legacy[id]?.connections = [verified]
                    }
                }
            } catch where Self.isConflict(error) {
                // A concurrent owner edit or revocation wins this attempt. The next refresh reads it.
                owned.legacy[id]?.connections = []
                continue
            }
        }
        try await requireAccount(account)
        return owned
    }

    func received(previous: [ReceivedSession], account: CKRecord.ID) async throws -> [ReceivedSession] {
        let database = container.sharedCloudDatabase
        let zones = try await database.allRecordZones().map(\.zoneID).filter { $0.zoneName.hasPrefix(Self.zonePrefix) }
        var received: [ReceivedSession] = []
        var complete = true
        var candidates: [GuestRequest] = []
        for zone in zones {
            do {
                let records = try await self.records(in: zone, database: database)
                let roots = records.values.filter { $0.recordType == Self.recapType && $0.share != nil }
                // CloudKit can omit CKShare records from zone changes. Verify the
                // current participant before listing any accepted recap.
                let ids = Array(Set(roots.compactMap { $0.share?.recordID }))
                var shares: [CKRecord.ID: Result<CKRecord, Error>] = [:]
                for start in stride(from: 0, to: ids.count, by: 200) {
                    let batch = Array(ids[start...].prefix(200))
                    shares.merge(try await database.records(for: batch)) { _, new in new }
                }
                var visible: [ReceivedSession] = []
                for root in roots {
                    guard let id = root.share?.recordID, let result = shares[id] else { complete = false; continue }
                    // Keep a transient miss local to this share. It must not
                    // resurrect another share revoked in the same owner zone.
                    let share: CKRecord
                    do { share = try result.get() }
                    catch {
                        if SessionInbox.accountLost(error) { throw error }
                        if !Self.accessLost(error) { complete = false }
                        if !Self.accessLost(error),
                           var cached = previous.first(where: { $0.shareID == id && $0.rootID == root.recordID }) {
                            cached.connection = nil
                            cached.guestRequest = nil
                            cached.automaticRequest = nil
                            visible.append(cached)
                        }
                        continue
                    }
                    if var session = try? receivedSession(from: root, share: share, account: account) {
                        session.connection = try? await guestConnection(for: session, recapShare: share as? CKShare,
                                                                        account: account)
                        if let candidate = requestCandidate(for: session, account: account) { candidates.append(candidate) }
                        visible.append(session)
                    }
                }
                let feeds = try await automaticRecaps(in: records, account: account, previous: previous)
                if !feeds.complete { complete = false }
                visible += feeds.items
                received += visible
            } catch where Self.accessLost(error) {
                continue
            } catch {
                if SessionInbox.accountLost(error) { throw error }
                complete = false
                // A temporary failure in one zone must not resurrect shares removed in other zones.
                received += previous.filter { $0.zone == zone }.map { session in
                    var cached = session
                    cached.connection = nil
                    cached.guestRequest = nil
                    cached.automaticRequest = nil
                    return cached
                }
            }
        }
        if complete { try? await removeRetiredDeclines(received, account: account) }
        if !candidates.isEmpty, let requests = try? await loadGuestRequests(candidates, account: account) {
            for index in received.indices {
                if let root = received[index].rootID { received[index].guestRequest = requests[root] }
            }
        }
        for i in received.indices where received[i].recap.automaticOffer != nil {
            received[i].automaticRequest = try? await automaticRequest(for: received[i], account: account)
        }
        try await requireAccount(account)
        try await loadRequests(in: &received, account: account)
        return received
    }

    func accept(_ metadata: CKShare.Metadata, account: CKRecord.ID) async throws -> ReceivedSession {
        guard metadata.containerIdentifier == containerID, metadata.share.publicPermission == .none,
              metadata.participantRole == .privateUser, metadata.participantPermission == .readOnly,
              let rootID = metadata.hierarchicalRootRecordID, Self.isRecapID(rootID),
              metadata.share.recordID.zoneID == rootID.zoneID else {
            throw JournalCloudError.invalidRecord
        }

        if let viewer = metadata.share.currentUserParticipant?.userIdentity.userRecordID,
           viewer != account, viewer.recordName != CKCurrentUserDefaultName {
            throw JournalCloudError.accountChanged
        }
        try await requireAccount(account)
        if metadata.participantStatus == .pending {
            do { _ = try await container.accept(metadata) }
            catch {
                // Acceptance may have succeeded before an interrupted response or a repeat tap.
                return try await fetchAccepted(rootID, shareID: metadata.share.recordID, account: account)
            }
        } else if metadata.participantStatus != .accepted {
            throw JournalCloudError.invalidRecord
        }

        for attempt in 0..<3 {
            do { return try await fetchAccepted(rootID, shareID: metadata.share.recordID, account: account) }
            catch where attempt < 2 && Self.accessLost(error) { try await Task.sleep(for: .seconds(1)) }
        }
        throw JournalCloudError.unavailable
    }

    func fetchAccepted(_ id: CKRecord.ID, shareID: CKRecord.ID, account: CKRecord.ID) async throws -> ReceivedSession {
        let database = container.sharedCloudDatabase
        let root = try await database.record(for: id)
        guard root.share?.recordID == shareID else { throw JournalCloudError.invalidRecord }
        let share = try await database.record(for: shareID)
        try await requireAccount(account)
        var session = try receivedSession(from: root, share: share, account: account)
        session.connection = try? await guestConnection(for: session, recapShare: share as? CKShare, account: account)
        if var request = requestCandidate(for: session, account: account),
           let intent = try? await guestIntent(request.scope) {
            request.intent = intent
            session.guestRequest = request
        }
        if session.recap.automaticOffer != nil {
            session.automaticRequest = try? await automaticRequest(for: session, account: account)
        }
        var accepted = [session]
        try await loadRequests(in: &accepted, account: account)
        try await requireAccount(account)
        return accepted[0]
    }

    private static let guestSuffix = "-guest-"

    // Multiple deliveries of one group session have a single account-scoped
    // identity. A fresh invitation still needs a matching fresh proposal ID.
    static func receivedID(root: CKRecord.ID, share: CKRecord.ID, containerID: String, account: CKRecord.ID) -> String {
        let parts = root.recordName.components(separatedBy: guestSuffix)
        let key = parts.count == 2 ? "group-" + parts[0] : share.recordName
        return opaqueKey([containerID, account.recordName, share.zoneID.ownerName, share.zoneID.zoneName, key])
    }

    static func recipientKey(shareID: CKRecord.ID, participantID: String) -> String {
        opaqueKey([shareID.recordName, participantID])
    }

    private func receivedSession(from root: CKRecord, share record: CKRecord, account: CKRecord.ID) throws -> ReceivedSession {
        guard let shareID = root.share?.recordID, shareID.zoneID == root.recordID.zoneID else {
            throw JournalCloudError.invalidRecord
        }
        let id = Self.receivedID(root: root.recordID, share: shareID, containerID: containerID, account: account)
        let recap = try Self.recap(from: root)
        guard record.recordID == shareID else { throw JournalCloudError.invalidRecord }
        let share = try Self.privateShare(record)
        guard let viewer = share.currentUserParticipant,
              viewer.role == .privateUser, viewer.permission == .readOnly, viewer.acceptanceStatus == .accepted,
              !viewer.participantID.isEmpty else {
            throw JournalCloudError.invalidRecord
        }
        if let user = viewer.userIdentity.userRecordID, user != account, user.recordName != CKCurrentUserDefaultName {
            throw JournalCloudError.accountChanged
        }
        let key = Self.recipientKey(shareID: shareID, participantID: viewer.participantID)
        let owner = shareID.zoneID.ownerName
        let route = PlayerMatchRoute.verified(container: containerID, owner: owner, share: shareID,
                                              guest: account.recordName, participant: viewer.participantID,
                                              role: viewer.role, permission: viewer.permission,
                                              status: viewer.acceptanceStatus)
        var session = ReceivedSession(id: id, zone: root.recordID.zoneID, recap: recap,
                                      recipientKey: key, rootID: root.recordID, route: route)
        session.shareID = shareID
        session.senderName = Self.displayName(share.owner.userIdentity)
        return session
    }

    // One private, unshared record per account-scoped share ID. Read by ID in
    // the default zone so the choice follows the viewer even with journal sync off.
    private func choiceID(_ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "participation-\(id)")
    }

    static func choice(from record: CKRecord) throws -> ParticipationChoice {
        guard record.recordType == choiceType, record.parent == nil, record.share == nil,
              let payload = record["choice"] as? Data else { throw JournalCloudError.invalidRecord }
        return try JSONDecoder().decode(ParticipationChoice.self, from: payload)
    }

    func choices(for ids: Set<String>, account: CKRecord.ID) async throws -> [String: ParticipationChoice] {
        let database = container.privateCloudDatabase
        var choices: [String: ParticipationChoice] = [:]
        var remaining = ids[...]
        while !remaining.isEmpty {
            try await requireAccount(account)
            let batch = remaining.prefix(200)
            let records = try await database.records(for: batch.map(choiceID))
            for id in batch {
                guard let result = records[choiceID(id)] else { throw JournalCloudError.unavailable }
                do { choices[id] = try Self.choice(from: result.get()) }
                catch CKError.unknownItem { continue }
            }
            remaining = remaining.dropFirst(batch.count)
        }
        try await requireAccount(account)
        return choices
    }

    func saveChoice(_ choice: ParticipationChoice, for id: String, replacing previous: ParticipationChoice?,
                    account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let database = container.privateCloudDatabase
        let existing = try await recordIfPresent(choiceID(id), in: database)
        let current = try existing.map(Self.choice(from:))
        if current == choice { return }
        guard current == previous else { throw JournalCloudError.conflict }
        let record = existing ?? CKRecord(recordType: Self.choiceType, recordID: choiceID(id))
        record["choice"] = try JSONEncoder().encode(choice)
        try await requireAccount(account)
        _ = try await database.save(record)
        try await requireAccount(account)
    }

    func photo(_ token: UUID, root: CKRecord.ID, account: CKRecord.ID) async throws -> Data {
        try await requireAccount(account)
        let id = SharedPhotoAsset.id(token, root: root)
        let child = try await container.sharedCloudDatabase.record(for: id)
        // CloudKit's downloaded staging file is no longer needed after the in-memory copy.
        let file = (child[SharedPhotoAsset.field] as? CKAsset)?.fileURL
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        let bytes = try await SharedPhotoAsset.read(child, token: token, root: root)
        try await requireAccount(account)
        return bytes
    }

    static func makeShare(root: CKRecord) -> CKShare {
        let share = CKShare(rootRecord: root)
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = title
        share[CKShare.SystemFieldKey.shareType] = shareType
        return share
    }

    static func hasInvitees(_ share: CKShare) -> Bool {
        share.participants.contains { $0.role != .owner && $0.acceptanceStatus != .removed }
    }

    static func privateShare(_ record: CKRecord) throws -> CKShare {
        guard let share = record as? CKShare, share.publicPermission == .none,
              share.participants.allSatisfy({ $0.role == .owner || $0.acceptanceStatus == .removed || $0.permission == .readOnly }) else {
            throw JournalCloudError.invalidRecord
        }
        return share
    }

    static func encode(_ recap: SharedSessionRecap, into root: CKRecord) throws {
        guard root.recordType == recapType, isRecapID(root.recordID), root.parent == nil,
              root.allKeys().allSatisfy({ $0 == recapField }) else { throw JournalCloudError.invalidRecord }
        root[recapField] = try JSONEncoder().encode(recap)
    }

    static func recap(from root: CKRecord) throws -> SharedSessionRecap {
        guard root.recordType == recapType, isRecapID(root.recordID), root.parent == nil,
              root.allKeys() == [recapField], let payload = root[recapField] as? Data else {
            throw JournalCloudError.invalidRecord
        }
        let recap = try JSONDecoder().decode(SharedSessionRecap.self, from: payload)
        if let ids = recap.photoIDs, ids.count > SessionPhoto.limit || Set(ids).count != ids.count {
            throw JournalCloudError.invalidRecord
        }
        return recap
    }

    private static func isRecapID(_ id: CKRecord.ID) -> Bool {
        id.zoneID.zoneName.hasPrefix(zonePrefix) && id.recordName.hasPrefix("recap-")
    }

    func rootID(_ sessionID: UUID, account: CKRecord.ID) -> CKRecord.ID {
        let name = Self.opaqueKey([containerID, account.recordName, sessionID.uuidString])
        return CKRecord.ID(recordName: "recap-\(name)", zoneID: ownerZone(account))
    }

    func ownerZone(_ account: CKRecord.ID) -> CKRecordZone.ID {
        let key = Self.opaqueKey([containerID, account.recordName])
        return CKRecordZone.ID(zoneName: "\(Self.zonePrefix)\(key)", ownerName: CKCurrentUserDefaultName)
    }

    func sourceID(for rootID: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "source-\(rootID.recordName)", zoneID: rootID.zoneID)
    }

    nonisolated static func opaqueKey(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", Int($0)) }.joined()
    }

    func source(from record: CKRecord) throws -> SessionShareDraft.Source {
        guard record.recordType == Self.sourceType, record.parent == nil, record.share == nil,
              let value = record[Self.sourceField] as? Data else { throw JournalCloudError.invalidRecord }
        return try JSONDecoder().decode(SessionShareDraft.Source.self, from: value)
    }

    func encode(_ source: SessionShareDraft.Source, into record: CKRecord) throws {
        guard record.recordType == Self.sourceType, record.parent == nil, record.share == nil else {
            throw JournalCloudError.invalidRecord
        }
        // This is a sibling in the owner's private database with no parent or share reference.
        record[Self.sourceField] = try JSONEncoder().encode(source)
    }

    func validateOwner(of record: CKRecord, account: CKRecord.ID) throws {
        try CloudKitJournal.validatePrivateRecordScope(recordZone: record.recordID.zoneID, expectedZone: ownerZone(account),
                                                       creatorName: record.creatorUserRecordID?.recordName,
                                                       ownerName: account.recordName)
    }

    func recordIfPresent(_ id: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do { return try await database.record(for: id) }
        catch CKError.unknownItem { return nil }
        catch CKError.zoneNotFound { return nil }
    }

    private func records(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [String: CKRecord] {
        var records: [String: CKRecord] = [:]
        var token: CKServerChangeToken?
        var more: Bool
        repeat {
            try Task.checkCancellation()
            let (changes, deletions, nextToken, moreComing) = try await database.recordZoneChanges(
                inZoneWith: zone, since: token,
                desiredKeys: [Self.recapField, Self.sourceField, Self.dispatchField,
                              CKRecord.SystemFieldKey.parent, CKRecord.SystemFieldKey.share], resultsLimit: 200
            )
            for (id, result) in changes {
                do { records[id.recordName] = try result.get().record }
                catch where Self.accessLost(error) { records[id.recordName] = nil }
            }
            for deletion in deletions { records[deletion.recordID.recordName] = nil }
            token = nextToken
            more = moreComing
        } while more
        return records
    }

    func modify(_ saving: [CKRecord], deleting: [CKRecord.ID] = [], in database: CKDatabase) async throws -> [CKRecord.ID: CKRecord] {
        let (saved, deleted) = try await database.modifyRecords(saving: saving, deleting: deleting,
                                                              savePolicy: .ifServerRecordUnchanged, atomically: true)
        var records: [CKRecord.ID: CKRecord] = [:]
        for record in saving {
            guard let result = saved[record.recordID] else { throw JournalCloudError.conflict }
            records[record.recordID] = try result.get()
        }
        for id in deleting {
            guard let result = deleted[id] else { throw JournalCloudError.conflict }
            try result.get()
        }
        return records
    }

    static func accessLost(_ error: Error) -> Bool {
        switch (error as? CKError)?.code {
        case .unknownItem, .zoneNotFound, .userDeletedZone, .permissionFailure: return true
        case .partialFailure:
            guard let errors = (error as? CKError)?.partialErrorsByItemID, !errors.isEmpty else { return false }
            return errors.values.allSatisfy(accessLost)
        default: return false
        }
    }

    private static func isConflict(_ error: Error) -> Bool {
        switch (error as? CKError)?.code {
        case .serverRecordChanged, .batchRequestFailed: return true
        case .partialFailure:
            return (error as? CKError)?.partialErrorsByItemID?.values.contains(where: isConflict) == true
        default: return false
        }
    }
}

// MARK: - Individually addressed group invitations

extension CloudKitSessionSharing {
    private enum GroupUpdate {
        case start(InvitationGroup, includePhotos: Bool)
        case edit(OwnedSessionShare, InvitationGroup)
        case photos(OwnedSessionShare, [SessionPhoto]?)
        case refresh
    }

    static func guestRoot(_ guest: InvitationGroup.Guest, canonical: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: canonical.recordName + guestSuffix + guest.id.uuidString, zoneID: canonical.zoneID)
    }

    // An Apple-managed root already uses the canonical private stamp. New
    // invitations alongside it must never replace its nomination or gallery.
    func additionalSourceID(for root: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "invitations-" + root.recordName, zoneID: root.zoneID)
    }

    func groupSourceID(for root: CKRecord.ID, records: [String: CKRecord]) throws -> CKRecord.ID {
        let original = sourceID(for: root)
        if let stamp = records[original.recordName], try source(from: stamp).group != nil { return original }
        let additional = additionalSourceID(for: root)
        return records[root.recordName] != nil || records[additional.recordName] != nil ? additional : original
    }

    func legacyReservations(for canonical: CKRecord.ID, records: [String: CKRecord], session: GameSession,
                            draft: SessionShareDraft, account: CKRecord.ID) throws -> LegacyPlayerReservations? {
        guard let root = records[canonical.recordName], let share = root.share?.recordID else { return nil }
        try validateOwner(of: root, account: account)
        let original = records[sourceID(for: canonical).recordName]
        if let original { try validateOwner(of: original, account: account) }
        let nomination = try original.map(source(from:))?.nomination
        return try LegacyPlayerReservations(session: session, draft: draft, shareID: share,
                                            published: Self.recap(from: root), nomination: nomination)
    }

    func saveGroup(_ group: InvitationGroup, replacing previous: OwnedSessionShare?, session: GameSession,
                   targets: [UUID: OwnerConnection],
                   includePhotos: Bool, journal: JournalStore, account: CKRecord.ID) async throws -> OwnedSessionShare? {
        try await ensureZone(account: account)
        if !targets.isEmpty {
            // Verify both the original recap and consent share again after review.
            let latest = try await reconcileOwned(in: journal, account: account)
            let confirmed = OwnerConnection.confirmed(latest.connections)
            guard targets.values.allSatisfy({ confirmed[$0.playerID] == $0 && $0.invitation(in: session) != nil }) else {
                throw JournalCloudError.conflict
            }
        }
        let records = try await records(in: ownerZone(account), database: container.privateCloudDatabase)
        let update: GroupUpdate = previous.map { .edit($0, group) } ?? .start(group, includePhotos: includePhotos)
        return try await updateGroup(update, session: session, journal: journal, records: records,
                                     account: account, targets: targets)
    }

    static func invitationBinding(shareID: CKRecord.ID, participantID: String) throws -> InvitationGroup.Binding {
        guard !participantID.isEmpty else { throw InvitationGroup.Problem.unresolved }
        return .init(shareName: shareID.recordName, recipientKey: recipientKey(shareID: shareID, participantID: participantID))
    }

    static func invitationStatus(for guest: InvitationGroup.Guest, shareID: CKRecord.ID, participantID: String,
                                 role: CKShare.ParticipantRole, permission: CKShare.ParticipantPermission,
                                 acceptance: CKShare.ParticipantAcceptanceStatus) -> InvitationStatus? {
        guard let binding = guest.binding, binding.shareName == shareID.recordName,
              !participantID.isEmpty, role == .privateUser, permission == .readOnly,
              recipientKey(shareID: shareID, participantID: participantID) == binding.recipientKey else { return nil }
        switch acceptance {
        case .pending: return .pending
        case .accepted: return .accepted
        default: return nil
        }
    }

    struct VerifiedInvitee {
        let share: CKShare
        let participant: CKShare.Participant
        let status: InvitationStatus
    }

    static func authorizedParticipant(_ guest: InvitationGroup.Guest, share: CKShare) -> VerifiedInvitee? {
        let guests = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
        guard guests.count == 1, let participant = guests.first,
              let status = invitationStatus(for: guest, shareID: share.recordID, participantID: participant.participantID,
                                             role: participant.role, permission: participant.permission,
                                             acceptance: participant.acceptanceStatus) else { return nil }
        return VerifiedInvitee(share: share, participant: participant, status: status)
    }

    func invitationURL(for guest: InvitationGroup.Guest, sessionID: UUID, account: CKRecord.ID) async throws -> URL {
        let rootID = Self.guestRoot(guest, canonical: rootID(sessionID, account: account))
        let database = container.privateCloudDatabase
        let root = try await database.record(for: rootID)
        try validateOwner(of: root, account: account)
        guard let shareID = root.share?.recordID else { throw JournalCloudError.unavailable }
        let share = try Self.privateShare(await database.record(for: shareID))
        guard Self.authorizedParticipant(guest, share: share) != nil, let url = share.url else {
            throw JournalCloudError.unavailable
        }
        try await requireAccount(account)
        return url
    }

    private struct GroupParticipants {
        var verified: [UUID: VerifiedInvitee] = [:]
        var shares: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        var hasUnverifiedGuests = false
    }

    /// Re-check the original participant on each saved share. Missing access
    /// and an unverifiable participant have different consequences for writes.
    private func activeParticipants(in group: InvitationGroup, canonical: CKRecord.ID,
                                    records: [String: CKRecord]) async throws -> GroupParticipants {
        guard group.guests.count <= InvitationGroup.limit,
              Set(group.guests.map(\.id)).count == group.guests.count else { throw JournalCloudError.invalidRecord }
        var result = GroupParticipants()
        var requests: [CKRecord.ID: InvitationGroup.Guest] = [:]
        for guest in group.guests {
            guard let binding = guest.binding else {
                result.hasUnverifiedGuests = true
                continue
            }
            let rootID = Self.guestRoot(guest, canonical: canonical)
            guard let id = records[rootID.recordName]?.share?.recordID else { continue }
            guard id.zoneID == canonical.zoneID, id.recordName == binding.shareName else {
                result.hasUnverifiedGuests = true
                continue
            }
            guard requests[id] == nil else { throw JournalCloudError.invalidRecord }
            requests[id] = guest
        }
        guard !requests.isEmpty else { return result }
        // Fetch each recap and its separate consent share together. Only
        // the original recap participant determines the invitation status.
        let consentIDs = requests.values.compactMap { guest in
            Self.connectionMarker(guest.boundNomination, zone: canonical.zoneID, records: records)?.share?.recordID
        }
        let ids = Set(requests.keys).union(consentIDs)
        result.shares = try await container.privateCloudDatabase.records(for: Array(ids))
        for (id, guest) in requests {
            do {
                guard let record = result.shares[id] else { throw JournalCloudError.unavailable }
                let share = try Self.privateShare(record.get())
                if let match = Self.authorizedParticipant(guest, share: share) {
                    result.verified[guest.id] = match
                } else if Self.hasInvitees(share) {
                    result.hasUnverifiedGuests = true
                }
            } catch CKError.unknownItem { continue }
            catch where (error as? CKError)?.code == .notAuthenticated { throw error }
            catch { result.hasUnverifiedGuests = true }
        }
        return result
    }

    // Resolve the host's explicit address, never a name, contact or one-time
    // link. Refuse aliases of an already authorized account before saving.
    private func addressNewGuests(_ group: inout InvitationGroup, canonical: CKRecord.ID,
                                  active: [UUID: CKShare.Participant], records: [String: CKRecord],
                                  targets: [UUID: OwnerConnection], account: CKRecord.ID) async throws -> [CKRecord] {
        let pending = group.guests.filter { $0.binding == nil }
        try await requireAccount(account)
        var participants = Array(active.values)
        // A legacy participant must not receive a second stats identity for
        // the same play. Preserve the original link and its reserved row.
        if let root = records[canonical.recordName], let id = root.share?.recordID {
            try validateOwner(of: root, account: account)
            let share = try Self.privateShare(await container.privateCloudDatabase.record(for: id))
            let original = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            participants += original
            if !original.isEmpty, let stamp = records[sourceID(for: canonical).recordName],
               let reserved = try source(from: stamp).nomination?.entryID,
               group.guests.contains(where: { $0.suggestion?.entryID == reserved }) {
                throw InvitationGroup.Problem.reserved
            }
        }
        guard !pending.isEmpty else { return [] }
        let addresses = pending.compactMap(\.email)
        let resolved = addresses.isEmpty ? [:] : try await container.shareParticipants(forEmailAddresses: addresses)
        var additions: [CKRecord] = []
        for guest in pending {
            let participant: CKShare.Participant
            if let target = targets[guest.id] {
                guard guest.connectedPlayerID == target.playerID, guest.email == nil, target.state == .connected,
                      guest.suggestion == nil || guest.suggestion?.playerID == target.playerID else {
                    throw JournalCloudError.conflict
                }
                participant = try await container.shareParticipant(forUserRecordID: target.recipient)
                guard participant.userIdentity.userRecordID == target.recipient else { throw JournalCloudError.conflict }
            } else {
                guard let email = guest.email, let result = resolved[email], let addressed = try? result.get(),
                      addressed.userIdentity.hasiCloudAccount else { throw InvitationGroup.Problem.unresolved }
                participant = addressed
            }
            let user = participant.userIdentity.userRecordID
            guard user != account, !participants.contains(where: {
                $0.isEqual(participant) || $0.participantID == participant.participantID ||
                    (user != nil && $0.userIdentity.userRecordID == user)
            }) else { throw InvitationGroup.Problem.duplicate }
            participants.append(participant)
            let id = Self.guestRoot(guest, canonical: canonical)
            let root = CKRecord(recordType: Self.recapType, recordID: id)
            let share = Self.makeShare(root: root)
            participant.role = .privateUser
            participant.permission = .readOnly
            share.addParticipant(participant)
            let binding = try Self.invitationBinding(shareID: share.recordID, participantID: participant.participantID)
            try group.bind(binding, to: guest)
            additions += [root, share]
            if let request = dispatch(for: share, recipient: user, account: account) { additions.append(request) }
        }
        return additions
    }

    /// One private source acts as the conflict boundary for all reservations.
    /// Every write saves it atomically with the changed guest hierarchies.
    private func updateGroup(_ update: GroupUpdate, session: GameSession, journal: JournalStore,
                             records: [String: CKRecord], account: CKRecord.ID,
                             targets: [UUID: OwnerConnection] = [:]) async throws -> OwnedSessionShare? {
        let canonical = rootID(session.id, account: account)
        let sourceID = try groupSourceID(for: canonical, records: records)
        let sourceRecord = records[sourceID.recordName] ?? CKRecord(recordType: Self.sourceType, recordID: sourceID)
        if records[sourceID.recordName] != nil { try validateOwner(of: sourceRecord, account: account) }
        let previous = try records[sourceID.recordName].map(source(from:))
        let prior = previous?.group ?? InvitationGroup()
        for guest in prior.guests {
            if let root = records[Self.guestRoot(guest, canonical: canonical).recordName] {
                try validateOwner(of: root, account: account)
            }
        }
        let participants = try await activeParticipants(in: prior, canonical: canonical, records: records)
        let active = participants.verified.mapValues(\.participant)
        let existing = OwnedSessionShare(id: sourceID, photoCount: previous?.gallery?.items.count, group: previous?.group,
                                         invitationStatuses: participants.verified.mapValues(\.status))
        // Never rebind, revoke, or update a hierarchy on an uncertain match.
        // A refresh can still report the other verified guests.
        if participants.hasUnverifiedGuests {
            if case .refresh = update { return existing }
            throw JournalCloudError.conflict
        }
        let firstRoot = prior.guests.compactMap { records[Self.guestRoot($0, canonical: canonical).recordName] }.first
        let day = previous?.date == session.date ? try firstRoot.map(Self.recap(from:))?.day : nil
        let draft = SessionShareDraft(session: session, journal: journal, keepingDay: day)
        if let previous, !draft.source.canReplace(previous) {
            if case .refresh = update { return existing }
            throw JournalCloudError.conflict
        }

        var stamp = draft.source
        var group = prior
        var deleting: [CKRecord.ID] = []
        if let grant = previous?.gallery, grant.shareName == sourceID.recordName { stamp.gallery = grant }
        switch update {
        case .start(let draftGroup, let includePhotos):
            guard previous?.group == nil, !draftGroup.guests.isEmpty,
                  draftGroup.guests.allSatisfy({ $0.binding == nil }) else { throw JournalCloudError.conflict }
            group = draftGroup
            if includePhotos {
                guard !session.photos.isEmpty else { throw JournalCloudError.conflict }
                stamp.gallery = SharedGalleryGrant(shareName: sourceID.recordName,
                                                   snapshot: SessionGallerySnapshot(session: session, journal: journal))
            }
        case .edit(let expected, let edited):
            guard expected.settings == existing.settings, previous?.group != nil else { throw JournalCloudError.conflict }
            for guest in edited.guests {
                if let old = prior.guests.first(where: { $0.id == guest.id }) {
                    guard old.email == guest.email, old.connectedPlayerID == guest.connectedPlayerID,
                          old.connectedLabel == guest.connectedLabel, old.binding == guest.binding,
                          old.suggestion == guest.suggestion || guest.suggestion?.connection == nil,
                          active[guest.id] != nil else { throw JournalCloudError.conflict }
                } else if guest.binding != nil { throw JournalCloudError.conflict }
            }
            group = edited
        case .photos(let expected, let photos):
            guard expected.settings == existing.settings else { throw JournalCloudError.conflict }
            if let photos {
                guard !photos.isEmpty, session.photos == photos, !expected.includesPhotos else {
                    throw JournalCloudError.conflict
                }
                stamp.gallery = SharedGalleryGrant(shareName: sourceID.recordName,
                                                   snapshot: SessionGallerySnapshot(session: session, journal: journal))
            } else {
                stamp.gallery = nil
            }
        case .refresh: break
        }

        for guest in prior.guests where active[guest.id] == nil || !group.guests.contains(where: { $0.id == guest.id }) {
            if group.guests.contains(guest) { try group.remove(guest) }
            let rootID = Self.guestRoot(guest, canonical: canonical)
            if records[rootID.recordName] != nil {
                deleting += [rootID] + Self.photoChildren(of: rootID, in: records)
            }
        }
        group.reconcile(session: session, ownerID: journal.me.id)
        var connections: [OwnerConnection] = []
        for guest in prior.guests {
            guard var nomination = guest.boundNomination else { continue }
            if group.guests.contains(guest), let match = participants.verified[guest.id], match.status == .accepted,
               let root = records[Self.guestRoot(guest, canonical: canonical).recordName] {
                let link = try await resolveConnection(&nomination, share: match.share, recap: Self.recap(from: root),
                                                       session: session, journal: journal, records: records,
                                                       shares: participants.shares, account: account, guestID: guest.id)
                if let link, previous?.date == session.date { connections.append(link) }
                if nomination.connection != guest.suggestion?.connection {
                    try group.setConnection(nomination.connection, for: guest)
                }
            }
            // Removal, reassignment and disconnect retire only this guest's marker.
            if !group.guests.contains(guest),
               let marker = Self.connectionMarker(guest.boundNomination, zone: canonical.zoneID, records: records) {
                try validateOwner(of: marker, account: account)
                deleting.append(marker.recordID)
            }
        }
        if group.guests.isEmpty {
            // Save a cleared source with its change tag. A deletion by ID alone
            // could orphan a concurrent addition on another owner device.
            stamp.gallery = nil
            try encode(stamp, into: sourceRecord)
            try await requireAccount(account)
            _ = try await modify([sourceRecord], deleting: deleting, in: container.privateCloudDatabase)
            try await requireAccount(account)
            return nil
        }

        try group.validate(session: session, ownerID: journal.me.id)
        let additions: [CKRecord]
        switch update {
        case .start, .edit:
            additions = try await addressNewGuests(&group, canonical: canonical, active: active, records: records,
                                                    targets: targets, account: account)
        case .refresh, .photos:
            additions = []
        }
        stamp.group = group
        stamp.gallery?.reconcile(SessionGallerySnapshot(session: session, journal: journal))
        let staging = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        // Only verified original guests get offers. New addressed participants
        // have already been resolved by addressNewGuests.
        var matchKeys: [UUID: Set<String>] = [:]
        for guest in group.guests {
            guard let binding = guest.binding else { continue }
            if let participant = active[guest.id] {
                let id = CKRecord.ID(recordName: binding.shareName, zoneID: canonical.zoneID)
                let route = matchRoute(participant, share: id, account: account)
                matchKeys[guest.id] = Set([route?.answerKey].compactMap { $0 })
            } else if !prior.guests.contains(where: { $0.id == guest.id }) {
                matchKeys[guest.id] = []
            }
        }
        let original = try legacyReservations(for: canonical, records: records, session: session,
                                              draft: draft, account: account)
        var (saving, removed) = try await groupHierarchyChanges(
            canonical: canonical, stamp: stamp, session: session, draft: draft, records: records,
            additions: additions, staging: staging, matchKeys: matchKeys, excluding: original?.entryIDs ?? []
        )
        if let original, let root = records[canonical.recordName] {
            let newlyReserved = Set(group.guests.compactMap { $0.suggestion?.entryID })
                .subtracting(prior.guests.compactMap { $0.suggestion?.entryID })
            if !newlyReserved.isEmpty {
                try original.reserve(newlyReserved, on: root)
                saving.append(root)
            }
        }
        deleting += removed
        var owned = OwnedSessionShare(id: sourceID, photoCount: stamp.gallery?.items.count,
                                      connections: connections, group: group)
        for guest in group.guests {
            owned.invitationStatuses[guest.id] = participants.verified[guest.id]?.status
        }
        if let previous, saving.isEmpty, deleting.isEmpty, !stamp.isNewer(than: previous),
           stamp.group == previous.group, stamp.gallery == previous.gallery { return owned }
        try encode(stamp, into: sourceRecord)
        try await requireAccount(account)
        guard journal.data.sessions.contains(session) else { throw JournalCloudError.conflict }
        let saved = try await modify(saving + [sourceRecord], deleting: deleting, in: container.privateCloudDatabase)
        try await requireAccount(account)
        // New addresses have no status until CloudKit returns their saved share.
        for guest in group.guests where active[guest.id] == nil {
            guard let binding = guest.binding,
                  let record = saved[CKRecord.ID(recordName: binding.shareName, zoneID: canonical.zoneID)],
                  let share = try? Self.privateShare(record) else { continue }
            owned.invitationStatuses[guest.id] = Self.authorizedParticipant(guest, share: share)?.status
        }
        if !additions.isEmpty { Task { await deliver(Array(saved.values), account: account) } }
        return owned
    }

    func groupHierarchyChanges(canonical: CKRecord.ID, stamp: SessionShareDraft.Source, session: GameSession,
                               draft: SessionShareDraft, records: [String: CKRecord], additions: [CKRecord],
                               staging: URL, matchKeys: [UUID: Set<String>] = [:],
                               excluding reserved: Set<UUID> = []) async throws
        -> (saving: [CKRecord], deleting: [CKRecord.ID]) {
        guard let group = stamp.group else { throw JournalCloudError.invalidRecord }
        let eligible = draft.eligibleRows(in: session, group: group, excluding: reserved)
        var saving = additions.filter { $0 is CKShare || $0.recordType == Self.dispatchType }
        var deleting: [CKRecord.ID] = []
        for guest in group.guests {
            let id = Self.guestRoot(guest, canonical: canonical)
            guard let binding = guest.binding,
                  let root = records[id.recordName] ?? additions.first(where: { $0.recordID == id }) else {
                throw JournalCloudError.conflict
            }
            let shareID = CKRecord.ID(recordName: binding.shareName, zoneID: id.zoneID)
            var recap = guest.recap(from: draft.recap(for: shareID), session: session)
            recap.photoIDs = stamp.gallery?.tokens
            let old = try records[id.recordName].map(Self.recap(from:))
            recap = recap.updating(old)
            if let active = matchKeys[guest.id] {
                recap.updateMatches(from: old?.matches, eligible: eligible, active: active, group: true)
            }
            if old != recap {
                try Self.encode(recap, into: root)
                saving.append(root)
            }
            let changes = try await photoChanges(root: root, gallery: stamp.gallery, photos: session.photos,
                                                  children: Self.photoChildren(of: id, in: records),
                                                  staging: staging.appending(path: guest.id.uuidString))
            saving += changes.saving
            deleting += changes.deleting
        }
        return (saving, deleting)
    }
}
