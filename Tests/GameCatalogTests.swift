import Foundation

@MainActor
extension StoreTests {
    private static let sample = """
    {"data":[
        {"kind":"family","name":"Dune"},
        {"kind":"expansion","id":1,"name":"Parks Europe"},
        {"kind":"game","id":"a","name":"Dune","yearPublished":2019},
        {"kind":"other"},
        {"kind":"game","id":"b","name":"Dune","yearPublished":1979},
        {"kind":"game","id":"b","name":"Duplicate ID"},
        {"kind":"game","id":42,"name":"Dune","yearPublished":"1984"},
        {"kind":"game","id":"c","name":"Standalone Cards","yearPublished":null},
        {"kind":"game","id":"d","name":"Fifth"},
        {"kind":"game","id":"e","name":"Sixth"}
    ]}
    """

    private static func response(_ request: URLRequest, _ body: String, status: Int = 200,
                                 headers: [String: String] = [:]) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                         httpVersion: "HTTP/1.1", headerFields: headers)!)
    }

    // Suspend a mock clock or a transport until the test explicitly resumes it.
    // Deliberately ignore cancellation to exercise the late-completion guards.
    @MainActor
    private final class Gate {
        private var blocked: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?

        func pause() async {
            await withCheckedContinuation {
                blocked = $0
                observer?.resume()
                observer = nil
            }
        }

        func waitUntilPaused() async {
            if blocked == nil { await withCheckedContinuation { observer = $0 } }
        }

        func resume() {
            blocked?.resume()
            blocked = nil
        }
    }

    static func testGameCatalog(in root: URL) async throws {
        let matches = try await testTitleSearch()
        try await testSearchIndicator()
        try await testShortTitle(in: root)
        try await testBackendSearch(in: root)
        try await testBackendExpansions()
        try await testBackendFailures(in: root)
        try await testBackendCooldownAndCancellation()
        try await testCachingAndRateLimits()
        try await testEmptySearchAttribution()
        try await testFailuresAndManualEntry(in: root)
        try await testCatalogPersistence(matches, in: root)
        try await testSavedGameNames(in: root)
        try testGameNameProperties()
        try await testExpansionLookup(matches)
        try await testExpansionLimits()
        try await testExpansionEdits(matches, in: root)
    }

    private static func detail(_ id: String, rows: String = "") -> String {
        """
        {"data":{"id":"\(id)","relations":{
            "expansions":[\(rows)],
            "baseGames":[{"id":"unrelated","name":"Dune Extras"}]
        }}}
        """
    }

    private static func testExpansionLookup(_ games: [GameTitleSuggestion]) async throws {
        let late = Gate()
        var calls: [URLRequest] = []
        var failures: [CatalogFailure] = []
        let client = BGDBClient(report: { failures.append($0) }) { request in
            calls.append(request)
            let id = request.url!.lastPathComponent
            if calls.count == 1 { await late.pause() }
            let rows = """
            {"id":"\(id)","name":"Self"}, {"id":8,"name":" Tower "}, {"id":"8","name":"Duplicate"},
            {"id":"nine","name":"Harbor"}, {"id":"blank","name":" "}
            """
            return response(request, detail(id, rows: id == "a" ? rows : ""))
        }
        var session = GameSession()
        session.selectGame(games[0])
        let recent = GameSession.recentTitles(in: [session], matching: "")[0]
        let lookup = ExpansionLookup()
        lookup.select(recent.bgdb, catalog: client)
        await late.waitUntilPaused()
        lookup.select(recent.bgdb, catalog: client)
        let first = lookup.pending
        lookup.select(games[1].bgdb, catalog: client)
        await lookup.pending?.value
        try check(first?.isCancelled == true && lookup.result == .success([]),
                  "Switching editions clears prior choices. Other relations are not expansions")
        // The old read is still in flight. A second editor can join before the gate opens.
        Task { late.resume() }
        let shared = await client.expansions(for: "a")
        await first?.value
        let options = [SessionExpansion(bgdbID: "8", name: "Tower"), SessionExpansion(bgdbID: "nine", name: "Harbor")]
        try check(shared == .success(options) && lookup.result == .success([]),
                  "Use only direct expansions, deduplicated by ID. Ignore late responses")
        try check(calls.compactMap(\.url?.absoluteString) == ["https://api.theboardgamedb.com/v1/games/a",
                                                               "https://api.theboardgamedb.com/v1/games/b"] &&
                  calls.allSatisfy { $0.httpMethod == "GET" && $0.allHTTPHeaderFields?.isEmpty != false },
                  "One keyless read per selected ID, including linked recents")
        lookup.select(nil, catalog: client)
        _ = await client.expansions(for: "../other?private")
        try check(lookup.result == nil && lookup.pending == nil && calls.count == 2 && failures.isEmpty,
                  "Unlinked games and invalid IDs cannot trigger a request")
        print("PASS: linked recents, shared game read, title switch, direct relations and empty result")
    }

    private static func testExpansionLimits() async throws {
        var now = Date(timeIntervalSince1970: 0)
        var calls = 0
        var failures: [CatalogFailure] = []
        var status = 200
        var headers = ["Cache-Control": "max-age=10", "Age": "4"]
        let client = BGDBClient(now: { now }, report: { failures.append($0) }) { request in
            calls += 1
            let path = request.url!.lastPathComponent
            return response(request, path == "suggest" ? sample : detail(path), status: status, headers: headers)
        }
        _ = await client.expansions(for: "a")
        now.addTimeInterval(5)
        let cached = await client.expansions(for: "a")
        try check(cached == .success([]) && calls == 1, "Explicit freshness applies to empty game results")
        now.addTimeInterval(1)
        headers = ["Cache-Control": "max-age=10, no-store"]
        _ = await client.expansions(for: "a")
        _ = await client.expansions(for: "a")
        try check(calls == 3, "Expired and no-store game results are not reused across selections")

        status = 429
        headers = ["Retry-After": "20"]
        _ = await client.expansions(for: "a")
        let muted = await client.expansions(for: "b")
        let limited = CatalogFailure(.rateLimited, status: 429, endpoint: .game)
        try check(muted == .failure(.rateLimited) && calls == 4 && failures == [limited],
                  "One diagnostic for the cooldown, shared across game IDs")
        status = 200
        headers = [:]
        guard case let .games(available, false) = await client.suggestions(for: "Dune") else {
            throw Failure(description: "Expected a fresh suggestion response during the game cooldown")
        }
        try check(!available.isEmpty && calls == 5, "An exhausted game quota does not block suggestions")
        now.addTimeInterval(20)
        headers = ["RateLimit-Remaining": "0", "RateLimit-Reset": "12"]
        let recovered = await client.expansions(for: "b")
        now.addTimeInterval(11)
        let last = await client.expansions(for: "c")
        try check(recovered == .success([]) && last == .failure(.rateLimited) && calls == 6,
                  "Use the final response and respect the remaining game budget")
        status = 429
        headers = ["Retry-After": "60"]
        _ = await client.suggestions(for: "Dune")
        now.addTimeInterval(1)
        status = 204
        headers = [:]
        let games = await client.expansions(for: "c")
        try check(games == .success([]) && calls == 8 && failures == [limited, .init(.rateLimited, status: 429)],
                  "Game reads resume independently during a suggestion cooldown")
        var properties = limited.properties
        properties["id"] = "private"
        let safe = CatalogFailure.sanitizedProperties(properties)
        try check(safe.count == 4 && safe["endpoint"] as? String == "game" && safe["id"] == nil,
                  "The fixed game endpoint never includes the requested ID")
        properties["endpoint"] = "game/private"
        try check(CatalogFailure.sanitizedProperties(properties).isEmpty, "Reject arbitrary endpoint labels")
        print("PASS: separate game quota, Retry-After, reset, cache expiry, no-store and bounded diagnostics")
    }

    private static func testExpansionEdits(_ games: [GameTitleSuggestion], in root: URL) async throws {
        let url = root.appendingPathComponent("expansions.json")
        let store = JournalStore(url: url)
        let linked = SessionExpansion(bgdbID: "tower", name: "Tower")
        let manual = SessionExpansion(bgdbID: nil, name: "North Pier")
        var draft = ExpansionSelection([])
        draft.add("\n", catalog: [])
        draft.add("TOWER", catalog: [linked])
        try check(draft.selected.isEmpty, "Blank and duplicate names do not add options")
        var pending = ExpansionSelection([])
        pending.add("tower", catalog: [])
        try check(pending.choices(with: [linked]).count == 2 && pending.selected.first?.bgdbID == nil,
                  "A late catalog match never silently links a manual entry")
        pending.toggle(linked)
        try check(pending.selected == [linked], "Explicit selection replaces the matching manual entry")
        draft.toggle(linked)
        draft.add("  North   Pier ", catalog: [])
        draft.add("north pier", catalog: [])
        var session = GameSession(entries: [Entry(playerID: store.me.id)])
        session.selectGame(games[0])
        session.expansions = draft.selected
        try store.save(session, players: [])
        let saved = JournalStore(url: url).data.sessions[0]
        try check(saved.expansions == [linked, manual] && saved.expansionNames == "Tower, North Pier",
                  "Names and available IDs survive a local round trip")
        let replay = saved.playAgainDraft()
        let groups = GameTitleGroup.all(in: [saved, replay], playerID: store.me.id)
        try check(replay.expansions.isEmpty && groups.count == 1 && groups.first?.stats.played == 2,
                  "Play Again starts fresh and both sessions count toward the same base game")

        let cloud = SyntheticJournalCloud()
        let other = JournalStore(url: root.appendingPathComponent("other-expansions.json"))
        let firstSync = JournalSync(store: store, cloud: cloud)
        let secondSync = JournalSync(store: other, cloud: cloud)
        try await firstSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        try check(other.data.sessions.first?.expansions == [linked, manual], "Expansion IDs and names reach another journal")

        var attempt = 0
        var failures: [CatalogFailure] = []
        let client = BGDBClient(report: { failures.append($0) }) { request in
            attempt += 1
            switch attempt {
            case 1: throw URLError(.notConnectedToInternet)
            case 2: return response(request, detail("other"))
            case 3: return response(request, "{}", status: 503)
            default: return response(request, "{}", status: 429)
            }
        }
        let lookup = ExpansionLookup()
        lookup.select(saved.bgdb, catalog: client)
        await lookup.pending?.value
        try check(lookup.result == .failure(.offline), "An offline read is distinct from an empty catalog")
        draft = ExpansionSelection(saved.expansions)
        draft.toggle(linked)
        try check(draft.choices(with: []) == [linked, manual] && draft.selected == [manual],
                  "Offline edits can deselect and restore saved options")
        draft.toggle(linked)
        let renamed = SessionExpansion(bgdbID: "tower", name: "Tall Tower")
        try check(draft.choices(with: [renamed]) == [renamed, manual] && draft.contains(renamed),
                  "Matching is by ID even after a provider rename")
        draft.toggle(renamed)
        session.expansions = draft.selected
        try store.save(session, players: [])
        await firstSync.refresh()
        await secondSync.refresh()
        try check(other.data.sessions.first?.expansions == [manual] && secondSync.status == .upToDate,
                  "An expansion-only edit syncs without duplicating the session")

        for expected in [CatalogReadError.unavailable, .unavailable, .rateLimited] {
            let result = await client.expansions(for: "a")
            try check(result == .failure(expected), "Reject mismatched bases and handle provider errors")
            try store.save(session, players: [])
            try check(JournalStore(url: url).data.sessions == [session], "Lookup errors never prevent manual saves")
        }
        try check(failures == [.init(.transport, endpoint: .game), .init(.decoding, status: 200, endpoint: .game),
                               .init(.http, status: 503, endpoint: .game), .init(.rateLimited, status: 429, endpoint: .game)],
                  "Classify game read failures without sending content")
        session.selectGame(games[0])
        try check(session.expansions == [manual], "Choosing the same edition retains choices")
        session.selectGame(GameTitleSuggestion(name: "Renamed", bgdb: games[0].bgdb))
        try check(session.expansions == [manual], "A catalog rename retains choices for an identical ID")
        session.selectGame(games[0])
        session.selectGame(games[1])
        try check(session.expansions.isEmpty, "Changing IDs clears choices even when the title is identical")
        session.expansions = [linked]
        session.game = "  Unlinked title "
        try check(session.expansions.isEmpty && session.bgdb == nil, "Typing clears both the link and expansions")
        session.expansions = [manual]
        session.game = "Unlinked title"
        try store.save(session, players: [])
        try check(JournalStore(url: url).data.sessions == [session] && session.expansions == [manual] && session.bgdb == nil,
                  "Trimming an unlinked title keeps manual expansions without linking it")
        print("PASS: saved selections, offline edits, failures, new plays, base changes, grouping and synthetic sync")
    }

    private static func testSearchIndicator() async throws {
        let search = GameTitleSearch { _ in }
        let late = Gate()
        let current = Gate()
        var calls = 0
        let client = BGDBClient(report: { _ in }) { request in
            calls += 1
            switch calls {
            case 1:
                await late.pause()
                return response(request, sample)
            case 2:
                await current.pause()
                throw URLError(.timedOut)
            default:
                await current.pause()
                return response(request, calls == 3 ? sample : #"{"data":[]}"#)
            }
        }

        func waitForProgress(_ gate: Gate) async throws {
            await gate.waitUntilPaused()
            try check(!search.isSearching, "A request starts without flashing progress")
            for _ in 0..<100 {
                if search.isSearching { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            try check(false, "Show progress for a slow request")
        }

        search.update("Replace", catalog: client)
        let first = search.pending
        try await waitForProgress(late)
        search.update("Failure", catalog: client)
        try check(!search.isSearching, "Replacement immediately dismisses progress")
        try await waitForProgress(current)
        late.resume()
        await first?.value
        try check(search.isSearching && search.matches.isEmpty, "A stale response cannot end the new search")
        current.resume()
        await search.pending?.value
        try check(!search.isSearching, "Failure dismisses progress")

        for title in ["Results", "Empty", "Clear"] {
            search.update(title, catalog: client)
            let request = search.pending
            try await waitForProgress(current)
            if title == "Clear" {
                search.update("", catalog: client)
                try check(!search.isSearching, "Clearing immediately dismisses progress")
            }
            current.resume()
            await request?.value
            try check(!search.isSearching, "Completion or cancellation dismisses progress")
        }
        print("PASS: delayed title search progress, replacement, success, failure, empty and clear")
    }

    private static func testTitleSearch() async throws -> [GameTitleSuggestion] {
        var calls: [URLRequest] = []
        var failures: [CatalogFailure] = []
        var sleeps: [Duration] = []
        let clock = Gate()
        let late = Gate()
        let search = GameTitleSearch { duration in
            sleeps.append(duration)
            await clock.pause()
        }
        let client = BGDBClient(report: { failures.append($0) }) { request in
            calls.append(request)
            if calls.count == 1 {
                await late.pause()
                return response(request, #"{"data":[{"kind":"game","id":"old","name":"Old"}]}"#)
            }
            return response(request, sample)
        }

        search.update("Dun", catalog: client)
        let cancelled = search.pending
        await clock.waitUntilPaused()
        search.update("", catalog: client)
        clock.resume()
        await cancelled?.value
        try check(cancelled?.isCancelled == true && calls.isEmpty, "Clearing cancels the timer")

        search.update("Parks Europe", catalog: client)
        let first = search.pending
        await clock.waitUntilPaused()
        try check(calls.isEmpty && !search.isSearching, "No request or progress during debounce")
        clock.resume()
        await late.waitUntilPaused()
        try check(search.gameNameEntry(for: "Parks Europe") == .manual(.pending), "An in-flight request has no result")
        search.update("  Dun + & #\n", catalog: client)
        await clock.waitUntilPaused()
        try check(calls.count == 1 && first?.isCancelled == true, "Changing the query cancels the in-flight request")
        clock.resume()
        await search.pending?.value
        try check(sleeps == Array(repeating: .milliseconds(300), count: 3), "Debounce every eligible edit")
        try check(calls.count == 2, "One request per settled query, no detail requests")
        let request = calls[1]
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        try check(request.httpMethod == "GET" && parts.scheme == "https" && parts.host == "api.theboardgamedb.com"
                  && parts.path == "/v1/suggest" && request.allHTTPHeaderFields?.isEmpty != false,
                  "Only the keyless suggestion endpoint is used")
        try check(parts.queryItems == [URLQueryItem(name: "q", value: "Dun + & #"), URLQueryItem(name: "limit", value: "10")]
                  && parts.percentEncodedQuery?.contains("%2B") == true, "Bounded, trimmed and escaped query")
        let games = search.matches
        try check(games.map(\.label) == ["Dune (2019)", "Dune (1979)", "Dune (1984)", "Standalone Cards", "Fifth"],
                  "Filter non-games before limiting, retain each edition and omit missing years")
        try check(games.compactMap(\.bgdb?.id) == ["a", "b", "42", "c", "d"], "Preserve stable IDs in provider order")
        try check(search.gameNameEntry(for: "Dun + & #") == .manual(.pending),
                  "Fetching matches alone does not mean they appeared")
        search.didShowMatches()
        search.update("Dun + & #", catalog: client)
        late.resume()
        await first?.value
        try check(search.gameNameEntry(for: "Dun + & #") == .manual(.resultsShown),
                  "Keep the displayed result for the final trimmed query despite stale completions")
        try check(search.gameNameEntry(for: "Different") == .manual(.notSearched),
                  "Never attribute another title's results at save time")
        try check(search.matches == games && failures.isEmpty, "A late response cannot replace results or cause a failure")

        search.update("Another", catalog: client)
        let pending = search.pending
        await clock.waitUntilPaused()
        try check(search.matches.isEmpty, "An edit clears the old choices immediately")
        search.cancel()
        clock.resume()
        await pending?.value
        try check(pending?.isCancelled == true && calls.count == 2, "Ending entry cancels pending work")
        search.didShowMatches()
        try check(search.gameNameEntry(for: "Another") == .manual(.pending),
                  "A cancelled debounce cannot inherit an old list or become a no-match")
        print("PASS: deterministic title debounce, cancellation, stale response, request and BGDB filtering")
        return games
    }

    private static func testShortTitle(in root: URL) async throws {
        var queries: [String] = []
        let client = BGDBClient(report: { _ in }) { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            queries.append(parts.queryItems?.first { $0.name == "q" }?.value ?? "")
            return response(request, #"{"data":[{"kind":"game","id":"go-1","name":"Go","yearPublished":null}]}"#)
        }
        let search = GameTitleSearch { _ in }
        search.update("  G\n", catalog: client)
        await search.pending?.value
        try check(search.pending == nil && queries.isEmpty, "One trimmed character schedules no lookup")
        try check(search.gameNameEntry(for: "G") == .manual(.notSearched), "Below the threshold is not a search")
        search.update("  Go\n", catalog: client)
        await search.pending?.value
        try check(queries == ["Go"], "Two trimmed characters trigger one catalog query")
        try check(search.matches.map(\.label) == ["Go"], "A result without a year shows just the title")

        let url = root.appendingPathComponent("short-title.json")
        let store = JournalStore(url: url)
        var session = GameSession(entries: [Entry(playerID: store.me.id)])
        session.selectGame(search.matches[0])
        try store.save(session, players: [])
        let saved = JournalStore(url: url).data.sessions.first
        try check(saved?.game == "Go" && saved?.bgdb == BGDBReference(id: "go-1", yearPublished: nil),
                  "Reopening preserves the selected ID without a publication year")
        print("PASS: one-character skip, trimmed two-character search and linked yearless save")
    }

    private static func testBackendSearch(in root: URL) async throws {
        let first = "30000000-0000-4000-8000-000000000001"
        let second = "30000000-0000-4000-8000-000000000002"
        let payload = """
        {"provider":"bgdb","data":[
          {"kind":"expansion","name":"Excluded"},
          {"kind":"game","id":"\(first)","name":"Dune","yearPublished":2019},
          {"kind":"game","id":"\(second)","name":"Dune","yearPublished":1979},
          {"kind":"game","id":"\(first)","name":"Duplicate"},
          {"kind":"game","id":"30000000-0000-4000-8000-000000000003","name":"Yearless","yearPublished":null}
        ]}
        """
        var requests: [URLRequest] = []
        var proofs = 0
        var failures: [CatalogFailure] = []
        let client = BGDBClient(route: .backend(token: { _ in
            proofs += 1
            return "synthetic-\(proofs)"
        }), report: { failures.append($0) }) { request in
            requests.append(request)
            return response(request, payload, headers: ["Cache-Control": "public, max-age=300"])
        }
        for invalid in [" ", " G ", "Du\nne", String(repeating: "a", count: 101)] {
            _ = await client.suggestions(for: invalid)
        }
        try check(proofs == 0 && requests.isEmpty, "Validate before asking for proof or sending a request")

        let search = GameTitleSearch { _ in }
        let query = #"Dune + "A&B" #1"#
        for attempt in 1...2 {
            // Start a new edit. Repeating an active normalized query is coalesced.
            if attempt > 1 { search.cancel() }
            search.update("  \(query)\n", catalog: client)
            await search.pending?.value
            try check(requests.count == attempt && proofs == attempt, "No client-side POST cache or extra requests")
            let request = requests[attempt - 1]
            try check(request.url?.absoluteString == "https://tabletopledger.com/api/board-games" && request.httpMethod == "POST"
                      && request.timeoutInterval == 8 && request.cachePolicy == .reloadIgnoringLocalCacheData,
                      "Only the fixed HTTPS catalog route receives a bounded POST")
            try check(request.allHTTPHeaderFields?.count == 2
                      && request.value(forHTTPHeaderField: "Content-Type") == "application/json"
                      && request.value(forHTTPHeaderField: "X-Firebase-AppCheck") == "synthetic-\(attempt)",
                      "Only JSON and the current App Check proof are sent as headers")
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            try check(body == ["operation": "search", "query": query], "Only the operation and trimmed query are sent")
        }
        try check(search.matches.map(\.label) == ["Dune (2019)", "Dune (1979)", "Yearless"] && failures.isEmpty,
                  "Only distinct game IDs are shown with their available years")
        let url = root.appendingPathComponent("backend-link.json")
        let store = JournalStore(url: url)
        var session = GameSession(entries: [Entry(playerID: store.me.id)])
        session.selectGame(search.matches[1])
        try store.save(session, players: [])
        let recent = GameSession.recentTitles(in: JournalStore(url: url).data.sessions, matching: "Dune")
        try check(recent.first?.bgdb == BGDBReference(id: second, yearPublished: 1979) && requests.count == 2,
                  "The exact selected edition reopens as a linked recent without another lookup")
        print("PASS: attested search request allowlist, per-request proof, validation and linked editions")
    }

    private static func testBackendExpansions() async throws {
        let base = "30000000-0000-4000-8000-000000000001"
        let expansion = "30000000-0000-4000-8000-000000000002"
        let payload = """
        {"provider":"bgdb","data":[
          {"kind":"expansion","id":"\(base)","name":"Self"},
          {"kind":"expansion","id":"\(expansion)","name":"Tower"},
          {"kind":"expansion","id":"\(expansion)","name":"Duplicate"}
        ]}
        """
        var proofs = 0
        var requests: [URLRequest] = []
        var failures: [CatalogFailure] = []
        let client = BGDBClient(route: .backend(token: { _ in
            proofs += 1
            if proofs == 1 { throw URLError(.userAuthenticationRequired) }
            return "synthetic"
        }), report: { failures.append($0) }) { request in
            requests.append(request)
            if requests.count == 1 { return response(request, payload, headers: ["Cache-Control": "max-age=60"]) }
            return response(request, detail(base))
        }
        let invalid = await client.expansions(for: "legacy")
        try check(invalid == .failure(.unavailable) && proofs == 0, "Reject non-UUID links before proof acquisition")
        let unverified = await client.expansions(for: base)
        try check(unverified == .failure(.unavailable) && requests.isEmpty, "Missing proof cannot trigger a keyless read")
        let result = await client.expansions(for: base)
        try check(result == .success([SessionExpansion(bgdbID: expansion, name: "Tower")]),
                  "Authenticated reads preserve distinct direct expansions")
        let request = requests[0]
        let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
        try check(request.url?.absoluteString == "https://tabletopledger.com/api/board-games" && request.httpMethod == "POST"
                  && request.value(forHTTPHeaderField: "X-Firebase-AppCheck") == "synthetic"
                  && body == ["operation": "expansions", "gameId": base], "Only the selected game ID goes to the backend")
        let malformed = await client.expansions(for: base)
        try check(malformed == .failure(.unavailable) && proofs == 3 && requests.count == 2 &&
                  failures == [.init(.unavailable, endpoint: .game), .init(.decoding, status: 200, endpoint: .game)],
                  "Never reuse authenticated results or accept a keyless response on the backend route")
        print("PASS: authenticated expansion routing, proof failures, no fallback and game diagnostics")
    }

    private static func testBackendFailures(in root: URL) async throws {
        var refreshes: [Bool] = []
        var failures: [CatalogFailure] = []
        var sent = 0
        let client = BGDBClient(route: .backend(token: { force in
            refreshes.append(force)
            switch refreshes.count {
            case 1: throw URLError(.userAuthenticationRequired)
            case 2: return ""
            case 3: return "invalid\r\nheader"
            default: return "synthetic"
            }
        }), report: { failures.append($0) }) { request in
            sent += 1
            guard request.httpMethod == "POST", request.url?.host == "tabletopledger.com" else {
                throw Failure(description: "Unexpected fallback")
            }
            switch sent {
            case 1: return response(request, "rejected", status: 401)
            case 2: return response(request, "unconfigured", status: 503)
            case 3: return response(request, "", status: 307, headers: ["Location": "https://example.invalid/"])
            case 4: throw URLError(.notConnectedToInternet)
            case 5: return response(request, #"{"provider":"other","data":[]}"#)
            case 6: return response(request, #"{"provider":"bgdb","data":[{"kind":"game","id":"bad","name":"A"}]}"#)
            default: return response(request, #"{"provider":"bgdb","data":[]}"#)
            }
        }
        let url = root.appendingPathComponent("backend-manual.json")
        let store = JournalStore(url: url)
        var session = GameSession(entries: [Entry(playerID: store.me.id)])
        let search = GameTitleSearch { _ in }
        for index in 1...10 {
            session.game = "Synthetic title \(index)"
            search.update(session.game, catalog: client)
            await search.pending?.value
            let entry = search.gameNameEntry(for: session.game)
            try check(entry == .manual(index == 10 ? .noResults : .unavailable) && search.matches.isEmpty
                      && sent == max(0, index - 3), "Proof required, no retry, redirect or fallback, distinct empty result")
            try store.save(session, players: [], gameName: entry)
            let reopened = JournalStore(url: url).data.sessions
            let recent = GameSession.recentTitles(in: reopened, matching: "Synthetic title")
            try check(reopened == [session] && session.bgdb == nil && recent.first?.name == session.game,
                      "Manual saves and local recents survive proof, backend and transport failures")
        }
        try check(refreshes.count == 10 && refreshes.indices.filter { refreshes[$0] } == [4],
                  "Only the next query after 401 forces refresh")
        let unavailable = CatalogFailure(.unavailable)
        let malformed = CatalogFailure(.decoding, status: 200)
        try check(failures == [unavailable, unavailable, unavailable, .init(.http, status: 401),
                               .init(.http, status: 503), .init(.http, status: 307), .init(.transport), malformed, malformed],
                  "Diagnostics distinguish errors from a successful empty search without response text")
        var properties = unavailable.properties
        properties["X-Firebase-AppCheck"] = "synthetic"
        properties["query"] = session.game
        let safe = CatalogFailure.sanitizedProperties(properties)
        try check(safe.count == 3 && safe["failure_category"] as? String == "unavailable"
                  && safe["provider"] as? String == "bgdb" && safe["endpoint"] as? String == "suggest",
                  "Proof diagnostics cannot contain headers or queries")
        print("PASS: missing and rejected proof, no fallback, sanitized failures, manual saves and recovery")
    }

    private static func testBackendCooldownAndCancellation() async throws {
        let proof = Gate()
        var now = Date(timeIntervalSince1970: 0)
        var sent = 0
        var proofs = 0
        var failures: [CatalogFailure] = []
        let client = BGDBClient(route: .backend(token: { _ in
            proofs += 1
            if proofs <= 2 { await proof.pause() }
            return "synthetic"
        }), now: { now }, report: { failures.append($0) }) { request in
            sent += 1
            if sent == 1 { return response(request, "", status: 429, headers: ["Retry-After": "5"]) }
            return response(request, #"{"provider":"bgdb","data":[]}"#)
        }
        let editor = GameTitleSearch { _ in }
        editor.update("Previous title", catalog: client)
        let cancelled = editor.pending
        await proof.waitUntilPaused()
        editor.cancel()
        proof.resume()
        await cancelled?.value
        try check(sent == 0 && failures.isEmpty, "Cancelling during proof acquisition prevents a late request")

        editor.update("Awaiting proof", catalog: client)
        await proof.waitUntilPaused()
        let rejected = await client.suggestions(for: "Another editor")
        proof.resume()
        await editor.pending?.value
        now.addTimeInterval(4)
        let limited = await client.suggestions(for: "Still limited")
        try check(rejected == .rateLimited && limited == .rateLimited
                  && editor.gameNameEntry(for: "Awaiting proof") == .manual(.rateLimited),
                  "A 429 and cooldown during proof acquisition both preserve rate-limit attribution")
        try check(sent == 1 && proofs == 3 && failures == [.init(.rateLimited, status: 429)],
                  "Cooldown blocks pending requests and new proof acquisition across editors")
        now.addTimeInterval(1)
        _ = await client.suggestions(for: "Go")
        try check(sent == 2 && proofs == 4 && failures.count == 1, "Resume on the next edit at Retry-After")
        print("PASS: cancellation during App Check, shared rate limit and cooldown recovery")
    }

    private static func testCachingAndRateLimits() async throws {
        var now = Date(timeIntervalSince1970: 0)
        var headers = ["Cache-Control": "public, max-age=10", "Age": "2"]
        var status = 200
        var calls = 0
        var failures: [CatalogFailure] = []
        let client = BGDBClient(now: { now }, report: { failures.append($0) }) { request in
            calls += 1
            return response(request, sample, status: status, headers: headers)
        }
        _ = await client.suggestions(for: "  D  ")
        try check(calls == 0, "The client also rejects short queries")
        guard case let .games(games, false) = await client.suggestions(for: " Dune ") else {
            throw Failure(description: "Expected fresh games")
        }
        now.addTimeInterval(7)
        let cached = await client.suggestions(for: "Dune")
        try check(!games.isEmpty && cached == .games(games, cached: true) && calls == 1, "Reuse explicitly fresh suggestions")
        now.addTimeInterval(1)
        headers = ["Cache-Control": "max-age=30, NO-STORE"]
        _ = await client.suggestions(for: "Dune")
        _ = await client.suggestions(for: "Dune")
        try check(calls == 3, "Response age affects expiry and no-store prevents reuse")

        status = 429
        headers = ["Retry-After": "7"]
        let rejected = await client.suggestions(for: "Dune")
        now.addTimeInterval(6)
        let search = GameTitleSearch { _ in }
        search.update("Parks Europe", catalog: client)
        await search.pending?.value
        try check(rejected == .rateLimited && search.gameNameEntry(for: "Parks Europe") == .manual(.rateLimited),
                  "Both 429 and cooldown are rate limited")
        let limited = CatalogFailure(.rateLimited, status: 429)
        try check(calls == 4 && failures == [limited], "One failure per cooldown across different titles")
        now.addTimeInterval(1)
        headers = ["Retry-After": "Thu, 01 Jan 1970 00:00:30 GMT"]
        _ = await client.suggestions(for: "Parks")
        now.addTimeInterval(14)
        _ = await client.suggestions(for: "Another")
        try check(calls == 5 && failures == [limited, limited], "A new cooldown honors an HTTP date")
        now.addTimeInterval(1)
        status = 200
        headers = [:]
        let recovered = await client.suggestions(for: "Dune")
        try check(calls == 6 && recovered == .games(games), "Requests resume at Retry-After")
        print("PASS: BGDB cache freshness, no-store and both Retry-After formats")
    }

    private static func testEmptySearchAttribution() async throws {
        let late = Gate()
        var calls = 0
        let client = BGDBClient(now: { Date(timeIntervalSince1970: 0) }, report: { _ in }) { request in
            calls += 1
            switch calls {
            case 2: await late.pause()
            case 3: throw URLError(.timedOut)
            default: break
            }
            return response(request, #"{"data":[{"kind":"family"}]}"#, headers: ["Cache-Control": "max-age=30"])
        }
        let search = GameTitleSearch { _ in }
        search.update("Empty", catalog: client)
        await search.pending?.value
        search.cancel()
        try check(search.gameNameEntry(for: " Empty ") == .manual(.noResults), "A filtered live response can be empty")
        search.update("Empty", catalog: client)
        await search.pending?.value
        try await Task.sleep(for: .milliseconds(200))
        try check(!search.isSearching && search.gameNameEntry(for: "Empty") == .manual(.noResults, cached: true) && calls == 1,
                  "An empty cache hit stays out of the live denominator")

        search.update("Late", catalog: client)
        let first = search.pending
        await late.waitUntilPaused()
        try check(search.gameNameEntry(for: "Late") == .manual(.pending), "New input invalidates the last empty result")
        search.update("Final", catalog: client)
        await search.pending?.value
        late.resume()
        await first?.value
        search.cancel()
        try check(search.gameNameEntry(for: "Final") == .manual(.unavailable),
                  "A stale empty response cannot overwrite the latest failure")
        print("PASS: empty catalog responses, cache hits and stale results after a failure")
    }

    private static func testFailuresAndManualEntry(in root: URL) async throws {
        var failures: [CatalogFailure] = []
        var attempt = 0
        let client = BGDBClient(report: { failures.append($0) }) { request in
            attempt += 1
            switch attempt {
            case 1: throw URLError(.notConnectedToInternet)
            case 2: return response(request, "private response", status: 503)
            case 3: return response(request, #"{"data":[{"kind":"game","name":"Missing ID"}]}"#)
            case 4: throw URLError(.cancelled)
            case 5: return response(request, #"{"data":[]}"#)
            case 6: return response(request, "", status: 204)
            default: return response(request, #"{"data":[{"kind":"expansion","name":"Parks Europe"}]}"#)
            }
        }
        let url = root.appendingPathComponent("manual-titles.json")
        let store = JournalStore(url: url)
        var manual = GameSession(entries: [Entry(playerID: store.me.id)])
        let search = GameTitleSearch { _ in }
        let outcomes: [GameNameEntry.Outcome] = [
            .unavailable, .unavailable, .unavailable, .pending, .noResults, .noResults, .noResults
        ]
        for (index, outcome) in outcomes.enumerated() {
            manual.game = "Synthetic typed name \(index)"
            search.update(manual.game, catalog: client)
            await search.pending?.value
            try check(search.matches.isEmpty, "Failures and empty results leave the field available")
            search.cancel()
            let entry = search.gameNameEntry(for: manual.game)
            try check(search.searchOutcome == outcome && !search.selectedCatalog,
                      "Discarding after cancellation keeps the last eligible lookup for the summary")
            try check(entry == .manual(outcome), "Keep failures, cancelled searches and filtered empty results distinct")
            try store.save(manual, players: [], gameName: entry)
            try check(JournalStore(url: url).data.sessions == [manual] && manual.bgdb == nil,
                      "Unlinked text survives saving and reopening after every lookup outcome")
        }
        try check(failures == [.init(.transport), .init(.http, status: 503), .init(.decoding, status: 200)],
                  "Cancellations, no matches and expansion-only results are silent")
        var properties = failures[1].properties
        properties["url"] = "private"
        properties["q"] = manual.game
        let safe = CatalogFailure.sanitizedProperties(properties)
        try check(safe.count == 4 && safe["provider"] as? String == "bgdb" && safe["endpoint"] as? String == "suggest"
                  && safe["failure_category"] as? String == "http" && safe["http_status"] as? Int == 503,
                  "Diagnostic includes only fixed labels, category and HTTP status")
        properties["failure_category"] = manual.game
        try check(CatalogFailure.sanitizedProperties(properties).isEmpty && failures[0].properties.count == 3,
                  "Reject arbitrary diagnostics and omit unavailable status")
        print("PASS: offline, HTTP, decoding, cancellation, empty results, sanitized diagnostics and free-text saves")
    }

    private static func testSavedGameNames(in root: URL) async throws {
        var events: [ProductEvent] = []
        let url = root.appendingPathComponent("titles.json")
        let store = JournalStore(url: url, analytics: ProductAnalytics { events.append($0) })
        let search = GameTitleSearch { _ in }
        let client = BGDBClient(now: { Date(timeIntervalSince1970: 0) }, report: { _ in }) { request in
            response(request, sample, headers: ["Cache-Control": "max-age=30"])
        }
        var draft = GameSession(entries: [Entry(playerID: store.me.id)])
        func save(_ session: GameSession, using editor: GameTitleSearch, source: SessionCreationSource = .manual) throws {
            try store.save(session, players: [], creationSource: source, gameName: editor.gameNameEntry(for: session.game))
        }

        search.update("Dun", catalog: client)
        await search.pending?.value
        search.didShowMatches()
        let game = search.matches[0]
        search.select(game, from: .catalog, in: &draft)
        try check(search.searchOutcome == .resultsShown && search.selectedCatalog,
                  "Selection survives the dismissal of suggestions")
        try check(events.isEmpty, "Typing, responses, display and selection emit no creation")
        try save(draft, using: search)
        let replay = draft.playAgainDraft()
        try save(replay, using: GameTitleSearch(), source: .playAgain)

        // Start an ordinary log with a linked recent from the saved journal.
        // The UI suite selects this way after relaunch, without a second save.
        guard let recent = GameSession.recentTitles(in: store.data.sessions, matching: "").first else {
            throw Failure(description: "Expected a recent title for the saved edition")
        }
        var newLog = GameSession(entries: [Entry(playerID: store.me.id)])
        search.select(recent, from: .recent, in: &newLog)
        try save(newLog, using: search)
        let reopened = JournalStore(url: url)
        try check(reopened.data.sessions.first(where: { $0.id == newLog.id })?.bgdb == game.bgdb,
                  "Logging a linked recent persists its exact catalog edition")

        // The very same suggestion can appear in both lists.
        var reused = draft.playAgainDraft()
        search.select(game, from: .recent, in: &reused)
        try save(reused, using: search, source: .playAgain)
        var local = GameSession()
        search.select(GameTitleSuggestion(name: game.name, bgdb: nil), from: .recent, in: &local)
        try save(local, using: search)

        var changed = draft.playAgainDraft()
        changed.game = "Dun"
        search.update(changed.game, catalog: client)
        await search.pending?.value
        search.didShowMatches()
        search.cancel()
        try save(changed, using: search, source: .playAgain)

        var selected = draft.playAgainDraft()
        search.update("Dun", catalog: client)
        await search.pending?.value
        search.select(search.matches[1], from: .catalog, in: &selected)
        try save(selected, using: search, source: .playAgain)
        selected.game = "Manual edit"
        search.update(selected.game, catalog: nil)
        try save(selected, using: search)
        try check(events == [
            .sessionCreated(source: .manual, scoreMode: .single, gameName: .catalogSearch(cached: false), catalogLinked: true),
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .playAgain, catalogLinked: true),
            .sessionCreated(source: .manual, scoreMode: .single, gameName: .recent, catalogLinked: true),
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .recent, catalogLinked: true),
            .sessionCreated(source: .manual, scoreMode: .single, gameName: .recent, catalogLinked: false),
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .manual(.resultsShown, cached: true), catalogLinked: false),
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .catalogSearch(cached: true), catalogLinked: true)
        ], "One creation per insert with independent launch source, final choice and saved reference, none for edits")
        print("PASS: saved catalog, recent, inherited and changed Play Again names, cache and edit isolation")
    }

    private static func testGameNameProperties() throws {
        let cases: [(GameNameEntry, Bool, String, String?, Bool?)] = [
            (.recent, true, "linked_recent", nil, nil),
            (.recent, false, "unlinked_recent", nil, nil),
            (.playAgain, true, "play_again", nil, nil),
            (.playAgain, false, "play_again", nil, nil),
            (.catalogSearch(cached: false), true, "catalog_search", nil, false),
            (.manual(.notSearched), false, "manual", "not_searched", nil),
            (.manual(.pending), false, "manual", "pending", nil),
            (.manual(.unavailable), false, "manual", "unavailable", nil),
            (.manual(.rateLimited), false, "manual", "rate_limited", nil),
            (.manual(.noResults), false, "manual", "no_results", false),
            (.manual(.resultsShown, cached: true), false, "manual", "results_shown", true)
        ]
        for (entry, linked, source, outcome, cached) in cases {
            let event = ProductEvent.sessionCreated(source: .manual, scoreMode: .single, gameName: entry,
                                                    catalogLinked: linked).sdkCapture
            var expected: [String: Any] = ["game_name_source": source, "catalog_linked": linked]
            if source == "catalog_search" || (outcome != nil && outcome != "not_searched") {
                expected["catalog_provider"] = "bgdb"
            }
            expected["catalog_search_outcome"] = outcome
            expected["catalog_search_cached"] = cached
            var input = event.properties
            input["query"] = "Synthetic private text"
            input["id"] = "private"
            try check(NSDictionary(dictionary: expected).isEqual(to: GameNameEntry.sanitizedProperties(input)),
                      "Only bounded title attribution survives the SDK filter")
            expected["source"] = "manual"
            expected["score_mode"] = "single"
            try check(event.name == "session_created" && NSDictionary(dictionary: expected).isEqual(to: event.properties),
                      "Exact creation properties, with no search strings or identities")
        }
        for key in ["game_name_source", "catalog_linked", "catalog_provider", "catalog_search_outcome", "catalog_search_cached"] {
            var input = GameNameEntry.manual(.noResults).properties(linked: false)
            input[key] = "Synthetic private text"
            try check(GameNameEntry.sanitizedProperties(input).isEmpty, "Reject non-allowlisted values")
        }
        print("PASS: bounded game-name properties and SDK filtering")
    }

    private static func testCatalogPersistence(_ games: [GameTitleSuggestion], in root: URL) async throws {
        let url = root.appendingPathComponent("linked.json")
        let store = JournalStore(url: url)
        var selected = GameSession(entries: [Entry(playerID: store.me.id)])
        selected.selectGame(games[1])
        try store.save(selected, players: [])
        let saved = JournalStore(url: url).data.sessions.first
        try check(saved == selected && saved?.game == "Dune" && saved?.bgdb?.id == "b",
                  "Save the name and reference separately")
        try check(saved?.playAgainDraft().bgdb == games[1].bgdb, "Play Again preserves the link")

        let cloud = SyntheticJournalCloud()
        let other = JournalStore(url: root.appendingPathComponent("other.json"))
        let firstSync = JournalSync(store: store, cloud: cloud)
        let secondSync = JournalSync(store: other, cloud: cloud)
        try await firstSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        try check(firstSync.status == .upToDate && secondSync.status == .upToDate &&
                  other.data.sessions.first?.bgdb == selected.bgdb, "The link survives simulated sync")

        let legacy = GameSession(game: selected.game, date: selected.date)
        var newer = legacy
        newer.selectGame(games[0])
        let recent = GameSession.recentTitles(in: [selected, selected, legacy, newer], matching: "dune")
        try check(recent == [games[1], GameTitleSuggestion(name: "Dune", bgdb: nil), games[0]],
                  "Recents keep different editions and unlinked historical titles separate")
        var draft = GameSession()
        draft.selectGame(recent[0])
        try check(draft.bgdb == selected.bgdb, "A recent selection copies its exact link")
        draft.selectGame(recent[1])
        try check(draft.bgdb == nil, "Selecting identical unlinked text clears the link")
        draft.selectGame(recent[2])
        draft.game = ""
        try check(draft.bgdb == nil, "Clearing a title drops the link")
        selected.game = "Typed edit"
        selected.game = "Dune"
        try store.save(selected, players: [])
        await firstSync.refresh()
        await secondSync.refresh()
        try check(selected.bgdb == nil && other.data.sessions.first?.bgdb == nil && other.data.sessions.count == 1,
                  "Typing the same name again cannot resurrect a stale link locally or in sync")
        print("PASS: linked saves, recents, manual edits, Play Again and synthetic sync")
    }
}
