import Foundation
import Observation

/// Each editor owns its pending query. Editors share the catalog's cache and rate limit.
@MainActor @Observable
final class GameTitleSearch {
    enum Selection { case recent, catalog }

    private(set) var matches: [GameTitleSuggestion] = []
    private(set) var isSearching = false
    @ObservationIgnored private var indicatorDelay: Task<Void, Never>?
    @ObservationIgnored private var cached = false
    @ObservationIgnored private var query: String?
    @ObservationIgnored private(set) var selectedCatalog = false
    @ObservationIgnored private(set) var searchOutcome: GameNameEntry.Outcome = .notSearched
    @ObservationIgnored private var entry: GameNameEntry? {
        didSet {
            switch entry {
            case .catalogSearch: selectedCatalog = true
            case let .manual(outcome, _) where outcome != .notSearched: searchOutcome = outcome
            default: break
            }
        }
    }
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    private let sleep: (Duration) async throws -> Void

    init(sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func update(_ text: String, catalog: BGDBClient?) {
        let normalized = BGDBClient.query(from: text)
        // Whitespace around the same query doesn't invalidate its visible results.
        if pending != nil, query == normalized, catalog != nil { return }
        cancel()
        query = normalized
        entry = .manual(.notSearched)
        guard let catalog, let query else { return }
        entry = .manual(.pending)
        pending = Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(300)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.indicatorDelay = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.isSearching = true
            }
            let results = await catalog.suggestions(for: query)
            // Even a transport that ignores cancellation cannot replace a newer result.
            guard !Task.isCancelled, let self else { return }
            self.hideIndicator()
            switch results {
            case let .games(games, cached):
                self.cached = cached
                self.matches = games
                if games.isEmpty { self.entry = .manual(.noResults, cached: cached) }
            case .unavailable:
                self.entry = .manual(.unavailable)
            case .rateLimited:
                self.entry = .manual(.rateLimited)
            case .cancelled:
                break // No settled response for this query.
            }
        }
    }

    func didShowMatches() {
        guard !matches.isEmpty else { return }
        entry = .manual(.resultsShown, cached: cached)
    }

    func select(_ suggestion: GameTitleSuggestion, from list: Selection, in session: inout GameSession) {
        entry = list == .recent ? .recent : .catalogSearch(cached: cached)
        query = BGDBClient.query(from: suggestion.name)
        session.selectGame(suggestion)
        cancel()
    }

    // An untouched draft inherits the editor's creation source. Never forward the query.
    func gameNameEntry(for title: String) -> GameNameEntry? {
        guard let entry else { return nil }
        return query == BGDBClient.query(from: title) ? entry : .manual(.notSearched)
    }

    private func hideIndicator() {
        indicatorDelay?.cancel()
        indicatorDelay = nil
        isSearching = false
    }

    // Blur and Done dismiss the choices, but the save still needs the final outcome.
    func cancel() {
        pending?.cancel()
        pending = nil
        hideIndicator()
        matches = []
    }
}

enum CatalogReadError: Error {
    case offline, rateLimited, unavailable
}

/// Only an explicit selection or opening the picker for an existing link starts a read.
/// The editor owns the visible result, including when no reusable cache is allowed.
@MainActor @Observable
final class ExpansionLookup {
    private(set) var result: Result<[SessionExpansion], CatalogReadError>?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    private var gameID: String?

    func select(_ reference: BGDBReference?, catalog: BGDBClient?) {
        guard reference?.id != gameID else { return }
        cancel()
        guard let id = reference?.id else { return }
        gameID = id
        guard let catalog else {
            result = .failure(.unavailable)
            return
        }
        pending = Task { [weak self] in
            let response = await catalog.expansions(for: id)
            guard !Task.isCancelled else { return }
            self?.result = response
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        gameID = nil
        result = nil
    }
}

@MainActor
final class BGDBClient {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    // The provider meters suggestion and individual game reads separately.
    private final class Bucket<Match> {
        let endpoint: CatalogFailure.Endpoint
        var retryAt = Date.distantPast
        var cache: [String: (expires: Date, matches: [Match])] = [:]

        init(_ endpoint: CatalogFailure.Endpoint) {
            self.endpoint = endpoint
        }
    }

    enum Route {
        #if !os(iOS) || targetEnvironment(simulator)
        case keyless
        #endif
        case backend(token: @MainActor (_ forcingRefresh: Bool) async throws -> String)
    }

    private let route: Route
    private var refreshProof = false
    private let send: Transport
    private let now: () -> Date
    private let report: (CatalogFailure) -> Void
    private let titles = Bucket<GameTitleSuggestion>(.suggest)
    private let games = Bucket<SessionExpansion>(.game)
    private var gameReads: [String: Task<Result<[SessionExpansion], CatalogReadError>, Never>] = [:]

    var usesBackend: Bool {
        if case .backend = route { return true }
        return false
    }

    #if !os(iOS) || targetEnvironment(simulator)
    convenience init(now: @escaping () -> Date = Date.init,
                     report: @escaping (CatalogFailure) -> Void, send: @escaping Transport) {
        self.init(route: .keyless, now: now, report: report, send: send)
    }
    #endif

    init(route: Route, now: @escaping () -> Date = Date.init,
         report: @escaping (CatalogFailure) -> Void, send: @escaping Transport) {
        self.route = route
        self.now = now
        self.report = report
        self.send = send
    }

    static func live(consent: AnalyticsConsent?) -> BGDBClient {
        #if os(iOS) && (!targetEnvironment(simulator) || (DEBUG && LEDGER_LOCAL_CATALOG_DEBUG))
        let route = Route.backend(token: CatalogAppCheck.token)
        #else
        let route = Route.keyless
        #endif
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        return BGDBClient(route: route, report: { consent?.captureCatalogFailure($0) }) { request in
            try await session.data(for: request)
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func query(from text: String) -> String? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.count >= 2 ? query : nil
    }

    private func request(for key: String, endpoint: CatalogFailure.Endpoint) async throws -> URLRequest? {
        switch (route, endpoint) {
        #if !os(iOS) || targetEnvironment(simulator)
        case (.keyless, .game):
            guard let url = URL(string: "https://api.theboardgamedb.com/v1/games/\(key)") else { return nil }
            return URLRequest(url: url)
        case (.keyless, .suggest):
            var components = URLComponents(string: "https://api.theboardgamedb.com/v1/suggest")!
            components.queryItems = [URLQueryItem(name: "q", value: key), URLQueryItem(name: "limit", value: "10")]
            // A literal plus is otherwise interpreted as a space by form-style decoders.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = components.url else { return nil }
            return URLRequest(url: url)
        #endif
        case (.backend(let token), _):
            let body: [String: String]
            switch endpoint {
            case .suggest:
                guard key.utf16.count <= 100, key.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                body = ["operation": "search", "query": key]
            case .game:
                guard UUID(uuidString: key) != nil else { return nil }
                body = ["operation": "expansions", "gameId": key]
            }
            let forceRefresh = refreshProof
            let proof = try await token(forceRefresh)
            guard !proof.isEmpty, proof.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw URLError(.userAuthenticationRequired)
            }
            if forceRefresh { refreshProof = false }
            let url = URL(string: "https://tabletopledger.com/api/board-games")!
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(proof, forHTTPHeaderField: "X-Firebase-AppCheck")
            request.httpBody = try JSONEncoder().encode(body)
            return request
        }
    }

    private func failure<Match>(_ error: Error, as category: CatalogFailure.Category,
                                bucket: Bucket<Match>) -> ReadResult<Match> {
        guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else {
            return .cancelled
        }
        report(.init(category, endpoint: bucket.endpoint))
        return .failure((error as? URLError)?.code == .notConnectedToInternet ? .offline : .unavailable)
    }

    enum Suggestions: Equatable {
        case games([GameTitleSuggestion], cached: Bool = false)
        case rateLimited, unavailable, cancelled
    }

    func suggestions(for text: String) async -> Suggestions {
        guard let query = Self.query(from: text), !Task.isCancelled else { return .cancelled }
        let result = await read(key: query, bucket: titles) { data in
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard !usesBackend || envelope.isBackendSearch else { throw URLError(.badServerResponse) }
            var seen = Set<GameTitleSuggestion.ID>()
            return Array(envelope.data.compactMap(\.game).filter { seen.insert($0.id).inserted }.prefix(5))
        }
        switch result {
        case let .success(games, cached): return .games(games, cached: cached)
        case .failure(.rateLimited): return .rateLimited
        case .failure(.offline), .failure(.unavailable): return .unavailable
        case .cancelled: return .cancelled
        }
    }

    func expansions(for id: String) async -> Result<[SessionExpansion], CatalogReadError> {
        // An imported ID must be a single path segment, never a query or path.
        guard !Task.isCancelled, !id.isEmpty,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return .failure(.unavailable)
        }
        if let current = gameReads[id] { return await current.value }
        // Several editors can await the same request. Each ignores its own stale result.
        let task = Task<Result<[SessionExpansion], CatalogReadError>, Never> {
            defer { gameReads[id] = nil }
            let result = await read(key: id, bucket: games) { data in
                let rows: [GameDetail.Expansion]
                if usesBackend {
                    let envelope = try JSONDecoder().decode(BackendExpansions.self, from: data)
                    guard envelope.provider == "bgdb", envelope.data.allSatisfy({
                        $0.kind == "expansion" && UUID(uuidString: $0.id.value) != nil
                    }) else { throw URLError(.badServerResponse) }
                    rows = envelope.data
                } else {
                    let game = try JSONDecoder().decode(GameDetail.self, from: data).data
                    guard game.id.value == id else { throw URLError(.badServerResponse) }
                    rows = game.relations.expansions
                }
                var seen: Set<String> = [id]
                return rows.compactMap { row in
                    let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, seen.insert(row.id.value).inserted else { return nil }
                    return SessionExpansion(bgdbID: row.id.value, name: name)
                }
            }
            switch result {
            case let .success(expansions, _): return .success(expansions)
            case let .failure(error): return .failure(error)
            case .cancelled: return .failure(.unavailable)
            }
        }
        gameReads[id] = task
        return await task.value
    }

    private enum ReadResult<Match> {
        case success([Match], cached: Bool = false)
        case failure(CatalogReadError)
        case cancelled
    }

    private func read<Match>(key: String, bucket: Bucket<Match>,
                             decode: (Data) throws -> [Match]) async -> ReadResult<Match> {
        let start = now()
        bucket.cache = bucket.cache.filter { $0.value.expires > start }
        if let cached = bucket.cache[key] { return .success(cached.matches, cached: true) }
        guard start >= bucket.retryAt else { return .failure(.rateLimited) }

        let request: URLRequest
        do {
            guard let prepared = try await self.request(for: key, endpoint: bucket.endpoint) else {
                return .failure(.unavailable)
            }
            request = prepared
        } catch {
            return failure(error, as: .unavailable, bucket: bucket)
        }
        // Proof acquisition can outlive the request or overlap another editor's 429.
        guard !Task.isCancelled else { return .cancelled }
        guard now() >= bucket.retryAt else { return .failure(.rateLimited) }
        do {
            let (data, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let status = http.statusCode
            let received = now()
            // Never retry a rejected read. Refresh proof on the next request.
            if usesBackend && status == 401 { refreshProof = true }
            let remaining = http.value(forHTTPHeaderField: "RateLimit-Remaining")
                ?? http.value(forHTTPHeaderField: "X-RateLimit-Remaining")
            if status == 429 || remaining == "0" {
                let alreadyLimited = received < bucket.retryAt
                bucket.retryAt = max(bucket.retryAt, Self.retryDate(http, received: received))
                if status == 429 {
                    if !alreadyLimited && !Task.isCancelled {
                        report(.init(.rateLimited, status: status, endpoint: bucket.endpoint))
                    }
                    return .failure(.rateLimited)
                }
            }
            guard !Task.isCancelled else { return .cancelled }
            guard (200...299).contains(status) else {
                report(.init(.http, status: status, endpoint: bucket.endpoint))
                return .failure(.unavailable)
            }
            guard let matches = status == 204 ? [] : try? decode(data) else {
                report(.init(.decoding, status: status, endpoint: bucket.endpoint))
                return .failure(.unavailable)
            }
            // Leave authenticated caching to the server. Never retain POST queries or proofs here.
            if !usesBackend, let expires = Self.expiration(http, received: received), expires > received {
                if bucket.cache.count >= 32, let oldest = bucket.cache.min(by: { $0.value.expires < $1.value.expires }) {
                    bucket.cache.removeValue(forKey: oldest.key)
                }
                bucket.cache[key] = (expires, matches)
            }
            return .success(matches)
        } catch {
            return failure(error, as: .transport, bucket: bucket)
        }
    }

    private static func retryDate(_ response: HTTPURLResponse, received: Date) -> Date {
        if let retry = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) {
            if let seconds = Int(retry), seconds >= 0 { return received.addingTimeInterval(TimeInterval(seconds)) }
            if let date = httpDate(retry) { return date }
        }
        if let reset = response.value(forHTTPHeaderField: "RateLimit-Reset").flatMap(Int.init), reset > 0 {
            return received.addingTimeInterval(TimeInterval(reset))
        }
        if let epoch = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init),
           epoch > received.timeIntervalSince1970 {
            return Date(timeIntervalSince1970: epoch)
        }
        return received.addingTimeInterval(60)
    }

    private static func httpDate(_ text: String) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return parser.date(from: text)
    }

    // Only retain explicitly fresh results in memory, including empty result sets.
    private static func expiration(_ response: HTTPURLResponse, received: Date) -> Date? {
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        guard !directives.contains(where: { $0.hasPrefix("no-store") || $0.hasPrefix("no-cache") }),
              response.value(forHTTPHeaderField: "Vary") != "*" else { return nil }
        let date = response.value(forHTTPHeaderField: "Date").flatMap(httpDate) ?? received
        let age = response.value(forHTTPHeaderField: "Age").flatMap(TimeInterval.init) ?? 0
        let lifetime: TimeInterval
        if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }) {
            guard let seconds = Int(maxAge.dropFirst("max-age=".count)) else { return nil }
            lifetime = TimeInterval(seconds)
        } else if let expires = response.value(forHTTPHeaderField: "Expires").flatMap(httpDate) {
            lifetime = expires.timeIntervalSince(date)
        } else {
            return nil
        }
        return received.addingTimeInterval(lifetime - max(0, age, received.timeIntervalSince(date)))
    }

    private struct BackendExpansions: Decodable {
        let provider: String
        let data: [GameDetail.Expansion]
    }

    private struct GameDetail: Decodable {
        struct Game: Decodable {
            let id: CatalogID
            let relations: Relations
        }

        struct Relations: Decodable {
            let expansions: [Expansion]
        }

        struct Expansion: Decodable {
            let kind: String?
            let id: CatalogID
            let name: String
        }

        let data: Game
    }

    private struct CatalogID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int64.self) {
                value = String(number)
            } else {
                value = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !value.isEmpty else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Missing catalog ID")
            }
        }
    }

    private struct Envelope: Decodable {
        let provider: String?
        let data: [Item]

        var isBackendSearch: Bool {
            provider == "bgdb" && data.compactMap(\.game).allSatisfy { game in
                guard let id = game.bgdb?.id else { return false }
                return UUID(uuidString: id) != nil
            }
        }
    }

    private struct Item: Decodable {
        let game: GameTitleSuggestion?
        private enum CodingKeys: CodingKey { case kind, id, name, yearPublished }

        init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: CodingKeys.self)
            guard try row.decode(String.self, forKey: .kind) == "game" else {
                game = nil
                return
            }
            let id = try row.decode(CatalogID.self, forKey: .id).value
            let name = try row.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .name, in: row, debugDescription: "Missing game identity")
            }
            let year: Int?
            if let text = try? row.decode(String.self, forKey: .yearPublished) {
                year = Int(text)
            } else {
                year = try row.decodeIfPresent(Int.self, forKey: .yearPublished)
            }
            game = GameTitleSuggestion(name: name, bgdb: BGDBReference(id: id, yearPublished: year))
        }
    }
}
