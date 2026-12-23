import CloudKit
import Observation

struct InboxInvitation: Identifiable, Equatable {
    let address: InvitationAddress
    let url: URL
    let recapID: String
    let date: Date
    let sender: String?

    var id: String { address.id }
}

struct InboxSnapshot {
    var invitations: [InboxInvitation] = []
    var incomplete = false
    var deliveries: [String: PlayerRequestDelivery] = [:]
}

@MainActor protocol InboxTransport {
    func account() async throws -> CKRecord.ID
    func invitations(account: CKRecord.ID) async throws -> InboxSnapshot
    func resolve(_ item: InboxInvitation, account: CKRecord.ID) async throws -> SessionInvitation
    func verifyRecap(_ item: ReceivedSession, account: CKRecord.ID) async throws -> ReceivedSession
    func received(previous: [ReceivedSession], account: CKRecord.ID) async throws -> [ReceivedSession]
    func answerConnection(_ expected: GuestConnection, connect: Bool, account: CKRecord.ID) async throws
    func changeRequest(in session: ReceivedSession, offer: UUID?, account: CKRecord.ID) async throws -> ReceivedSession
    func playerRequests(_ deliveries: [String: PlayerRequestDelivery], owned: CloudKitSessionSharing.OwnerInvitations,
                        journal: JournalStore, account: CKRecord.ID) async throws -> [PlayerRequest]
    func answerRequest(_ request: PlayerRequest, approve: Bool, journal: JournalStore,
                       account: CKRecord.ID) async throws
}

@MainActor @Observable final class SessionInbox {
    enum Status { case checking, ready, signedOut, retry, withdrawn }
    private(set) var pending: [InboxInvitation] = []
    private(set) var status: Status = .checking
    private(set) var deliveries: [String: PlayerRequestDelivery] = [:]
    private var opened: Set<String>
    private let readURL: URL?
    private var revision = 0

    // Pin an Inbox suggestion to the first nomination actually shown. A later
    // session can't replace a revoked or dismissed suggestion. Manual actions
    // still use every eligible nomination.
    private enum Suggestion: Codable, Equatable {
        case presented(UUID)
        case handled
    }
    private var suggestions: [String: Suggestion]
    private let suggestionsURL: URL?

    init(readURL: URL?) {
        self.readURL = readURL
        suggestionsURL = readURL?.appendingPathExtension("suggestions")
        suggestions = suggestionsURL.flatMap { try? JSONDecoder().decode([String: Suggestion].self, from: Data(contentsOf: $0)) } ?? [:]
        opened = readURL.flatMap { try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: $0)) } ?? []
    }

    var unreadCount: Int { pending.filter(isUnread).count }
    func isNewRecap(_ item: ReceivedSession) -> Bool { item.feed != nil && !opened.contains(item.id) }
    func isUnread(_ item: PlayerRequest) -> Bool { !opened.contains(item.id) }
    func isUnread(_ item: InboxInvitation) -> Bool { !opened.contains(item.id) }

    // Preserve the existing sent-date order within both groups.
    var invitationsForReview: [InboxInvitation] {
        pending.filter(isUnread) + pending.filter { !isUnread($0) }
    }

    func markRead(_ id: String) {
        // The key includes the container, both accounts and the specific
        // share. A fresh invitation to the same game starts unread.
        guard opened.insert(id).inserted, let readURL else { return }
        try? JSONEncoder().encode(opened).write(to: readURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func canSuggest(_ nomination: UUID, for key: String) -> Bool {
        suggestions[key] == nil || suggestions[key] == .presented(nomination)
    }

    func presented(_ nomination: UUID, for key: String) {
        guard suggestions[key] == nil else { return }
        suggestions[key] = .presented(nomination)
        persistSuggestions()
    }

    func handled(_ keys: Set<String>) {
        let changed = keys.filter { suggestions[$0] != .handled }
        guard !changed.isEmpty else { return }
        for key in changed { suggestions[key] = .handled }
        persistSuggestions()
    }

    private func persistSuggestions() {
        guard let suggestionsURL else { return }
        try? JSONEncoder().encode(suggestions).write(to: suggestionsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func reset(_ next: Status) {
        revision += 1
        pending = []
        deliveries = [:]
        status = next
    }

    func refresh(using transport: InboxTransport, account: CKRecord.ID, accepted: () -> Set<String>) async throws {
        let start = revision
        do {
            let incoming = try await transport.invitations(account: account)
            guard start == revision, !Task.isCancelled else { return }
            let addressed = incoming.deliveries.filter { id, message in
                message.address.id == id && message.address.recipient == account.recordName
            }
            if deliveries != addressed { deliveries = addressed }
            let seen = accepted()
            let eligible = incoming.invitations.filter { $0.address.recipient == account.recordName && !seen.contains($0.recapID) }
            let unique = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let sorted = unique.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
            let withdrawn = pending.contains { unique[$0.id] == nil && !seen.contains($0.recapID) }
            if sorted != pending { pending = sorted }
            status = incoming.incomplete ? .retry : (withdrawn ? .withdrawn : .ready)
        } catch {
            guard start == revision else { return }
            reset(.retry)
            if Self.accountLost(error) { throw error }
        }
    }

    func accepted(_ ids: Set<String>) {
        guard pending.contains(where: { ids.contains($0.recapID) }) else { return }
        revision += 1
        pending.removeAll { ids.contains($0.recapID) }
    }

    func failed(_ error: Error, invitationID: String? = nil) {
        revision += 1
        if Self.accessEnded(error) {
            pending.removeAll { $0.id == invitationID }
            status = .withdrawn
        } else {
            status = .retry
        }
    }

    static func accessEnded(_ error: Error) -> Bool {
        CloudKitSessionSharing.accessLost(error) || (error as? JournalCloudError) == .invalidRecord ||
            (error as? CKError)?.code == .participantMayNeedVerification
    }

    static func accountLost(_ error: Error) -> Bool {
        (error as? CKError)?.code == .notAuthenticated || (error as? JournalCloudError) == .accountChanged ||
            (error as? JournalCloudError) == .signedOut
    }
}
