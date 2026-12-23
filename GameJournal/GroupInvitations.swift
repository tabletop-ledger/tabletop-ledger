import Foundation

/// Stored only in the owner's unshared source record. Each guest has a separate
/// hierarchy, so even inspecting a shared root can't reveal another suggestion.
struct InvitationGroup: Codable, Equatable {
    // Keep a whole gallery replacement (old and new children for every guest)
    // and its private source in one conflict-checked CloudKit transaction.
    static let limit = 20

    struct Binding: Codable, Equatable {
        let shareName: String
        let recipientKey: String
    }

    struct Guest: Identifiable, Codable, Equatable {
        let id: UUID
        let email: String?
        // Owner-only display identity. Never use a label to address a share.
        fileprivate(set) var connectedPlayerID: UUID?
        fileprivate(set) var connectedLabel: String?
        var label: String { email ?? connectedLabel ?? String(localized: "Invited player") }

        var boundNomination: SessionShareDraft.Nomination? {
            guard let binding else { return nil }
            return suggestion?.bound(to: [binding.recipientKey])
        }

        fileprivate(set) var suggestion: SessionShareDraft.Nomination?
        fileprivate(set) var binding: Binding?

        func row(in session: GameSession) -> Int? {
            guard let suggestion else { return nil }
            return session.entries.firstIndex {
                $0.id == suggestion.entryID && $0.playerID == suggestion.playerID
            }
        }

        func recap(from preview: SharedSessionRecap, session: GameSession) -> SharedSessionRecap {
            var recap = preview
            recap.proposal = nil
            recap.connectionOffer = nil
            recap.automaticOffer = nil
            recap.connectionReceipt = nil
            if let binding, let suggestion = boundNomination, let row = row(in: session) {
                recap.proposal = .init(id: suggestion.id, row: row, recipient: binding.recipientKey)
                recap.connectionOffer = suggestion.connection?.offer
                recap.automaticOffer = suggestion.automatic?.offer
                recap.connectionReceipt = suggestion.receipt
            }
            return recap
        }
    }

    enum Problem: LocalizedError {
        case invalidAddress, duplicate, unresolved, reserved, full

        var errorDescription: String? {
            switch self {
            case .invalidAddress: "Enter the email address for the guest’s Apple Account."
            case .duplicate: "Use a different Apple Account for each guest."
            case .unresolved: "iCloud couldn’t verify every guest. Check their Apple Account email addresses and try again."
            case .reserved: "Another guest already has this player. Choose a different row or View only."
            case .full: "You can invite up to \(InvitationGroup.limit) guests in a group."
            }
        }
    }

    private(set) var guests: [Guest] = []

    // Use the same syntax check for typing, contact addresses and the final Add.
    // Only the existing invitation flow verifies the account with iCloud.
    static func validatedEmail(_ address: String) -> String? {
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.utf8.count <= 254 else { return nil }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let local = parts[0]
        let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard !local.isEmpty, local.utf8.count <= 64, !local.hasPrefix("."), !local.hasSuffix("."),
              !local.contains(".."), local.unicodeScalars.allSatisfy(localCharacters.contains),
              domain.count >= 2, domain.last?.contains(where: \.isLetter) == true,
              domain.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.unicodeScalars.allSatisfy(domainCharacters.contains)
              }) else { return nil }
        return email
    }

    private static let domainCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
    private static let localCharacters = domainCharacters.union(CharacterSet(charactersIn: ".!#$%&'*+/=?^_`{|}~"))

    mutating func add(_ address: String) throws {
        guard let email = Self.validatedEmail(address) else { throw Problem.invalidAddress }
        guard !guests.contains(where: { $0.email?.caseInsensitiveCompare(email) == .orderedSame }) else {
            throw Problem.duplicate
        }
        guard guests.count < Self.limit else { throw Problem.full }
        guests.append(Guest(id: UUID(), email: email))
    }

    mutating func addConnected(_ playerID: UUID, label: String) throws {
        guard !guests.contains(where: { $0.connectedPlayerID == playerID }) else { throw Problem.duplicate }
        guard guests.count < Self.limit else { throw Problem.full }
        guests.append(Guest(id: UUID(), email: nil, connectedPlayerID: playerID, connectedLabel: label))
    }

    mutating func setConnection(_ binding: ConnectionBinding?, for guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest), guest.boundNomination != nil else {
            throw JournalCloudError.conflict
        }
        guests[index].suggestion?.connection = binding
    }

    mutating func bind(_ binding: Binding, to guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest), guest.binding == nil,
              !guests.contains(where: { $0.binding?.shareName == binding.shareName }) else {
            throw JournalCloudError.conflict
        }
        guests[index].binding = binding
    }

    mutating func setConnection(_ nomination: SessionShareDraft.Nomination, for guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest), let current = guest.boundNomination,
              current.id == nomination.id, current.recipient == nomination.recipient,
              current.entryID == nomination.entryID, current.playerID == nomination.playerID else {
            throw JournalCloudError.conflict
        }
        guests[index].suggestion?.connection = nomination.connection
        guests[index].suggestion?.receipt = nomination.receipt
        guests[index].suggestion?.automatic = nomination.automatic
    }

    func reservation(for entry: Entry, except guest: Guest) -> Guest? {
        guests.first { $0.id != guest.id && $0.suggestion?.entryID == entry.id }
    }

    mutating func suggest(_ entry: Entry?, to guest: Guest, session: GameSession, ownerID: UUID) throws {
        guard let index = guests.firstIndex(of: guest) else { throw JournalCloudError.conflict }
        guard let entry else {
            guests[index].suggestion = nil
            return
        }
        guard entry.playerID != ownerID, session.entries.contains(entry) else { throw JournalCloudError.conflict }
        guard reservation(for: entry, except: guest) == nil else { throw Problem.reserved }
        if guest.suggestion?.entryID == entry.id && guest.suggestion?.playerID == entry.playerID { return }
        // Corrections, including changing back to a prior row, require fresh consent.
        guests[index].suggestion = .init(id: UUID(), entryID: entry.id, playerID: entry.playerID)
    }

    mutating func remove(_ guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest) else { throw JournalCloudError.conflict }
        guests.remove(at: index)
    }

    mutating func reconcile(session: GameSession, ownerID: UUID) {
        for index in guests.indices {
            if guests[index].row(in: session) == nil || guests[index].suggestion?.playerID == ownerID {
                guests[index].suggestion = nil
            }
        }
    }

    func validate(session: GameSession, ownerID: UUID) throws {
        guard guests.count <= Self.limit else { throw Problem.full }
        let addresses = guests.compactMap { $0.email?.lowercased() }
        guard Set(guests.map(\.id)).count == guests.count, Set(addresses).count == addresses.count else {
            throw Problem.duplicate
        }
        for guest in guests {
            guard (guest.email == nil) != (guest.connectedPlayerID == nil),
                  guest.binding != nil || guest.email.map({ Self.validatedEmail($0) == $0 }) ?? true else {
                throw Problem.invalidAddress
            }
        }
        let entries = guests.compactMap { $0.suggestion?.entryID }
        guard Set(entries).count == entries.count else { throw Problem.reserved }
        for guest in guests where guest.suggestion != nil {
            guard guest.row(in: session) != nil, guest.suggestion?.playerID != ownerID else {
                throw JournalCloudError.conflict
            }
        }
    }
}

/// Only selections live in the draft. Neither opening the sheet nor editing an
/// address resolves a participant or grants access.
struct InvitationDraft {
    struct Selection {
        let playerID: UUID
        let connection: OwnerConnection?
        var email = ""
        var viewOnly = false
    }

    var players: [UUID: Selection] = [:] // keyed by score entry, not name or position
    var viewers = InvitationGroup()
    var count: Int { players.count + viewers.guests.count }

    mutating func toggle(_ entry: Entry, connections: [UUID: OwnerConnection]) {
        if players.removeValue(forKey: entry.id) == nil {
            players[entry.id] = Selection(playerID: entry.playerID, connection: connections[entry.playerID])
        }
    }

    @MainActor func review(session: GameSession, journal: JournalStore, existing: OwnedSessionShare?,
                           connections: [UUID: OwnerConnection], includePhotos: Bool) throws -> InvitationReview {
        var group = existing?.group ?? InvitationGroup()
        let previousCount = group.guests.count
        var targets: [UUID: OwnerConnection] = [:]
        for entry in session.entries {
            guard let selected = players[entry.id] else { continue }
            guard entry.playerID != journal.me.id, selected.playerID == entry.playerID else {
                throw JournalCloudError.conflict
            }
            if let link = selected.connection {
                guard link.invitation(in: session)?.entryID == entry.id,
                      connections[entry.playerID] == link else { throw JournalCloudError.conflict }
                try group.addConnected(entry.playerID, label: journal.playerLabel(entry.playerID))
            } else {
                try group.add(selected.email)
            }
            guard let guest = group.guests.last else { throw JournalCloudError.conflict }
            targets[guest.id] = selected.connection
            if !selected.viewOnly {
                try group.suggest(entry, to: guest, session: session, ownerID: journal.me.id)
            }
        }
        for guest in viewers.guests {
            guard let email = guest.email else { throw JournalCloudError.conflict }
            try group.add(email)
        }
        guard count > 0, group.guests.count == previousCount + count else { throw JournalCloudError.conflict }
        try group.validate(session: session, ownerID: journal.me.id)
        return InvitationReview(session: session, recap: SharedSessionRecap(session: session, playerName: journal.name),
                                previous: existing, group: group, targets: targets,
                                includePhotos: existing?.includesPhotos ?? (includePhotos && !session.photos.isEmpty))
    }
}

struct InvitationReview {
    let session: GameSession
    let recap: SharedSessionRecap
    let previous: OwnedSessionShare?
    let group: InvitationGroup
    let targets: [UUID: OwnerConnection] // transient, never encoded in the roster
    let includePhotos: Bool

    var additions: ArraySlice<InvitationGroup.Guest> { group.guests.dropFirst(previous?.group?.guests.count ?? 0) }
}
