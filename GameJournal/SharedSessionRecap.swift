import CryptoKit
import Foundation

/// The entire application payload of a shared root. It has no journal or player identifiers.
struct SharedSessionRecap: Codable, Equatable {
    struct PlayerScore: Codable, Equatable {
        let displayName: String
        let score: String?
        let isWinner: Bool
    }

    // The owner keeps the stable entry and player IDs in the private source record.
    // This row is only meaningful within the current version of this recap.
    struct Proposal: Codable, Equatable {
        let id: UUID
        let row: Int
        let recipient: String
    }

    // A separate, invitation-only CloudKit share. The saved player and account
    // binding stay in the owner's private source, outside both hierarchies.
    struct ConnectionOffer: Codable, Equatable {
        let id: UUID
        let url: URL
    }

    /// Per-invitation row offers. The owner rotates an offer when the row
    /// stops being available. No account or saved player IDs enter the recap.
    struct Matches: Codable, Equatable {
        struct Answer: Codable, Equatable {
            let requestID: UUID
            let rowToken: String?
            let proposalID: UUID?
        }

        var offers: [String: UUID] = [:]
        var answers: [String: Answer] = [:]
    }

    var matches: Matches?
    var proposal: Proposal?
    var connectionOffer: ConnectionOffer?
    var automaticOffer: ConnectionOffer?
    // Opaque acknowledgment of one guest request. Only the addressed
    // participant can match it to a request and tell which answer it carries.
    var connectionReceipt: String?
    let game: String
    let day: Date
    let players: [PlayerScore]

    // Columns follow players. Never transmit category IDs or inactive editor fields.
    struct Category: Codable, Equatable {
        let name: String
        let points: [Int?]

        static func rows(for session: GameSession) -> [Category]? {
            guard session.scoreFormat == .breakdown, !session.scoreCategories.isEmpty else { return nil }
            return session.scoreCategories.map { category in
                Category(name: category.name, points: session.entries.map { entry in
                    guard case .points(let value) = entry.subtotal(for: category.id) else { return nil }
                    return value
                })
            }
        }
    }

    private(set) var breakdown: [Category]?

    // Refreshes must not disclose categories to an existing totals-only recipient.
    func updating(_ previous: SharedSessionRecap?) -> Self {
        guard let previous, previous.breakdown == nil else { return self }
        var copy = self
        copy.breakdown = nil
        return copy
    }
    // Opaque tokens in score order. Legacy recaps remain readable without them.
    var rowIDs: [String]?
    // Random, share-specific child keys in gallery order. Absent on legacy and private galleries.
    var photoIDs: [UUID]?

    func date(in calendar: Calendar) -> Date? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        return local.date(from: utc.dateComponents([.year, .month, .day], from: day))
    }

    var winnerCount: Int { players.filter(\.isWinner).count }
    var dateLabel: String {
        var format = Date.FormatStyle.dateTime.month(.wide).day().year()
        format.timeZone = .gmt
        return day.formatted(format)
    }

    init(session: GameSession, playerName: (UUID) -> String, timeZone: TimeZone = .current, keepingDay: Date? = nil) {
        breakdown = Category.rows(for: session)
        game = session.game
        // Store a calendar day at midnight UTC so recipients in other time zones see the same date.
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = timeZone
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = .gmt
        let components = localCalendar.dateComponents([.year, .month, .day], from: session.date)
        day = keepingDay ?? utcCalendar.date(from: components) ?? utcCalendar.startOfDay(for: session.date)
        players = session.entries.map { entry in
            PlayerScore(displayName: playerName(entry.playerID), score: session.finalScore(for: entry), isWinner: entry.isWinner)
        }
    }
}

/// A row has two scopes. The shared token follows an entry within one invitation.
/// The private journal key also binds it to the receiving account and share.
struct SharedPlayerLinks {
    let proposedRow: Int?
    let keys: [Int: String]
    let players: [Int: UUID]

    init(id: String, recap: SharedSessionRecap, journal: JournalData) {
        proposedRow = recap.proposal?.row
        var keys: [Int: String] = [:]
        if let rows = recap.rowIDs, rows.count == recap.players.count, Set(rows).count == rows.count {
            for (index, token) in rows.enumerated() where index != recap.proposal?.row && !token.isEmpty {
                let digest = SHA256.hash(data: Data("\(id)\u{0}\(token)".utf8))
                keys[index] = digest.map { String(format: "%02x", $0) }.joined()
            }
        }
        self.keys = keys
        players = keys.compactMapValues { journal.sharedPlayerLinks?[$0] }
    }

    func companions(in journal: JournalData) -> Set<UUID> {
        Set(players.values).intersection(journal.players.lazy.filter { !$0.isMe }.map(\.id))
    }
}

enum SharedPlayerSelection: Equatable {
    case existing(Player)
    case create(String)
    case remove
}

/// Only the recipient's private database sees the answer. Neither results nor
/// identities are copied here. Each answer is tied to a particular proposal.
struct ParticipationChoice: Codable, Equatable {
    let proposalID: UUID
    let included: Bool
    let reviewedMatches: Set<String>
}

struct SharedParticipation: Equatable {
    let proposal: SharedSessionRecap.Proposal
    let player: SharedSessionRecap.PlayerScore
    let play: SharedPlay
    let choice: ParticipationChoice?
    let matches: Set<String>

    init?(id: String, recap: SharedSessionRecap, answer: ParticipationChoice?, journal: JournalData, calendar: Calendar) {
        guard let proposal = recap.proposal, recap.players.indices.contains(proposal.row),
              let date = recap.date(in: calendar) else { return nil }
        let key = JournalData.gameTitleKey(recap.game)
        guard !key.isEmpty else { return nil }
        self.proposal = proposal
        let player = recap.players[proposal.row]
        self.player = player
        play = SharedPlay(id: id, game: recap.game, date: date, playerCount: recap.players.count,
                          winnerCount: recap.winnerCount, won: player.isWinner)
        choice = answer?.proposalID == proposal.id ? answer : nil
        // Hash each candidate in the scope of this invitation. A later import
        // or an owner correction can introduce a match that hasn't been reviewed.
        matches = Set(journal.sessions.compactMap { session in
            guard calendar.isDate(session.date, inSameDayAs: date),
                  JournalData.gameTitleKey(session.game) == key else { return nil }
            return Data(SHA256.hash(data: Data((id + session.id.uuidString).utf8))).base64EncodedString()
        })
    }

    var isCounted: Bool {
        guard let choice, choice.included else { return false }
        return matches.isSubset(of: choice.reviewedMatches)
    }

    func answer(including: Bool) -> ParticipationChoice {
        // Another device may already have reviewed a different local journal.
        let reviewed = matches.union(choice?.reviewedMatches ?? [])
        return ParticipationChoice(proposalID: proposal.id, included: including, reviewedMatches: including ? reviewed : [])
    }
}

/// List-only projection. A received recap never acquires a journal or player identity.
enum SessionListItem: Identifiable {
    case logged(GameSession)
    case shared(id: String, recap: SharedSessionRecap, date: Date)

    var id: String {
        switch self {
        case .logged(let session): session.id.uuidString
        case .shared(let id, _, _): "shared-\(id)"
        }
    }

    var game: String {
        switch self {
        case .logged(let session): session.game
        case .shared(_, let recap, _): recap.game
        }
    }

    var date: Date {
        switch self {
        case .logged(let session): session.date
        case .shared(_, _, let date): date
        }
    }

    var playerCount: Int {
        switch self {
        case .logged(let session): session.entries.count
        case .shared(_, let recap, _): recap.players.count
        }
    }

    var loggedSession: GameSession? {
        if case .logged(let session) = self { return session }
        return nil
    }
}

extension SessionFilters {
    func listItems(in journal: JournalData, shared: [(id: String, recap: SharedSessionRecap)],
                   calendar: Calendar, now: Date = .now, confirmed: [SharedPlay] = []) -> [SessionListItem] {
        let logged = sessions(in: journal, calendar: calendar, now: now).map(SessionListItem.logged)
        guard !shared.isEmpty else { return logged }
        if let playerID, playerID != journal.players.first(where: \.isMe)?.id { return logged }
        let eligible = Set(confirmed.filter { outcome == nil || outcome == $0.outcome }.map(\.id))
        let key = gameTitle.map(JournalData.gameTitleKey)
        let dates = playDate?.dates(through: now, calendar: calendar)
        let received = shared.compactMap { id, recap -> SessionListItem? in
            if (outcome != nil || playerID != nil) && !eligible.contains(id) { return nil }
            if let key, key != JournalData.gameTitleKey(recap.game) { return nil }
            guard let date = recap.date(in: calendar) else { return nil }
            if let dates, !dates.includesDay(of: date, calendar: calendar) { return nil }
            return .shared(id: id, recap: recap, date: date)
        }
        return (logged + received).sorted { $0.date > $1.date }
    }
}

/// Stores only account-and-share keys supplied by the sharing service.
struct SharedSessionRemovals {
    private let url: URL
    private var keys: Set<String>

    init(url: URL) {
        self.url = url
        keys = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? []
    }

    func contains(_ key: String) -> Bool { keys.contains(key) }

    mutating func removeFromView(_ key: String) throws {
        var next = keys
        next.insert(key)
        try persist(next)
    }

    mutating func restoreToView(_ key: String) throws {
        var next = keys
        guard next.remove(key) != nil else { return }
        try persist(next)
    }

    private mutating func persist(_ next: Set<String>) throws {
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        keys = next
    }
}
