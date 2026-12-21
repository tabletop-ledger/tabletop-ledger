import Foundation
let me = Player(name: "Me", isMe: true)
let friend = Player(name: "Alex")
let both = GameSession(game: "Tie", entries: [Entry(playerID: me.id, isWinner: true), Entry(playerID: friend.id, isWinner: true)])
let loss = GameSession(game: "Loss", entries: [Entry(playerID: me.id), Entry(playerID: friend.id, isWinner: true)])
let undecided = GameSession(game: "No result", entries: [Entry(playerID: me.id), Entry(playerID: friend.id)])
let stats = PlayerStats.calculate(me.id, sessions: [both, loss, undecided])
assert(stats.played == 3 && stats.wins == 1 && stats.decided == 2 && stats.rate == "50%")
assert(PlayerStats.calculate(friend.id, sessions: [both, loss]).rate == "100%")
assert(PlayerStats.calculate(me.id, sessions: [undecided]).rate == "—")
var withPhoto = both
try withPhoto.appendPhoto(Data([0xFF, 0xD8, 0xFF, 0xE0]))
try withPhoto.appendPhoto(Data([0xFF, 0xD8, 0xFF, 0xE1]))
let journal = JournalData(players: [me, friend], sessions: [withPhoto, loss, undecided])
let data = try JSONEncoder().encode(journal)
let roundtrip = try JSONDecoder().decode(JournalData.self, from: data)
assert(roundtrip.sessions == journal.sessions && roundtrip.players == journal.players)
assert(roundtrip.sessions[0].photos == withPhoto.photos)
let scratchPath = CommandLine.arguments.dropFirst().first ?? NSTemporaryDirectory()
let url = URL(fileURLWithPath: scratchPath, isDirectory: true).appendingPathComponent(UUID().uuidString)
try data.write(to: url, options: .atomic)
let disk = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
assert(disk.sessions[0].photos == withPhoto.photos)
assert(disk.sessions[0].coverPhotoID == nil && disk.sessions[0].coverPhoto == withPhoto.photos.first)
try FileManager.default.removeItem(at: url)
var fullGallery = withPhoto
for index in fullGallery.photos.count..<SessionPhoto.limit { try fullGallery.appendPhoto(Data([UInt8(index)])) }
assert(fullGallery.photos.map(\.position) == Array(1...SessionPhoto.limit))
assert(Set(fullGallery.photos.map(\.id)).count == SessionPhoto.limit)
do {
    try fullGallery.appendPhoto(Data([0xFF]))
    assertionFailure("An over-capacity append should fail")
} catch SessionPhotoError.limit {}
assert(fullGallery.photos.count == SessionPhoto.limit)
let orderedPhotos = fullGallery.photos
for photo in orderedPhotos {
    fullGallery.coverPhotoID = photo.id
    assert(fullGallery.coverPhoto == photo && fullGallery.primaryPhoto == photo.data)
    assert(fullGallery.photos == orderedPhotos)
}
assert(fullGallery.playAgainDraft().coverPhotoID == nil)
fullGallery.coverPhotoID = UUID()
assert(fullGallery.coverPhoto == orderedPhotos.first)
assert(fullGallery.withoutPhotos.primaryPhoto == nil)
do {
    var empty = GameSession()
    try empty.appendPhoto(Data(repeating: 0, count: SessionPhoto.maxBytes + 1))
    assertionFailure("An oversized image should fail")
} catch SessionPhotoError.invalid {}
print("PASS: photo bytes, order, IDs and limits, atomic disk read/write, player statistics, JSON round-trip")

func testGalleryPaging() {
    let photos = (1...3).map { SessionPhoto(position: $0, data: Data([UInt8($0)])) }
    let empty = SessionPhotoPage(photos: [], selected: photos[0].id)
    assert(empty.number == 0 && !empty.showsControls && empty.previousID == nil && empty.nextID == nil)
    let single = SessionPhotoPage(photos: [photos[0]], selected: photos[0].id)
    assert(single.number == 1 && !single.showsControls && single.previousID == nil && single.nextID == nil)

    let first = SessionPhotoPage(photos: photos, selected: photos[0].id)
    let middle = SessionPhotoPage(photos: photos, selected: photos[1].id)
    let last = SessionPhotoPage(photos: photos, selected: photos[2].id)
    assert(first.showsControls && first.number == 1 && first.previousID == nil && first.nextID == photos[1].id)
    assert(middle.showsControls && middle.number == 2 && middle.previousID == photos[0].id && middle.nextID == photos[2].id)
    assert(last.showsControls && last.number == 3 && last.previousID == photos[1].id && last.nextID == nil)
}
testGalleryPaging()
print("PASS: gallery controls, page numbers and adjacent photo IDs for zero, one and many photos")

func testGameTitleGroups() {
    let recent = Date(timeIntervalSince1970: 1_700_000_000)
    let earlier = recent.addingTimeInterval(-86_400)
    let first = GameSession(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                            game: "\n Fable\u{00a0}\tFoundry  ", date: recent, entries: both.entries)
    let tied = GameSession(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                           game: "FABLE FOUNDRY", date: recent, entries: loss.entries)
    let third = GameSession(game: "fable     foundry", date: earlier,
                            entries: [Entry(playerID: me.id, isWinner: true)])
    let guest = GameSession(game: "Fable Foundry", date: earlier.addingTimeInterval(-1),
                            entries: [Entry(playerID: friend.id, isWinner: true)])
    let noResult = GameSession(game: "Archipelago Maze", entries: undecided.entries)
    let zeroWins = GameSession(game: "Velvet Spire", entries: loss.entries)
    let blank = GameSession(game: " \n\t ", entries: both.entries)
    let sessions = [blank, zeroWins, tied, guest, first, noResult, third]

    let games = GameTitleGroup.all(in: sessions, playerID: me.id)
    assert(games.map(\.title) == ["Archipelago Maze", "Fable Foundry", "Velvet Spire"])
    assert(games.map(\.id) == ["archipelago maze", "fable foundry", "velvet spire"])
    assert(games.map { $0.stats.rate } == ["—", "67%", "0%"])
    let fable = games[1]
    assert(fable.sessions == [first, tied, third, guest])
    assert(fable.stats.played == 3 && fable.stats.decided == 3 && fable.stats.wins == 2)
    assert(GameTitleGroup.find(fable.id, in: sessions, playerID: me.id)?.sessions == fable.sessions)
    assert(GameTitleGroup.find(fable.id, in: [guest], playerID: me.id)?.stats.rate == "—")
    assert(GameTitleGroup.find(fable.id, in: [noResult, zeroWins], playerID: me.id) == nil)
    assert(GameTitleGroup.all(in: [], playerID: me.id).isEmpty)
    assert(GameTitleGroup.all(in: [blank], playerID: me.id).isEmpty)
}

testGameTitleGroups()
print("PASS: normalized titles, title and session ordering, group totals and rates, missing history, empty ledger")

let buildings = ScoreCategory(name: "Buildings")
let milestones = ScoreCategory(name: "Milestones")
let penalties = ScoreCategory(name: "Penalties")
var breakdown = GameSession(
    entries: [Entry(playerID: me.id, score: "2nd", isWinner: true)],
    scoreFormat: .breakdown,
    scoreCategories: [buildings, milestones, penalties]
)
assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Every subtotal is blank")
assert(breakdown.entries[0].subtotal(for: buildings.id) == .blank, "An unset subtotal is blank")
for blank in ["", " \t\n"] {
    breakdown.entries[0].subtotals[buildings.id] = blank
    assert(breakdown.entries[0].subtotal(for: buildings.id) == .blank)
    assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Blank input does not score zero")
}
breakdown.entries[0].subtotals[buildings.id] = "0"
assert(breakdown.breakdownTotal(for: breakdown.entries[0]) == 0, "Explicit zero is a score")
breakdown.entries[0].subtotals = [buildings.id: "4", penalties.id: "−4"]
assert(breakdown.finalScore(for: breakdown.entries[0]) == "0", "Entered subtotals sum to zero")
breakdown.entries[0].subtotals = [buildings.id: " 36 ", milestones.id: "+0", penalties.id: "-4"]
assert(breakdown.finalScore(for: breakdown.entries[0]) == "32", "Signed subtotals add up")
for invalid in ["-", "1.5", "text", "\(Int.max)0"] {
    breakdown.entries[0].subtotals[penalties.id] = invalid
    assert(breakdown.entries[0].subtotal(for: penalties.id) == .invalid)
    assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Invalid subtotal masks the total")
    assert(breakdown.blockingSubtotal == SubtotalField(entryID: breakdown.entries[0].id, categoryID: penalties.id))
}
breakdown.entries[0].subtotals = [buildings.id: String(Int.max), milestones.id: "1", penalties.id: "-1"]
assert(breakdown.breakdownTotal(for: breakdown.entries[0]) == Decimal(Int.max), "Totals avoid intermediate overflow")
breakdown.entries[0].subtotals = [buildings.id: "36", milestones.id: "0", penalties.id: "-4"]
breakdown.scoreFormat = .single
assert(breakdown.finalScore(for: breakdown.entries[0]) == "2nd", "Single scores keep their original text")
breakdown.scoreFormat = .breakdown
breakdown.scoreCategories[0].name = "Structures"
assert(breakdown.finalScore(for: breakdown.entries[0]) == "32", "Renaming keeps the subtotal")
breakdown.removeScoreCategory(penalties.id)
assert(breakdown.entries[0].subtotals[penalties.id] == nil)
assert(breakdown.finalScore(for: breakdown.entries[0]) == "36", "Removal recomputes the total")
assert(breakdown.entries[0].isWinner, "Score changes keep the selected winner")
print("PASS: score parsing, blank and zero totals, signed sums, overflow, format switching, category rename and removal")

func testSharedSessionRecap() throws {
    let category = ScoreCategory(name: "Base")
    let penalty = ScoreCategory(name: "Penalty")
    let blankPlayer = Player(name: "Synthetic third player")
    let date = Date(timeIntervalSince1970: 1_704_078_000) // 2024-01-01 03:00 UTC
    let session = GameSession(
        game: "Synthetic shared game", date: date,
        entries: [Entry(playerID: friend.id, score: "Synthetic old score", isWinner: true, subtotals: [category.id: "29", penalty.id: "-2"]),
                  Entry(playerID: me.id, isWinner: true, subtotals: [category.id: "0"]),
                  Entry(playerID: blankPlayer.id)],
        rating: 4, notes: "Synthetic private note", photos: [SessionPhoto(data: Data([12, 13]))],
        scoreFormat: .breakdown, scoreCategories: [category, penalty]
    )
    let names = [me.id: me.name, friend.id: friend.name, blankPlayer.id: blankPlayer.name]
    let recap = SharedSessionRecap(session: session, playerName: { names[$0] ?? "Unknown player" },
                                  timeZone: TimeZone(secondsFromGMT: -8 * 3600)!)
    assert(recap.day == Date(timeIntervalSince1970: 1_703_980_800), "The owner selected December 31")
    assert(recap.players.map(\.displayName) == [friend.name, me.name, blankPlayer.name])
    assert(recap.players.map(\.score) == ["27", "0", nil] && recap.winnerCount == 2)

    let payload = try JSONEncoder().encode(recap)
    let decoded = try JSONDecoder().decode(SharedSessionRecap.self, from: payload)
    assert(decoded == recap)
    let object = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
    assert(Set(object.keys) == ["game", "day", "players", "breakdown"])
    assert(decoded.breakdown == [.init(name: "Base", points: [29, 0, nil]),
                                 .init(name: "Penalty", points: [-2, nil, nil])])
    var legacy = object
    legacy.removeValue(forKey: "breakdown")
    let old = try JSONDecoder().decode(SharedSessionRecap.self, from: JSONSerialization.data(withJSONObject: legacy))
    assert(old.breakdown == nil && old.players == recap.players)
    assert(recap.updating(old) == old)
    assert(recap.updating(nil) == recap && recap.updating(decoded) == recap)
    var single = session
    single.scoreFormat = .single
    assert(SharedSessionRecap(session: single, playerName: { _ in "Player" }).breakdown == nil)
    assert(!String(decoding: payload, as: UTF8.self).contains(category.id.uuidString))
    let rows = object["players"] as! [[String: Any]]
    assert(Set(rows[0].keys) == ["displayName", "score", "isWinner"])
    assert(Set(rows[2].keys) == ["displayName", "isWinner"])
    assert(!String(decoding: payload, as: UTF8.self).contains("Synthetic private"))
}

try testSharedSessionRecap()
print("PASS: shared recap date, saved order, displayed breakdown totals, blank scores, winner flags and payload allowlist")

func testSubtotalValidationOrder() {
    var draft = GameSession(entries: [
        Entry(playerID: me.id, score: "17", subtotals: [penalties.id: "-"]),
        Entry(playerID: friend.id, subtotals: [buildings.id: "1.5", penalties.id: "text"])
    ], scoreCategories: [buildings, penalties])
    assert(draft.blockingSubtotal == nil, "Inactive subtotals do not block a single score")
    draft.scoreFormat = .breakdown
    assert(draft.blockingSubtotal == SubtotalField(entryID: draft.entries[0].id, categoryID: penalties.id))
    draft.entries[0].subtotals[penalties.id] = "-4"
    assert(draft.blockingSubtotal == SubtotalField(entryID: draft.entries[1].id, categoryID: buildings.id))
    draft.removeScoreCategory(buildings.id)
    assert(draft.blockingSubtotal == SubtotalField(entryID: draft.entries[1].id, categoryID: penalties.id))
    draft.entries[1].subtotals[penalties.id] = nil
    assert(draft.blockingSubtotal == nil && draft.finalScore(for: draft.entries[1]) == nil)
    draft.removeScoreCategory(penalties.id)
    assert(draft.scoreCategories.isEmpty && draft.entries.allSatisfy { $0.subtotals.isEmpty })
    assert(draft.entries.allSatisfy { draft.finalScore(for: $0) == nil })
    draft.scoreFormat = .single
    assert(draft.finalScore(for: draft.entries[0]) == "17")
}
testSubtotalValidationOrder()
print("PASS: invalid fields follow player and category order, correction, clearing and last-category removal")

let scoringReplay = breakdown.playAgainDraft()
assert(scoringReplay.scoreFormat == .single && scoringReplay.scoreCategories.isEmpty, "Replay starts with the default scoring format")
assert(scoringReplay.entries.map(\.playerID) == breakdown.entries.map(\.playerID), "Replay keeps the players")
assert(scoringReplay.entries.allSatisfy { $0.score.isEmpty && $0.subtotals.isEmpty && !$0.isWinner }, "Replay clears both kinds of scores and the winner")
assert(breakdown.finalScore(for: breakdown.entries[0]) == "36", "Replay leaves the source breakdown intact")
print("PASS: Play Again from a scored breakdown creates a draft with fresh scoring")

let older = Date(timeIntervalSince1970: 1)
let tied = Date(timeIntervalSince1970: 2)
let newest = Date(timeIntervalSince1970: 3)
let history = [
    GameSession(game: "north star", date: older),
    GameSession(game: "Hillstar Station", date: tied),
    GameSession(game: "Starfall Ferry", date: tied),
    GameSession(game: "Starlight Woods", date: older),
    GameSession(game: "\t\n ", date: newest),
    GameSession(game: "  North Star \n", date: newest),
    GameSession(game: "Cloud Orchard", date: newest),
    GameSession(game: "hillstar station", date: tied)
]
assert(GameSession.recentTitles(in: history, matching: " \n").map(\.name) ==
       ["  North Star \n", "Cloud Orchard", "Hillstar Station"])
assert(GameSession.recentTitles(in: history, matching: " StAr\t").map(\.name) ==
       ["  North Star \n", "Hillstar Station", "Starfall Ferry"])
assert(GameSession.recentTitles(in: history, matching: "NORTH STAR").map(\.name) == ["  North Star \n"])
assert(GameSession.recentTitles(in: history, matching: "hillstar").map(\.name) == ["Hillstar Station"])
assert(GameSession.recentTitles(in: history, matching: "unplayed game").isEmpty)
assert(GameSession.recentTitles(in: [], matching: "").isEmpty)
print("PASS: recent title substring and empty-query matching, original spelling, stable date order, deduplication, limit, empty and unmatched history")

func testPlayerSearch() {
    let first = Player(name: "Éta Rill")
    let second = Player(name: "  éta Rill ")
    let third = Player(name: "Raven Bend")
    let fourth = Player(name: "Fern Thicket")
    let fifth = Player(name: "Willow Vale")
    let roster = [me, first, second, third, fourth, fifth]
    let draftOnly = Player(name: "Indigo Bay")
    var players = [draftOnly] + roster
    var search = PlayerSearch()
    let contact = PlayerSearch.Contact(id: "rill-contact", name: "Éta Rill")
    let otherContact = PlayerSearch.Contact(id: "ivy-contact", name: "Ivy Rill")

    let suggestions = search.matches(query: " \t", players: players, journalPlayers: roster,
                                     inGame: [me.id], contacts: [contact])
    assert(suggestions.map(\.id) == [.player(first.id), .player(second.id), .player(third.id)])
    assert(suggestions.map(\.name) == ["Éta Rill (1)", "éta Rill (2)", "Raven Bend"])

    let loading = search.matches(query: "  tA ri\n", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: nil)
    assert(loading.map(\.id) == [.player(first.id), .player(second.id)])
    assert(loading.map(\.isInGame) == [true, false])
    let matches = search.matches(query: "  tA ri\n", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: [contact, otherContact])
    assert(matches.map(\.id) == [.player(first.id), .player(second.id), .contact(contact.id), .create],
           "Offer Create alongside partial matches from both sources")
    assert(matches.map(\.isInGame) == [true, false, false, false])
    assert(search.player(for: matches[1], in: players) == second)

    let exactContact = search.matches(query: " Ivy rill ", players: players, journalPlayers: roster,
                                       inGame: [], contacts: [otherContact])
    assert(exactContact.map(\.id) == [.contact(otherContact.id)])

    let selectedContact = search.player(for: matches[2], in: players)
    assert(selectedContact.name == contact.name && !players.contains(selectedContact))
    players.append(selectedContact)
    let seated = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                inGame: [first.id, selectedContact.id], contacts: [contact])
    assert(seated.map(\.id) == [.player(first.id), .player(second.id), .contact(contact.id)])
    assert(seated.map(\.isInGame) == [true, false, true])
    assert(seated.last?.name == "Éta Rill (3)")
    let removed = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: [contact])
    assert(removed.last?.isInGame == false)
    assert(search.player(for: removed[2], in: players) == selectedContact)
    let unavailable = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                      inGame: [first.id], contacts: [])
    assert(unavailable.map(\.id) == [.player(first.id), .player(second.id), .player(selectedContact.id)])

    let unmatched = search.matches(query: "Saffron Bend", players: players, journalPlayers: roster,
                                   inGame: [], contacts: nil)
    assert(unmatched.isEmpty, "Wait for both sources before offering Create")
    let create = search.matches(query: " \t Saffron Bend  \n", players: players, journalPlayers: roster,
                                inGame: [], contacts: [])
    assert(create.map(\.id) == [.create])
    assert(search.player(for: create[0], in: players).name == "Saffron Bend")
    let onlyInGame = search.matches(query: "Fern Thicket", players: players, journalPlayers: roster,
                                    inGame: [fourth.id], contacts: [])
    assert(onlyInGame.map(\.id) == [.player(fourth.id)] && onlyInGame.first?.isInGame == true)
    let partialInGame = search.matches(query: " Fern ", players: players, journalPlayers: roster,
                                       inGame: [fourth.id], contacts: [])
    assert(partialInGame.map(\.id) == [.player(fourth.id), .create])
    assert(partialInGame.map(\.isInGame) == [true, false])
    let newPlayer = search.player(for: partialInGame[1], in: players)
    assert(newPlayer.name == "Fern" && newPlayer.id != fourth.id)
}

testPlayerSearch()
print("PASS: player suggestions, localized search, duplicate names, Contacts identity, pending results, and Create with partial matches")

func testPlayerSearchResultLimit() {
    let roster = (1...7).map { Player(name: "Aster Player \($0)") }
    let contacts = (1...4).map { PlayerSearch.Contact(id: "aster-\($0)", name: "Aster Contact \($0)") }
    let search = PlayerSearch()
    let loading = search.matches(query: "aster", players: roster, journalPlayers: roster,
                                 inGame: [], contacts: nil)
    assert(loading.map(\.id) == roster.prefix(5).map { .player($0.id) })

    let mixedRoster = Array(roster.prefix(3))
    let mixed = search.matches(query: "aster", players: mixedRoster, journalPlayers: mixedRoster,
                               inGame: [], contacts: contacts)
    assert(mixed.map(\.id) == mixedRoster.map { .player($0.id) } + [.contact(contacts[0].id), .create],
           "Player, Contacts, and Create rows share the five-result limit")

    let exactContact = PlayerSearch.Contact(id: "aster-exact", name: "Aster")
    let exact = search.matches(query: "aster", players: roster, journalPlayers: roster,
                               inGame: [], contacts: contacts + [exactContact])
    assert(exact.map(\.id) == [.contact(exactContact.id)] + roster.prefix(4).map { .player($0.id) },
           "An exact name stays visible when partial matches fill the list")
}

func testPlayerSearchSharedIdentity() {
    let player = Player(name: "Mára Vale")
    let roster = [player]
    let contact = PlayerSearch.Contact(id: "mara-contact", name: " MARA VALE ")
    var search = PlayerSearch()
    let recent = search.matches(query: "", players: roster, journalPlayers: roster, inGame: [], contacts: nil)
    assert(recent.map(\.id) == [.player(player.id)])
    let pickedRecent = search.player(for: recent[0], in: roster)
    let seatedFromRecent = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                          inGame: [pickedRecent.id], contacts: [contact])
    let sharedIDs: [PlayerSearch.Match.ID] = [.player(player.id), .contact(contact.id)]
    assert(seatedFromRecent.map(\.id) == sharedIDs && seatedFromRecent.map(\.isInGame) == [true, true],
           "Adding a recent player disables their matching Contacts result")

    let available = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                   inGame: [], contacts: [contact])
    assert(available.map(\.id) == sharedIDs && available.map(\.isInGame) == [false, false])
    let pickedContact = search.player(for: available[1], in: roster)
    assert(pickedContact.id == player.id, "Adding from Contacts reuses the existing journal player")
    let seatedFromContact = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                           inGame: [pickedContact.id], contacts: [contact])
    assert(seatedFromContact.map(\.id) == sharedIDs && seatedFromContact.map(\.isInGame) == [true, true])

    let namesake = PlayerSearch.Contact(id: "different-contact", name: contact.name)
    let ambiguous = PlayerSearch().matches(query: "mara vale", players: roster, journalPlayers: roster,
                                           inGame: [player.id], contacts: [contact, namesake])
    assert(ambiguous.map(\.isInGame) == [true, false, false],
           "Two Contacts cards with the same name need independent identities")
}

func testSharingSearchUsesOnlySavedIDs() {
    let first = Player(name: "Nori Leaf")
    let second = Player(name: "Nori Leaf")
    let roster = [me, first, second]
    let contact = PlayerSearch.Contact(id: "local-only", name: "Nori Leaf")
    var search = PlayerSearch()
    for contacts: [PlayerSearch.Contact]? in [nil, [], [contact]] {
        let recent = search.matches(query: "", players: roster, journalPlayers: roster,
                                    inGame: [me.id], contacts: contacts, connected: [second.id])
        assert(recent.map(\.connected) == [false, true])
        let found = search.matches(query: "Nori Leaf", players: roster, journalPlayers: roster,
                                   inGame: [second.id], contacts: contacts, connected: [second.id])
        assert(found.filter(\.connected).map(\.id) == [.player(second.id)])
        assert(found[1].isInGame && found[1].name == "Nori Leaf (2)")
        assert(Set(found.map(\.id)).count == found.count)
        if let contacts, !contacts.isEmpty {
            assert(found.last?.id == .contact(contact.id) && found.last?.connected == false)
        }
    }
    let single = [second]
    let unique = search.matches(query: "Nori Leaf", players: single, journalPlayers: single,
                                inGame: [], contacts: [contact], connected: [second.id])
    assert(unique.map(\.connected) == [true, false])
    assert(search.needsConfirmation(unique[1]))
    let sameNameInGame = search.matches(query: "Nori Leaf", players: single, journalPlayers: single,
                                        inGame: [second.id], contacts: [contact], connected: [second.id])
    assert(sameNameInGame.map(\.isInGame) == [true, false])
    var reuse = search
    assert(reuse.player(for: unique[1], in: single) == second)
    let linked = reuse.matches(query: "Nori", players: single, journalPlayers: single,
                               inGame: [second.id], contacts: [contact], connected: [second.id])
    assert(linked.map(\.id) == [.player(second.id), .create])
    let separate = search.newPlayer(for: contact)
    assert(separate.id != second.id)
    let again = search.matches(query: "Nori Leaf", players: single + [separate], journalPlayers: single,
                               inGame: [separate.id], contacts: [contact], connected: [second.id])
    assert(again.map(\.connected) == [true, false] && again.map(\.isInGame) == [false, true])
    assert(!search.needsConfirmation(again[1]))
    let revoked = search.matches(query: "Nori", players: roster, journalPlayers: roster, inGame: [], contacts: [])
    assert(!revoked.contains(where: \.connected))
}

testSharingSearchUsesOnlySavedIDs()
print("PASS: confirmed player search with namesakes, no Contacts, explicit reuse, separate selection and revocation")
testPlayerSearchResultLimit()
testPlayerSearchSharedIdentity()
print("PASS: five search rows, exact matches, and shared player identity across recent players and Contacts")

let firstPlay = GameSession(game: "North Star", date: older, entries: [Entry(playerID: me.id)])
let repeatPlay = GameSession(game: "  north  STAR\t", date: tied, entries: [Entry(playerID: friend.id)])
let sameDatePlay = GameSession(game: "North Star", date: tied, entries: [Entry(playerID: me.id)])
let differentGame = GameSession(game: "North Star Duel", date: newest)
let browserJournal = JournalData(players: [me, friend], sessions: [firstPlay, repeatPlay, differentGame, sameDatePlay])

assert(browserJournal.sessionsNewestFirst() == [differentGame, repeatPlay, sameDatePlay, firstPlay])
assert(browserJournal.sessionsNewestFirst(matching: .gameTitle("North Star")) == [repeatPlay, sameDatePlay, firstPlay])
assert(browserJournal.sessionsNewestFirst(matching: .gameTitle("Unplayed game")).isEmpty)
assert(JournalData().sessionsNewestFirst().isEmpty)
print("PASS: all sessions by play date, same-date order, repeat plays, normalized game filter, and empty results")

var playCalendar = Calendar(identifier: .gregorian)
playCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func playDate(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    playCalendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
}

let friendWithSameName = Player(name: friend.name)
let myWin = Entry(playerID: me.id, isWinner: true)
let friendWin = Entry(playerID: friend.id, isWinner: true)
let sharedOnFrom = GameSession(game: " pine\t CIRCUIT ", date: playDate(7, 0), entries: [myWin, friendWin])
let winOnThrough = GameSession(game: "Pine Circuit", date: playDate(8, 23, 59), entries: [myWin, Entry(playerID: friend.id)])
let winBefore = GameSession(game: "Pine Circuit", date: playDate(6, 23, 59), entries: [myWin, friendWin])
let winAfter = GameSession(game: "Pine Circuit", date: playDate(9, 0), entries: [myWin, friendWin])
let otherTitle = GameSession(game: "Pine Circuit Duel", date: playDate(8, 16), entries: [myWin, friendWin])
let otherPlayer = GameSession(game: "Pine Circuit", date: playDate(8, 14), entries: [myWin, Entry(playerID: friendWithSameName.id)])
let noWinner = GameSession(game: "Pine Circuit", date: playDate(8, 12), entries: [Entry(playerID: me.id), Entry(playerID: friend.id)])
let lost = GameSession(game: "Pine Circuit", date: playDate(8, 10), entries: [Entry(playerID: me.id), friendWin])
let absent = GameSession(game: "Pine Circuit", date: playDate(8, 8), entries: [friendWin])
let filterJournal = JournalData(players: [friend, friendWithSameName, me], sessions: [
    winBefore, sharedOnFrom, winOnThrough, winAfter, otherTitle, otherPlayer, noWinner, lost, absent
])

assert(filterJournal.sessionGameTitles() == ["Pine Circuit", "Pine Circuit Duel"])
var filtered = SessionFilters(gameTitle: "PINE  circuit")
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [
    winAfter, winOnThrough, otherPlayer, noWinner, lost, absent, sharedOnFrom, winBefore
])
filtered.outcome = .wins
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [
    winAfter, winOnThrough, otherPlayer, sharedOnFrom, winBefore
])
filtered.playerID = friend.id
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winAfter, winOnThrough, sharedOnFrom, winBefore])
filtered.playDate = .preset(.lastWeek)
assert(filtered.sessions(in: filterJournal, calendar: playCalendar, now: playDate(8, 12)) == [
    winOnThrough, sharedOnFrom, winBefore
])
filtered.playDate = .range(playDate(7, 12)...playDate(8, 12))
assert(filtered.count == 4)
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, sharedOnFrom])

filtered.outcome = .losses
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [lost])
filtered.outcome = nil
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent, sharedOnFrom])
filtered.playDate = .range(playDate(8, 12)...playDate(8, 12))
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent])

let noMarkedCurrentPlayer = JournalData(players: [friend], sessions: [absent])
assert(SessionFilters(outcome: .wins).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters(outcome: .losses).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters().sessions(in: noMarkedCurrentPlayer, calendar: playCalendar) == [absent])
print("PASS: combined filters, normalized choices, player identity, shared wins, losses, undecided and absent outcomes, and inclusive local dates across daylight saving")

func date(in calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func testSharedSessionLists() {
    let ownerGame = GameSession(game: "Lantern Grove", date: playDate(8, 22), entries: [myWin, friendWin])
    let recap = SharedSessionRecap(session: ownerGame, playerName: { $0 == me.id ? me.name : friend.name },
                                  timeZone: playCalendar.timeZone)
    for zone in ["America/Los_Angeles", "Pacific/Auckland"] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let day = date(in: calendar, 2026, 3, 8)
        let before = GameSession(game: "Older", date: date(in: calendar, 2026, 3, 7, hour: 23), entries: [friendWin])
        let after = GameSession(game: "Newer", date: date(in: calendar, 2026, 3, 9), entries: [myWin])
        let journal = JournalData(players: [me, friend], sessions: [before, after])
        let shared = [(id: before.id.uuidString, recap: recap)]
        func rows(_ filter: SessionFilters) -> [SessionListItem] {
            filter.listItems(in: journal, shared: shared, calendar: calendar)
        }
        let mixed = rows(SessionFilters())
        assert(mixed.map(\.game) == ["Newer", "Lantern Grove", "Older"])
        assert(Set(mixed.map(\.id)).count == 3 && mixed[1].date == day)
        assert(mixed[1].loggedSession == nil && mixed[1].playerCount == 2)
        assert(journal.sessionGameTitles(including: [recap.game, " newer "]) == ["Lantern Grove", "Newer", "Older"])

        var filter = SessionFilters(sharedOnly: true)
        assert(filter.count == 1 && rows(filter).map(\.game) == [recap.game])
        filter.gameTitle = " lantern  GROVE "
        filter.playDate = .range(day...day)
        assert(filter.count == 3 && rows(filter).count == 1)
        filter.playDate = .range(after.date...after.date)
        assert(rows(filter).isEmpty)
        filter.playDate = nil
        filter.gameTitle = after.game
        assert(rows(filter).isEmpty)
        assert(rows(SessionFilters(playerID: friend.id)).map(\.game) == [before.game])
        assert(rows(SessionFilters(outcome: .wins)).map(\.game) == [after.game])
        assert(rows(SessionFilters(outcome: .losses)).isEmpty)
        assert(SessionFilters(sharedOnly: true).listItems(in: journal, shared: [], calendar: calendar).isEmpty)
    }
}

testSharedSessionLists()

func testSharedParticipation() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let today = date(in: calendar, 2026, 3, 8)
    let local = GameSession(game: " Lantern  Grove ", date: today.addingTimeInterval(3_600), entries: [myWin, friendWin])
    let journal = JournalData(players: [me, friend], sessions: [local])
    let empty = JournalData(players: [me, friend])
    var owner = GameSession(game: "lantern grove", date: today, entries: [
        Entry(playerID: UUID(), score: "68", isWinner: true), Entry(playerID: UUID(), score: "92")
    ])
    let proposal = SharedSessionRecap.Proposal(id: UUID(), row: 1, recipient: "one-viewer")
    func recap() -> SharedSessionRecap {
        var received = SharedSessionRecap(session: owner, playerName: { _ in "Alex" }, timeZone: calendar.timeZone)
        received.proposal = proposal
        return received
    }
    let id = "shared-session"
    func participation(_ answer: ParticipationChoice?, in data: JournalData = journal) -> SharedParticipation {
        SharedParticipation(id: id, recap: recap(), answer: answer, journal: data, calendar: calendar)!
    }
    let pending = participation(nil)
    assert(!pending.isCounted && pending.matches.count == 1)
    assert(!participation(pending.answer(including: false)).isCounted)
    let noDuplicate = participation(nil, in: empty)
    let firstAnswer = noDuplicate.answer(including: true)
    assert(participation(firstAnswer, in: empty).isCounted)
    assert(!participation(firstAnswer).isCounted, "A later local match needs review")
    let answer = pending.answer(including: true)
    let saved = try JSONDecoder().decode(ParticipationChoice.self, from: JSONEncoder().encode(answer))
    let confirmed = participation(saved)
    assert(confirmed.isCounted && confirmed.play.date == today)
    let otherLocal = GameSession(game: local.game, date: local.date, entries: [myWin])
    let otherJournal = JournalData(players: [me], sessions: [otherLocal])
    let secondReview = participation(saved, in: otherJournal)
    assert(!secondReview.isCounted)
    let bothReviewed = secondReview.answer(including: true)
    assert(participation(bothReviewed).isCounted && participation(bothReviewed, in: otherJournal).isCounted)
    assert(confirmed.player.score == "92" && confirmed.play.outcome == .losses, "Use the proposed row, never name or score order")
    let plays = [confirmed.play]
    let summary = HistorySummary(playerID: me.id, sessions: [local], now: today, calendar: calendar, shared: plays)
    assert(summary.stats.played == 2 && summary.stats.decided == 2 && summary.stats.wins == 1 && summary.stats.rate == "50%")
    assert(summary.companionCount == 1)
    let profile = MeProfileStats(journal: journal, playerID: me.id, calendar: calendar, today: today, shared: plays)
    assert(profile.weeks.last?.count == 2 && profile.mostPlayedGame.count == 2)
    assert(profile.mostPlayedWith.count == 1 && profile.mostPlayedWith.names == [friend.name])
    let games = GameTitleGroup.all(in: [local], playerID: me.id, shared: plays)
    assert(games.count == 1 && games[0].stats.rate == "50%" && games[0].sessions == [local] && games[0].shared == plays)
    let sharedOnly = GameTitleGroup.find("lantern grove", in: [], playerID: me.id, shared: plays)
    assert(sharedOnly?.stats.rate == "0%" && sharedOnly?.sessions.isEmpty == true)
    func sharedRows(_ filters: SessionFilters) -> Int {
        filters.listItems(in: journal, shared: [(id, recap())], calendar: calendar, confirmed: plays).count
    }
    assert(sharedRows(SessionFilters(outcome: .losses, sharedOnly: true)) == 1)
    assert(sharedRows(SessionFilters(outcome: .wins, sharedOnly: true)) == 0)
    assert(sharedRows(SessionFilters(playerID: me.id)) == 2 && sharedRows(SessionFilters(playerID: friend.id)) == 1)

    owner.entries[1].isWinner = true
    let win = participation(saved)
    assert(win.play.outcome == .wins && win.play.winnerCount == 2)
    owner.entries[0].isWinner = false
    owner.entries[1].isWinner = false
    let undecided = participation(saved)
    assert(undecided.isCounted && undecided.play.outcome == nil)
    let totals = PlayerStats.calculate(me.id, sessions: [], shared: [undecided.play])
    assert(totals.played == 1 && totals.wins == 0 && totals.decided == 0 && totals.rate == "—")
    var replacement = recap()
    replacement.proposal = .init(id: UUID(), row: 1, recipient: proposal.recipient)
    assert(SharedParticipation(id: id, recap: replacement, answer: saved, journal: journal, calendar: calendar)?.isCounted == false)
    owner.entries.removeLast()
    assert(SharedParticipation(id: id, recap: recap(), answer: saved, journal: journal, calendar: calendar) == nil)
}

try testSharedParticipation()
print("PASS: confirmed shared plays, duplicate review, day, weekly and game totals, outcomes, filters and companion isolation")
print("PASS: mixed session order, stable calendar days, distinct IDs and shared, game, date, player and outcome filters")

func testSessionDatePresets() {
    let now = date(in: playCalendar, 2024, 3, 11, hour: 12)
    let today = GameSession(date: date(in: playCalendar, 2024, 3, 11, hour: 23, minute: 59))
    let tomorrow = GameSession(date: date(in: playCalendar, 2024, 3, 12))
    let firstDays: [(SessionDatePreset, Date)] = [
        (.lastWeek, date(in: playCalendar, 2024, 3, 5)),
        (.lastMonth, date(in: playCalendar, 2024, 2, 12)),
        (.lastYear, date(in: playCalendar, 2023, 3, 12))
    ]

    for (preset, firstDay) in firstDays {
        let first = GameSession(date: firstDay)
        let before = GameSession(date: firstDay.addingTimeInterval(-1))
        let journal = JournalData(sessions: [first, before, tomorrow, today])
        let filters = SessionFilters(playDate: .preset(preset))
        assert(filters.count == 1)
        assert(filters.sessions(in: journal, calendar: playCalendar, now: now) == [today, first],
               "\(preset) includes both boundary days and excludes their neighbors")
    }

    let monthEnd = date(in: playCalendar, 2024, 3, 31)
    let leapDay = date(in: playCalendar, 2024, 2, 29)
    assert(SessionDatePreset.lastMonth.dates(through: monthEnd, calendar: playCalendar).lowerBound
           == date(in: playCalendar, 2024, 3, 1))
    assert(SessionDatePreset.lastYear.dates(through: leapDay, calendar: playCalendar).lowerBound
           == date(in: playCalendar, 2023, 3, 1))
}

testSessionDatePresets()
print("PASS: rolling date presets, inclusive local boundaries, daylight saving, month end, and leap year")

var mondayCalendar = Calendar(identifier: .gregorian)
mondayCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
mondayCalendar.firstWeekday = 2
let today = date(in: mondayCalendar, 2027, 1, 4, hour: 12)
let boundaryJournal = JournalData(players: [me, friend], sessions: [
    GameSession(date: date(in: mondayCalendar, 2026, 10, 18, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 10, 19), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 1, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 2), entries: [Entry(playerID: me.id), Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 2), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2027, 1, 4, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: today, entries: [Entry(playerID: friend.id)]),
    GameSession(date: date(in: mondayCalendar, 2027, 1, 5), entries: [Entry(playerID: me.id)])
])
let weekly = MeProfileStats(journal: boundaryJournal, playerID: me.id, calendar: mondayCalendar, today: today).weeks
assert(weekly.map(\.count) == [1, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0, 1])
assert(weekly.first?.start == date(in: mondayCalendar, 2026, 10, 19))
assert(weekly.last?.start == date(in: mondayCalendar, 2027, 1, 4))

var sundayCalendar = Calendar(identifier: .gregorian)
sundayCalendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
sundayCalendar.firstWeekday = 1
let transitionDay = date(in: sundayCalendar, 2018, 11, 4, hour: 12)
let transitionJournal = JournalData(players: [me], sessions: [
    GameSession(date: date(in: sundayCalendar, 2018, 10, 28), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: sundayCalendar, 2018, 11, 4, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: sundayCalendar, 2018, 11, 5), entries: [Entry(playerID: me.id)])
])
let transition = MeProfileStats(journal: transitionJournal, playerID: me.id, calendar: sundayCalendar, today: transitionDay)
assert(transition.weeks.count == 12 && transition.weeks.suffix(2).map(\.count) == [1, 1])
assert(transition.weeks.last?.start == date(in: sundayCalendar, 2018, 11, 4, hour: 1))
assert(transition.mostPlayedGame.names.isEmpty && transition.mostPlayedWith.names.isEmpty)
let emptyProfile = MeProfileStats(journal: JournalData(), playerID: me.id, calendar: mondayCalendar, today: today)
assert(emptyProfile.weeks.map(\.count) == Array(repeating: 0, count: 12))
assert(emptyProfile.mostPlayedGame.count == 0 && emptyProfile.mostPlayedWith.count == 0)
print("PASS: 12-week Me activity, sparse and empty weeks, play dates, calendar and year boundaries, midnight daylight saving, and tomorrow exclusion")

let firstLinden = Player(name: "Linden")
let secondLinden = Player(name: "Linden")
let sable = Player(name: "Sable")
let unknown = UUID()
let highlightsJournal = JournalData(players: [me, firstLinden, secondLinden, sable], sessions: [
    GameSession(game: "copper viaduct", date: older, entries: [me.id, firstLinden.id, firstLinden.id, sable.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: " Copper\n Viaduct ", date: newest, entries: [me.id, firstLinden.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: "meridian grove", date: older, entries: [me.id, secondLinden.id, sable.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: "Meridian Grove", date: newest, entries: [me.id, secondLinden.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: " \t\n ", date: tied, entries: [Entry(playerID: me.id), Entry(playerID: unknown)]),
    GameSession(game: "Copper Viaduct", date: newest, entries: [Entry(playerID: sable.id)])
])
let highlights = MeProfileStats(journal: highlightsJournal, playerID: me.id, calendar: mondayCalendar, today: today)
assert(highlights.weeks.allSatisfy { $0.count == 0 })
assert(highlights.mostPlayedGame.names == ["Copper Viaduct", "Meridian Grove"] && highlights.mostPlayedGame.count == 2)
assert(highlights.mostPlayedWith.names == ["Linden", "Linden", "Sable"] && highlights.mostPlayedWith.count == 2)
print("PASS: all-time game and companion ties, shared title normalization, newest cleaned spelling, duplicate companion names, and one play per ID per session")

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func localDate(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2025, month: month, day: day, hour: hour))!
}

let secondFriend = Player(name: "Synthetic second companion")
let other = Player(name: "Synthetic other player")
func play(_ title: String, on date: Date, with companion: Player, winner: Player? = nil) -> GameSession {
    GameSession(game: title, date: date, entries: [Entry(playerID: me.id, isWinner: winner?.id == me.id),
                                                   Entry(playerID: companion.id, isWinner: winner?.id == companion.id)])
}

let firstDay = localDate(2, 8)
let nextDay = localDate(3, 10)
let now = localDate(3, 9, hour: 12)
let outsideWindow = [
    play("Lantern Crossing", on: firstDay.addingTimeInterval(-1), with: friend, winner: friend),
    play("Old Orchard", on: firstDay.addingTimeInterval(-1), with: other, winner: other),
    play("Tomorrow's Trail", on: nextDay, with: other, winner: other)
]
let windowPlays = [
    play(" lantern\t crossing ", on: firstDay, with: friend, winner: me),
    play("Lantern Crossing", on: nextDay.addingTimeInterval(-1), with: friend, winner: friend),
    play("Stone Garden", on: localDate(3, 5), with: secondFriend),
    GameSession(game: "Paper Fox", date: now, entries: [Entry(playerID: other.id, isWinner: true)])
]
let summary = HistorySummary(playerID: me.id, sessions: windowPlays + outsideWindow, now: now, calendar: calendar)
assert(summary.start == firstDay && summary.today == localDate(3, 9))
assert(summary.window == firstDay..<nextDay)
assert(summary.stats.played == 3 && summary.companionCount == 2)
assert(summary.stats.decided == 2 && summary.stats.rate == "50%")
let emptySummary = HistorySummary(playerID: me.id, sessions: outsideWindow, now: now, calendar: calendar)
assert(emptySummary.stats.played == 0 && emptySummary.companionCount == 0 && emptySummary.stats.rate == "—")
let recentJournal = JournalData(players: [me, friend, secondFriend, other], sessions: outsideWindow + windowPlays)
let recentSessions = recentJournal.sessions(in: summary.window)
assert(recentSessions == windowPlays && recentJournal.sessions(in: nil) == recentJournal.sessions)
assert(GameTitleGroup.all(in: recentSessions, playerID: me.id).map(\.title) == ["Lantern Crossing", "Paper Fox", "Stone Garden"])
let crossing = GameTitleGroup.find("lantern crossing", in: recentSessions, playerID: me.id)
assert(crossing?.sessions == [windowPlays[1], windowPlays[0]] && crossing?.stats.rate == "50%")
assert(PlayerStats.companionSessionCounts(me.id, sessions: recentSessions) == [friend.id: 2, secondFriend.id: 1])
print("PASS: History's inclusive 29-day boundary and exclusive tomorrow across daylight saving, scoped title history and win rate, shared companion counts, and empty window")

var original = withPhoto
original.game = "Synthetic rematch"
original.date = Date(timeIntervalSince1970: 1_700_000_000)
original.rating = 4
original.notes = "Private synthetic notes"
original.entries[0].score = "42"
let beforeReplay = Date()
let replay = original.playAgainDraft()
let afterReplay = Date()
assert(replay.game == original.game && replay.entries.map(\.playerID) == original.entries.map(\.playerID))
assert(Calendar.current.isDate(replay.date, inSameDayAs: beforeReplay) ||
       Calendar.current.isDate(replay.date, inSameDayAs: afterReplay))
assert(replay.entries.allSatisfy { $0.score.isEmpty && !$0.isWinner })
assert(replay.rating == 0 && replay.notes.isEmpty && replay.photos.isEmpty)
let anotherReplay = original.playAgainDraft()
assert(Set([original.id, replay.id, anotherReplay.id]).count == 3)
let allReplayEntries = original.entries + replay.entries + anotherReplay.entries
assert(Set(allReplayEntries.map(\.id)).count == allReplayEntries.count)
assert(PlayerStats.calculate(UUID(), sessions: [both, loss, undecided]).rate == "—")
print("PASS: replay prefills game, players and date and resets all outcomes and identities")

let recapPlayers = [me, friend, Player(name: "Sorrel Lane"), Player(name: "Mika Flint")]
var recapSession = GameSession(game: "The Moonlit Gardens of Brackenridge",
    entries: zip(recapPlayers, ["48", "48", "123456789", " \t "]).map { player, score in
        Entry(playerID: player.id, score: score)
    })
let recapNames = Dictionary(uniqueKeysWithValues: recapPlayers.map { ($0.id, $0.name) })
func recapContent(_ session: GameSession) -> SessionRecapContent {
    SessionRecapContent(session: session) { recapNames[$0] ?? "Unknown player" }
}
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "The Moonlit Gardens of Brackenridge. Me. 48. Alex. 48. Sorrel Lane. 123456789. Mika Flint. No score. No winner recorded. Session photo excluded")
recapSession.entries[0].score = "1st"
recapSession.entries[0].isWinner = true
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "The Moonlit Gardens of Brackenridge. Me. 1st. Winner. Alex. 48. Sorrel Lane. 123456789. Mika Flint. No score. Session photo excluded")
recapSession.entries[1].isWinner = true
let coWinnerSummary = "The Moonlit Gardens of Brackenridge. Me. 1st. Co-winner. Alex. 48. Co-winner. Sorrel Lane. 123456789. Mika Flint. No score."
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "\(coWinnerSummary) Session photo excluded")
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: true) ==
       "\(coWinnerSummary) Session photo included")
print("PASS: recap reports blank and long scores, zero, one or multiple winners, and photo opt-in")


// Correlation keeps the SDK's UUID string unchanged and fails closed.
let diagnosticID = "d319099d-120d-4add-b370-3db40d1922ab"
assert(DiagnosticCorrelation.identifier(diagnosticID, enabled: true) == diagnosticID)
assert(DiagnosticCorrelation.identifier(diagnosticID, enabled: false) == nil)
assert(DiagnosticCorrelation.identifier("test@example.invalid", enabled: true) == nil)
assert(DiagnosticCorrelation.identifier(nil, enabled: true) == nil)
