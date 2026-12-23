import CloudKit
import Foundation

// Only the invitation URL and a fresh nonce travel on the original, private
// recap. The connection generation and exact share binding stay owner-only.
struct AutomaticGrant: Codable, Equatable {
    let connection: UUID
    var offer: SharedSessionRecap.ConnectionOffer?
    var shareName: String?
}

enum AutomaticStatus: Equatable {
    case pending, enabled, ended

    static func resolve(offer: UUID, acceptance: CKShare.ParticipantAcceptanceStatus,
                        reply: GuestIntent) -> Self? {
        guard acceptance == .accepted || acceptance == .pending,
              reply.request == nil || reply.request == offer,
              reply.declinedOffer == nil || reply.declinedOffer == offer else { return nil }
        if reply.declinedOffer == offer { return .ended }
        // Accepting a URL outside the app cannot grant automatic delivery.
        return acceptance == .accepted && reply.request == offer ? .enabled : .pending
    }
}

enum AutomaticAction: Equatable { case dismiss, offer, stop }

extension OwnerConnection {
    var currentGrant: AutomaticGrant? {
        guard state == .connected, nomination.automatic?.connection == requestID else { return nil }
        return nomination.automatic
    }
}

// Every offer has a separate, single-guest, read-only hierarchy. Its opaque
// name binds the original participant, the connection generation and offer.
// A stopped feed remains readable, independent of the connection's lifetime.
struct AutomaticFeed: Codable, Equatable, Hashable {
    let nonce: UUID
    let binding: String

    init(nonce: UUID, proposalID: UUID, participant: String, connection: UUID) {
        self.nonce = nonce
        binding = CloudKitSessionSharing.opaqueKey(["feed", proposalID.uuidString, participant,
                                                   connection.uuidString, nonce.uuidString])
    }

    init?(recordName: String) {
        guard recordName.hasPrefix("feed-"), recordName.count == 106,
              let id = UUID(uuidString: String(recordName.dropFirst(5).prefix(36))) else { return nil }
        nonce = id
        binding = String(recordName.suffix(64))
        guard self.recordName == recordName, binding.allSatisfy(\.isHexDigit) else { return nil }
    }

    var recordName: String { "feed-\(nonce.uuidString)-\(binding)" }
    func root(in zone: CKRecordZone.ID) -> CKRecord.ID { .init(recordName: recordName, zoneID: zone) }

    // Reuse the encrypted, creator-checked guest signal with an independent
    // scope. An old connection reply or consent cannot approve another feed.
    func scope(container: String, owner: String, guest: String) throws -> ConnectionScope {
        guard let scope = ConnectionScope(container: container, owner: owner, guest: guest,
                                          proposal: nonce, recipient: binding) else {
            throw JournalCloudError.invalidRecord
        }
        return scope
    }
}

struct AutomaticRequest: Identifiable, Equatable {
    let root: CKRecord.ID
    let originalShare: CKRecord.ID
    let share: CKRecord.ID
    let feed: AutomaticFeed
    let scope: ConnectionScope
    let sender: String
    let name: String
    var reply: GuestIntent
    var status: AutomaticStatus
    var id: UUID { feed.nonce }
}

extension CloudKitSessionSharing {
    func updatedGrant(for link: OwnerConnection, action: AutomaticAction,
                      account: CKRecord.ID) async throws -> AutomaticGrant {
        guard link.state == .connected, let key = link.nomination.recipient,
              link.nomination.connection != nil || link.guestRequest != nil else { throw JournalCloudError.conflict }
        var grant = AutomaticGrant(connection: link.requestID)
        switch action {
        case .dismiss:
            guard link.currentGrant == nil else { throw JournalCloudError.conflict }
        case .stop:
            guard link.currentGrant?.offer != nil else { throw JournalCloudError.conflict }
        case .offer:
            guard link.currentGrant?.offer == nil else { throw JournalCloudError.conflict }
            let guest = try await container.shareParticipant(forUserRecordID: link.recipient)
            guard guest.userIdentity.userRecordID == link.recipient, link.recipient != account else {
                throw JournalCloudError.invalidRecord
            }
            guest.permission = .readOnly
            let feed = AutomaticFeed(nonce: UUID(), proposalID: link.id, participant: key, connection: link.requestID)
            let marker = CKRecord(recordType: Self.markerType, recordID: feed.root(in: ownerZone(account)))
            let share = CKShare(rootRecord: marker)
            share.publicPermission = .none
            share[CKShare.SystemFieldKey.title] = "Tabletop Ledger automatic recaps"
            share.addParticipant(guest)
            try await requireAccount(account)
            let saved = try await modify([marker, share], in: container.privateCloudDatabase)
            guard let record = saved[share.recordID], let url = try Self.privateShare(record).url else {
                throw JournalCloudError.invalidRecord
            }
            grant.offer = .init(id: feed.nonce, url: url)
            grant.shareName = share.recordID.recordName
        }
        return grant
    }

    private func feedMetadata(_ offer: SharedSessionRecap.ConnectionOffer, feed: AutomaticFeed,
                              zone: CKRecordZone.ID, account: CKRecord.ID) async throws -> CKShare.Metadata {
        let url = offer.url
        guard url.scheme == "https", let host = url.host, host == "icloud.com" || host.hasSuffix(".icloud.com"),
              url.port == nil, url.user == nil, url.password == nil,
              zone.zoneName == Self.zonePrefix + Self.opaqueKey([containerID, zone.ownerName]) else {
            throw JournalCloudError.invalidRecord
        }
        let metadata = try await container.shareMetadata(for: url)
        guard metadata.containerIdentifier == containerID,
              metadata.hierarchicalRootRecordID == feed.root(in: zone),
              metadata.share.recordID.zoneID == zone, metadata.share.publicPermission == .none,
              metadata.ownerIdentity.userRecordID.map({ $0.recordName == zone.ownerName }) ?? true,
              metadata.participantRole == .privateUser, metadata.participantPermission == .readOnly,
              metadata.share.currentUserParticipant?.userIdentity.userRecordID.map({
                  $0 == account || $0.recordName == CKCurrentUserDefaultName
              }) ?? true else { throw JournalCloudError.invalidRecord }
        return metadata
    }

    func automaticRequest(for session: ReceivedSession, account: CKRecord.ID) async throws -> AutomaticRequest? {
        guard let offer = session.recap.automaticOffer, let proposal = session.connectionProposal,
              let root = session.rootID, let share = session.shareID,
              session.recap.players.indices.contains(proposal.row) else { return nil }
        let connection: UUID
        if let link = session.connection, link.accepted, link.matches(session) {
            connection = link.offer.id
        } else if let request = session.guestRequest, request.state == .connected,
                  request.matches(session, account: account), let id = request.intent.request {
            connection = id
        } else { return nil }
        let feed = AutomaticFeed(nonce: offer.id, proposalID: proposal.id, participant: proposal.recipient, connection: connection)
        let scope = try feed.scope(container: containerID, owner: session.zone.ownerName, guest: account.recordName)
        let metadata = try await feedMetadata(offer, feed: feed, zone: session.zone, account: account)
        let reply = try await guestIntent(scope)
        guard let state = AutomaticStatus.resolve(offer: offer.id, acceptance: metadata.participantStatus, reply: reply),
              state != .ended else { return nil }
        return AutomaticRequest(root: root, originalShare: share, share: metadata.share.recordID, feed: feed,
                                scope: scope, sender: session.senderName ?? String(localized: "Owner of \(session.recap.game)"),
                                name: session.recap.players[proposal.row].displayName, reply: reply, status: state)
    }

    func answerAutomatic(_ expected: AutomaticRequest, accept: Bool, account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let current = try await fetchAccepted(expected.root, shareID: expected.originalShare, account: account)
        guard current.automaticRequest == expected, let offer = current.recap.automaticOffer,
              expected.status == .pending || (!accept && expected.status == .enabled) else {
            throw JournalCloudError.conflict
        }
        if accept {
            let metadata = try await feedMetadata(offer, feed: expected.feed, zone: current.zone, account: account)
            guard metadata.share.recordID == expected.share else { throw JournalCloudError.conflict }
            try await requireAccount(account)
            if metadata.participantStatus == .pending { _ = try await container.accept(metadata) }
            else if metadata.participantStatus != .accepted { throw JournalCloudError.conflict }
        }
        // A partial acceptance is retryable. Stopping retains the original
        // receipt so previously delivered recaps stay readable.
        try await writeIntent(in: expected.scope, account: account, replacing: expected.reply) {
            if accept { $0.request = expected.id }
            else { $0.declinedOffer = expected.id }
        }
    }
}
