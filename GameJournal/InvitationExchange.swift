import CloudKit
import CryptoKit
import Foundation

/// CloudKit's shared database lists accepted shares. To discover a pending
/// share we need its URL. The public database carries only an encrypted URL
/// and a coarse routing bucket. A bucket match never grants access.
struct InvitationAddress: Equatable {
    let container: String
    let sender: String
    let recipient: String
    let id: String

    static func name(container: String, sender: String, recipient: String, share: String) -> String {
        "invite-" + CloudKitSessionSharing.opaqueKey([container, sender, recipient, share])
    }

    private var context: Data {
        Data(["LedgerInbox-v1", container, sender, recipient, id].joined(separator: "\u{0}").utf8)
    }

    static func bucket(for publicKey: Data) -> String {
        // Don't put a stable account identifier or the full public key on a message.
        String(Data(SHA256.hash(data: publicKey))[0])
    }

    func seal(_ url: URL, for publicKey: Data) throws -> Data {
        try sealData(Data(url.absoluteString.utf8), for: publicKey)
    }

    func sealData(_ bytes: Data, for publicKey: Data) throws -> Data {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: context)
        return try sender.encapsulatedKey + sender.seal(bytes)
    }

    func openData(_ bytes: Data, using key: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        // The suite's encapsulated X25519 key is 32 bytes.
        guard (49...8192).contains(bytes.count) else { throw JournalCloudError.invalidRecord }
        var receiver = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                          info: context, encapsulatedKey: bytes.prefix(32))
        return try receiver.open(bytes.dropFirst(32))
    }

    func open(_ bytes: Data, using key: Curve25519.KeyAgreement.PrivateKey) throws -> URL {
        let plaintext = try openData(bytes, using: key)
        guard let value = String(data: plaintext, encoding: .utf8), let url = URL(string: value),
              url.scheme == "https", let host = url.host, host == "icloud.com" || host.hasSuffix(".icloud.com"),
              url.user == nil, url.password == nil, url.port == nil else { throw JournalCloudError.invalidRecord }
        return url
    }

    @MainActor func matches(containerID: String, account: CKRecord.ID, share: CKRecord.ID, root: CKRecord.ID,
                 owner: CKRecord.ID?, viewer: CKRecord.ID?) -> Bool {
        containerID == container && account.recordName == recipient && sender != recipient &&
        owner?.recordName == sender && (viewer == nil || viewer == account || viewer?.recordName == CKCurrentUserDefaultName) &&
        root.zoneID == share.zoneID && share.zoneID.ownerName == sender &&
        share.zoneID.zoneName == CloudKitSessionSharing.zonePrefix + CloudKitSessionSharing.opaqueKey([container, sender]) &&
        root.recordName.hasPrefix("recap-") &&
        id == Self.name(container: container, sender: sender, recipient: recipient, share: share.recordName)
    }
}

extension CloudKitSessionSharing {
    static let dispatchType = "LedgerInboxDispatch"
    static let dispatchField = "shareName"
    static let messageType = "LedgerInboxEnvelope"
    static let publicKeyField = "ledgerInboxKeyV1"

    // Only the two explicitly addressed creation flows enqueue work. This
    // unshared sibling commits with the share and survives interrupted delivery.
    func dispatch(for share: CKShare, recipient: CKRecord.ID?, account: CKRecord.ID) -> CKRecord? {
        guard let recipient, recipient != account, recipient.recordName != CKCurrentUserDefaultName,
              share.recordID.zoneID == ownerZone(account) else { return nil }
        let name = InvitationAddress.name(container: containerID, sender: account.recordName,
                                          recipient: recipient.recordName, share: share.recordID.recordName)
        let record = CKRecord(recordType: Self.dispatchType,
                              recordID: CKRecord.ID(recordName: name, zoneID: share.recordID.zoneID))
        record[Self.dispatchField] = share.recordID.recordName
        return record
    }

    /// Delivery failures mustn't roll back a saved share or disable manual
    /// sharing. Retry from the private zone on the next foreground/refresh.
    func deliver(_ records: [CKRecord], account: CKRecord.ID) async {
        let pending = records.filter { $0.recordType == Self.dispatchType && $0.parent == nil && $0.share == nil }
        for start in stride(from: 0, to: pending.count, by: 80) {
            if Task.isCancelled { return }
            try? await deliverBatch(Array(pending[start...].prefix(80)), account: account)
        }
    }

    private func deliverBatch(_ records: [CKRecord], account: CKRecord.ID) async throws {
        let database = container.privateCloudDatabase
        let exchange = container.publicCloudDatabase
        let requests = try records.map { record -> (CKRecord.ID, CKRecord.ID) in
            try validateOwner(of: record, account: account)
            guard record.recordID.recordName.hasPrefix("invite-"),
                  let share = record[Self.dispatchField] as? String else { throw JournalCloudError.invalidRecord }
            return (record.recordID, CKRecord.ID(recordName: share, zoneID: record.recordID.zoneID))
        }

        try await requireAccount(account)
        let shares = try await database.records(for: Array(Set(requests.map(\.1))))
        var active: [(address: InvitationAddress, user: CKRecord.ID, url: URL)] = []
        var retired: [CKRecord.ID] = []
        for (request, shareID) in requests {
            guard let result = shares[shareID] else { continue }
            if case .failure(let error) = result {
                if Self.accessLost(error) { retired.append(request) }
                continue
            }
            guard let share = try? Self.privateShare(result.get()) else {
                retired.append(request)
                continue
            }
            let guests = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            let guest = guests.first { participant in
                guard let identity = participant.userIdentity.userRecordID else { return false }
                return request.recordName == InvitationAddress.name(container: containerID, sender: account.recordName,
                                                                   recipient: identity.recordName, share: shareID.recordName)
            }
            // Indeterminate participant metadata isn't evidence of withdrawal.
            if guest == nil && guests.contains(where: { $0.userIdentity.userRecordID == nil }) { continue }
            if guest?.acceptanceStatus == .unknown { continue }
            guard let guest, guest.role == .privateUser, guest.permission == .readOnly,
                  guest.acceptanceStatus == .pending, let user = guest.userIdentity.userRecordID else {
                retired.append(request)
                continue
            }
            guard let url = share.url else { continue }
            let address = InvitationAddress(container: containerID, sender: account.recordName,
                                            recipient: user.recordName, id: request.recordName)
            active.append((address, user, url))
        }
        let ids = Set(active.map(\.user) + active.map { CKRecord.ID(recordName: $0.address.id) })
        var saving: [CKRecord] = []
        if !ids.isEmpty {
            let existing = try await exchange.records(for: Array(ids), desiredKeys: [Self.publicKeyField, "bucket"])
            for (address, user, url) in active {
                // Users records are provisioned by CloudKit. Check the server's
                // writer identity before trusting someone else's encryption key.
                guard let profile = try? existing[user]?.get(), profile.recordType == CKRecord.SystemType.userRecord,
                      profile.recordID == user, profile.lastModifiedUserRecordID == user,
                      let key = profile[Self.publicKeyField] as? Data else { continue }
                let bucket = InvitationAddress.bucket(for: key)
                let id = CKRecord.ID(recordName: address.id)
                let message: CKRecord
                switch existing[id] {
                case .success(let previous):
                    guard previous.recordType == Self.messageType, previous.creatorUserRecordID == account else { continue }
                    // An account reset can replace the key within the same routing bucket.
                    if previous["bucket"] as? String == bucket,
                       let posted = previous.modificationDate, let updated = profile.modificationDate,
                       posted >= updated { continue }
                    message = previous
                case .failure(let error) where (error as? CKError)?.code == .unknownItem:
                    message = CKRecord(recordType: Self.messageType, recordID: id)
                default: continue
                }
                guard let sealed = try? address.seal(url, for: key) else { continue }
                message["bucket"] = bucket
                message["sealedURL"] = sealed
                saving.append(message)
            }
        }

        guard !saving.isEmpty || !retired.isEmpty else { return }
        try await requireAccount(account)
        let deleting = retired.map { CKRecord.ID(recordName: $0.recordName) }
        let (_, removed) = try await exchange.modifyRecords(saving: saving, deleting: deleting,
                                                            savePolicy: .ifServerRecordUnchanged, atomically: false)
        // Missing or failed saves retry by the same ID. Drop a dispatch only
        // once its corresponding public ciphertext is also gone.
        let finished = retired.filter { request in
            switch removed[CKRecord.ID(recordName: request.recordName)] {
            case .success: true
            case .failure(let error): (error as? CKError)?.code == .unknownItem
            default: false
            }
        }
        if !finished.isEmpty {
            try await requireAccount(account)
            _ = try await modify([], deleting: finished, in: database)
        }
    }
}

// A pending share isn't in the guest's shared database, so it can't be
// left like an accepted share. Only the invited account can retire a
// particular offer. This envelope has no fields or routing bucket: the two
// participants derive its exact address from the verified private recap.
struct ConnectionDecline: Equatable {
    let id: CKRecord.ID
    let recipient: CKRecord.ID

    init(container: String, owner: String, recipient: CKRecord.ID, recapShare: String,
         proposal: UUID, offer: UUID) {
        self.recipient = recipient
        id = CKRecord.ID(recordName: CloudKitSessionSharing.opaqueKey([
            "LedgerConnectionDecline-v1", container, owner, recipient.recordName,
            recapShare, proposal.uuidString, offer.uuidString
        ]))
    }

    init?(session: ReceivedSession, container: String, account: CKRecord.ID) {
        guard let share = session.shareID, share.zoneID == session.zone,
              let proposal = session.recap.proposal, let offer = session.recap.connectionOffer else { return nil }
        self.init(container: container, owner: session.zone.ownerName, recipient: account,
                  recapShare: share.recordName, proposal: proposal.id, offer: offer.id)
    }

    func matches(recordID: CKRecord.ID, creator: CKRecord.ID?, writer: CKRecord.ID?) -> Bool {
        recordID == id && creator == recipient && writer == recipient
    }
}

extension CloudKitSessionSharing {
    func hasDecline(_ decline: ConnectionDecline) async throws -> Bool {
        guard let record = try await recordIfPresent(decline.id, in: container.publicCloudDatabase),
              record.recordType == Self.messageType, record.allKeys().isEmpty else { return false }
        return decline.matches(recordID: record.recordID, creator: record.creatorUserRecordID,
                               writer: record.lastModifiedUserRecordID)
    }

    private func receiptKey(_ account: CKRecord.ID) -> String {
        "connectionReceipts." + Self.opaqueKey([containerID, account.recordName])
    }

    // Only a new explicit decline queues delivery. Older versions promised
    // private dismissal, so never turn those historical choices into replies.
    func sendDecline(for session: ReceivedSession, account: CKRecord.ID, retry: Bool) async throws {
        guard let decline = ConnectionDecline(session: session, container: containerID, account: account) else { return }
        let key = receiptKey(account)
        var queued = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if retry {
            guard queued.contains(decline.id.recordName) else { return }
        } else if queued.insert(decline.id.recordName).inserted {
            UserDefaults.standard.set(Array(queued), forKey: key)
        }
        try await requireAccount(account)
        if try await hasDecline(decline) { return }
        try await requireAccount(account)
        let record = CKRecord(recordType: Self.messageType, recordID: decline.id)
        _ = try await container.publicCloudDatabase.save(record)
    }

    // Only the guest who created the receipt removes it, once the offer
    // disappears. Keep failed deletions for the next foreground/reconnect.
    func removeRetiredDeclines(_ sessions: [ReceivedSession], account: CKRecord.ID) async throws {
        let key = receiptKey(account)
        guard let names = UserDefaults.standard.stringArray(forKey: key), !names.isEmpty else { return }
        let active = Set(sessions.compactMap {
            ConnectionDecline(session: $0, container: containerID, account: account)?.id.recordName
        })
        for name in names where !active.contains(name) {
            try await requireAccount(account)
            let id = CKRecord.ID(recordName: name)
            let database = container.publicCloudDatabase
            if let record = try await recordIfPresent(id, in: database) {
                guard record.recordType == Self.messageType, record.allKeys().isEmpty,
                      record.creatorUserRecordID == account, record.lastModifiedUserRecordID == account else { continue }
                try await requireAccount(account)
                _ = try await database.deleteRecord(withID: id)
            }
            let remaining = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != name }
            UserDefaults.standard.set(remaining, forKey: key)
        }
    }
}

extension CloudKitSessionSharing: InboxTransport {
    func inboxKey(account: CKRecord.ID) async throws -> Curve25519.KeyAgreement.PrivateKey {
        let id = CKRecord.ID(recordName: "inbox-" + Self.opaqueKey([containerID, account.recordName]))
        let database = container.privateCloudDatabase
        let key: Curve25519.KeyAgreement.PrivateKey
        if let record = try await recordIfPresent(id, in: database) {
            guard record.recordType == "LedgerInboxKey", record.share == nil, record.parent == nil,
                  let bytes = record.encryptedValues["material"] as? Data else { throw JournalCloudError.invalidRecord }
            key = try .init(rawRepresentation: bytes)
        } else {
            key = .init()
            let record = CKRecord(recordType: "LedgerInboxKey", recordID: id)
            record.encryptedValues["material"] = key.rawRepresentation
            try await requireAccount(account)
            // A second device racing this insert must retry with the winning key.
            _ = try await database.save(record)
        }
        try await requireAccount(account)
        let profile = try await container.publicCloudDatabase.record(for: account)
        guard profile.recordType == CKRecord.SystemType.userRecord, profile.recordID == account else {
            throw JournalCloudError.invalidRecord
        }
        if profile[Self.publicKeyField] as? Data != key.publicKey.rawRepresentation {
            profile[Self.publicKeyField] = key.publicKey.rawRepresentation
            try await requireAccount(account)
            _ = try await container.publicCloudDatabase.save(profile)
        }
        return key
    }

    func invitations(account: CKRecord.ID) async throws -> InboxSnapshot {
        try await requireAccount(account)
        let key = try await inboxKey(account: account)
        let bucket = InvitationAddress.bucket(for: key.publicKey.rawRepresentation)
        let query = CKQuery(recordType: Self.messageType, predicate: NSPredicate(format: "bucket == %@", bucket))
        let database = container.publicCloudDatabase
        var page = try await database.records(matching: query, resultsLimit: 100)
        var snapshot = InboxSnapshot()
        while true {
            try Task.checkCancellation()
            var references: [(InvitationAddress, URL, Date)] = []
            for (id, result) in page.matchResults {
                guard let record = try? result.get() else {
                    snapshot.incomplete = true
                    continue
                }
                guard let creator = record.creatorUserRecordID,
                      creator != account, creator.recordName != CKCurrentUserDefaultName,
                      record.lastModifiedUserRecordID == creator, let date = record.creationDate,
                      let bytes = record["sealedURL"] as? Data else { continue }
                let address = InvitationAddress(container: containerID, sender: creator.recordName,
                                                recipient: account.recordName, id: id.recordName)
                if id.recordName.hasPrefix("match-") {
                    if let intent = try? PlayerRequestEnvelope.open(bytes, address: address, key: key) {
                        snapshot.deliveries[address.id] = PlayerRequestDelivery(address: address, intent: intent)
                    }
                    continue
                }
                guard let url = try? address.open(bytes, using: key) else { continue }
                references.append((address, url, date))
            }
            if !references.isEmpty {
                let metadata = try await container.shareMetadatas(for: Array(Set(references.map(\.1))))
                for (address, url, date) in references {
                    guard let result = metadata[url] else {
                        snapshot.incomplete = true
                        continue
                    }
                    switch result {
                    case .failure(let error):
                        if SessionInbox.accountLost(error) { throw error }
                        if !SessionInbox.accessEnded(error) { snapshot.incomplete = true }
                    case .success(let value):
                        guard value.participantStatus == .pending,
                              let recapID = verifiedID(value, address: address, account: account) else { continue }
                        snapshot.invitations.append(InboxInvitation(address: address, url: url, recapID: recapID,
                                                                    date: date, sender: Self.displayName(value.ownerIdentity)))
                    }
                }
            }
            guard let cursor = page.queryCursor else { break }
            page = try await database.records(continuingMatchFrom: cursor, resultsLimit: 100)
        }
        try await requireAccount(account)
        return snapshot
    }

    func resolve(_ item: InboxInvitation, account: CKRecord.ID) async throws -> SessionInvitation {
        try await requireAccount(account)
        let current = try await container.shareMetadata(for: item.url)
        try await requireAccount(account)
        guard verifiedID(current, address: item.address, account: account) == item.recapID else {
            throw JournalCloudError.invalidRecord
        }
        return .cloud(current)
    }

    func verifyRecap(_ item: ReceivedSession, account: CKRecord.ID) async throws -> ReceivedSession {
        if item.feed != nil { return try await verifyAutomaticRecap(item, account: account) }
        guard let root = item.rootID, let share = item.shareID,
              Self.receivedID(root: root, share: share, containerID: containerID, account: account) == item.id else {
            throw JournalCloudError.invalidRecord
        }
        try await requireAccount(account)
        return try await fetchAccepted(root, shareID: share, account: account)
    }

    func verifiedID(_ metadata: CKShare.Metadata, address: InvitationAddress, account: CKRecord.ID) -> String? {
        guard metadata.containerIdentifier == containerID,
              let root = metadata.hierarchicalRootRecordID,
              let share = try? Self.privateShare(metadata.share),
              metadata.participantRole == .privateUser, metadata.participantPermission == .readOnly,
              metadata.participantStatus == .pending || metadata.participantStatus == .accepted,
              address.matches(containerID: containerID, account: account, share: share.recordID, root: root,
                              owner: metadata.ownerIdentity.userRecordID,
                              viewer: share.currentUserParticipant?.userIdentity.userRecordID) else { return nil }
        return Self.receivedID(root: root, share: share.recordID, containerID: containerID, account: account)
    }

    static func displayName(_ owner: CKUserIdentity) -> String? {
        guard let components = owner.nameComponents else { return nil }
        let name = components.formatted().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
