import Foundation

enum DiagnosticCorrelation {
    static func identifier(_ value: Any?, enabled: Bool) -> String? {
        guard enabled, let id = value as? String, UUID(uuidString: id) != nil else { return nil }
        return id
    }
}

struct CatalogFailure: Equatable {
    enum Endpoint: String {
        case suggest, game
    }

    enum Category: String {
        case transport, http, decoding, unavailable
        case rateLimited = "rate_limited"
    }

    let endpoint: Endpoint
    let category: Category
    let status: Int?

    init(_ category: Category, status: Int? = nil, endpoint: Endpoint = .suggest) {
        self.endpoint = endpoint
        self.category = category
        self.status = status.flatMap { (100...599).contains($0) ? $0 : nil }
    }

    var properties: [String: Any] {
        var values: [String: Any] = [
            "provider": "bgdb", "endpoint": endpoint.rawValue, "failure_category": category.rawValue
        ]
        values["http_status"] = status
        return values
    }

    // Rebuild only the permitted fields at the SDK boundary.
    static func sanitizedProperties(_ input: [String: Any]) -> [String: Any] {
        guard input["provider"] as? String == "bgdb",
              let label = input["endpoint"] as? String, let endpoint = Endpoint(rawValue: label),
              let value = input["failure_category"] as? String,
              let category = Category(rawValue: value) else { return [:] }
        return CatalogFailure(category, status: input["http_status"] as? Int, endpoint: endpoint).properties
    }
}

enum SessionCreationSource: String, Encodable {
    case manual
    case playAgain = "play_again"
}

// Editor-only attribution. The event carries no query, title or catalog identity.
enum GameNameEntry: Equatable {
    enum Outcome: String, CaseIterable {
        case notSearched = "not_searched"
        case pending, unavailable
        case rateLimited = "rate_limited"
        case noResults = "no_results"
        case resultsShown = "results_shown"
    }

    case manual(Outcome, cached: Bool = false)
    case catalogSearch(cached: Bool)
    case recent
    case playAgain

    func properties(linked: Bool) -> [String: Any] {
        var values: [String: Any] = ["catalog_linked": linked]
        switch self {
        case let .manual(outcome, cached):
            values["game_name_source"] = "manual"
            values["catalog_search_outcome"] = outcome.rawValue
            if outcome != .notSearched { values["catalog_provider"] = "bgdb" }
            if outcome == .resultsShown || outcome == .noResults { values["catalog_search_cached"] = cached }
        case let .catalogSearch(cached):
            values["game_name_source"] = "catalog_search"
            values["catalog_provider"] = "bgdb"
            values["catalog_search_cached"] = cached
        case .recent:
            values["game_name_source"] = linked ? "linked_recent" : "unlinked_recent"
        case .playAgain:
            values["game_name_source"] = "play_again"
        }
        return values
    }

    // Reconstruct only valid, bounded combinations at the SDK boundary.
    static func sanitizedProperties(_ input: [String: Any]) -> [String: Any] {
        guard let linked = input["catalog_linked"] as? Bool,
              let source = input["game_name_source"] as? String else { return [:] }
        let entry: Self
        switch source {
        case "manual" where !linked:
            guard let raw = input["catalog_search_outcome"] as? String,
                  let outcome = Outcome(rawValue: raw) else { return [:] }
            if outcome == .resultsShown || outcome == .noResults {
                guard let cached = input["catalog_search_cached"] as? Bool else { return [:] }
                entry = .manual(outcome, cached: cached)
            } else {
                entry = .manual(outcome)
            }
        case "catalog_search" where linked:
            guard let cached = input["catalog_search_cached"] as? Bool else { return [:] }
            entry = .catalogSearch(cached: cached)
        case "linked_recent" where linked, "unlinked_recent" where !linked:
            entry = .recent
        case "play_again":
            entry = .playAgain
        default:
            return [:]
        }
        let values = entry.properties(linked: linked)
        guard values["catalog_provider"] == nil || input["catalog_provider"] as? String == "bgdb" else { return [:] }
        return values
    }
}

struct FeatureAdoption: Equatable {
    static let eventName = "feature_adoption"
    let syncEnabled: Bool
    let hasRenamedLocally: Bool?

    var properties: [String: Any] {
        [
            "icloud_sync_enabled": syncEnabled,
            "display_name_ever_changed": hasRenamedLocally.map { $0 ? "yes" : "no" } ?? "unknown"
        ]
    }

    // This event has its own strict allowlist, independent of other usage events.
    static func sanitizedProperties(_ input: [String: Any]) -> [String: Any]? {
        guard let enabled = input["icloud_sync_enabled"] as? Bool,
              let history = input["display_name_ever_changed"] as? String,
              ["yes", "no", "unknown"].contains(history) else { return nil }
        return ["icloud_sync_enabled": enabled, "display_name_ever_changed": history]
    }
}

enum EditorStage: String, CaseIterable {
    case gameLookup = "game_lookup"
    case players, scoring, review
}

enum UsageSurface: String, CaseIterable {
    case inbox, recap
    case inviteLink = "invite_link"
    case connections = "sharing_connections"
}

enum InviteFailure: String, CaseIterable {
    case account, offline, unavailable, conflict, invalid, unknown

    init(_ error: Error) {
        switch error as? JournalCloudError {
        case .signedOut, .accountChanged: self = .account
        case .offline: self = .offline
        case .unavailable: self = .unavailable
        case .conflict: self = .conflict
        case .invalidRecord: self = .invalid
        default: self = .unknown
        }
    }
}

enum RequestKind: String, CaseIterable {
    case connection
    case playerMatch = "player_match"
}
enum RequestAction: String, CaseIterable {
    case requested, approved, accepted, declined, withdrawn, disconnected
}
enum UsagePrompt: String, CaseIterable {
    case sync
    case displayName = "display_name"
}
enum PromptAction: String, CaseIterable {
    case shown, accept, skip, cancel
    case continued = "continue"
}

enum FilterType: String, CaseIterable {
    case game, outcome, player, date, shared
}

extension SessionFilters {
    var activeTypes: [FilterType] {
        var types: [FilterType] = []
        if gameTitle != nil { types.append(.game) }
        if outcome != nil { types.append(.outcome) }
        if playerID != nil { types.append(.player) }
        if playDate != nil { types.append(.date) }
        if sharedOnly { types.append(.shared) }
        return types
    }
}

// One lifetime per presented editor, including when a child sheet covers it.
struct EditorUsage {
    private var started = false
    private var finished = false
    var stage: EditorStage = .gameLookup

    mutating func start(new: Bool, source: SessionCreationSource) -> ProductEvent? {
        guard !started else { return nil }
        started = true
        return new ? .draftStarted(source) : nil
    }

    mutating func finish(selected: Bool, outcome: GameNameEntry.Outcome) -> ProductEvent? {
        guard !finished else { return nil }
        finished = true
        return .catalogSummary(selected ? nil : outcome)
    }
}

enum ProductEvent: Equatable {
    case inviteCreated
    case inviteShareCompleted
    case inviteAcceptance(UsageSurface, InviteFailure?)
    case receivedRecapOpened
    case receivedStats(Bool)
    case request(RequestKind, RequestAction, UsageSurface)
    case draftStarted(SessionCreationSource)
    case catalogSummary(GameNameEntry.Outcome?) // nil denotes a catalog selection
    case expansionSelected(catalog: Bool)
    case filtersApplied([FilterType])
    case prompt(UsagePrompt, PromptAction)
    case featureAdoption(FeatureAdoption)
    case profileNameChanged
    case sessionCreated(source: SessionCreationSource, scoreMode: ScoreFormat, gameName: GameNameEntry, catalogLinked: Bool)
    case playAgainUsed
    case sessionEditorDiscarded(source: SessionCreationSource, stage: EditorStage? = nil)
    case recapShareCompleted
}

struct ProductAnalytics {
    let consent: AnalyticsConsent?
    let capture: @MainActor (ProductEvent) -> Void
    static let disabled = ProductAnalytics { _ in }

    init(_ capture: @escaping @MainActor (ProductEvent) -> Void) {
        consent = nil
        self.capture = capture
    }

    @MainActor init(consent: AnalyticsConsent) {
        self.consent = consent
        capture = consent.capture
    }

    @MainActor func captureWriteFailure(_ operation: JournalWriteOperation) {
        consent?.captureWriteFailure(operation)
    }

    func gated(by isEnabled: @escaping () -> Bool) -> Self {
        ProductAnalytics { event in
            if isEnabled() { capture(event) }
        }
    }

    // Only the production bundle offers the opt-in. Simulator and preview
    // builds must use a separately configured synthetic test journal.
    static let productionBundleID = "app.luis.GameJournal"
    static let preferenceKey = "shareOptionalProductAnalytics"
}

extension ProductEvent {
    static let usageFields: [String: [String: [String]]] = [
        "private_invite_created": [:], "private_invite_share_completed": [:], "received_recap_opened": [:],
        "private_invite_acceptance": ["surface": ["inbox", "invite_link"], "outcome": ["accepted", "failed"],
                                      "failure_category": InviteFailure.allCases.map { $0.rawValue }],
        "received_stats_changed": ["state": ["enabled", "disabled"]],
        "sharing_request": ["kind": RequestKind.allCases.map { $0.rawValue },
                            "action": RequestAction.allCases.map { $0.rawValue },
                            "surface": UsageSurface.allCases.map { $0.rawValue }],
        "session_draft_started": ["source": ["manual", "play_again"]],
        "session_editor_discarded": ["source": ["manual", "play_again"], "stage": EditorStage.allCases.map { $0.rawValue }],
        "catalog_search_summary": ["outcome": GameNameEntry.Outcome.allCases.map { $0.rawValue } + ["selected"]],
        "expansion_selected": ["source": ["manual", "catalog"]],
        "session_filters_applied": [:],
        "feature_prompt": ["kind": UsagePrompt.allCases.map { $0.rawValue },
                           "action": PromptAction.allCases.map { $0.rawValue }]
    ]

    static func usageProperties(_ name: String, _ input: [String: Any]) -> [String: Any] {
        if name == "session_filters_applied" {
            let raw = input["filter_types"] as? [String] ?? []
            let types = FilterType.allCases.filter { raw.contains($0.rawValue) }
            return ProductEvent.filtersApplied(types).sdkCapture.properties
        }
        var result: [String: Any] = [:]
        for (key, allowed) in usageFields[name] ?? [:] {
            if let value = input[key] as? String, allowed.contains(value) { result[key] = value }
        }
        return result
    }

    var sdkCapture: (name: String, properties: [String: Any]) {
        switch self {
        case let .featureAdoption(state):
            (FeatureAdoption.eventName, state.properties)
        case .profileNameChanged:
            ("profile_name_changed", [:])
        case let .sessionCreated(source, scoreMode, gameName, linked):
            ("session_created", gameName.properties(linked: linked).merging(
                ["source": source.rawValue, "score_mode": scoreMode.rawValue]
            ) { _, value in value })
        case .playAgainUsed:
            ("play_again_used", [:])
        case let .sessionEditorDiscarded(source, stage):
            ("session_editor_discarded", ["source": source.rawValue].merging(
                stage.map { ["stage": $0.rawValue] } ?? [:]) { _, value in value })
        case .inviteCreated:
            ("private_invite_created", [:])
        case .inviteShareCompleted:
            ("private_invite_share_completed", [:])
        case let .inviteAcceptance(surface, failure):
            ("private_invite_acceptance", ["surface": surface.rawValue,
                "outcome": failure == nil ? "accepted" : "failed"].merging(
                    failure.map { ["failure_category": $0.rawValue] } ?? [:]) { _, value in value })
        case .receivedRecapOpened:
            ("received_recap_opened", [:])
        case let .receivedStats(enabled):
            ("received_stats_changed", ["state": enabled ? "enabled" : "disabled"])
        case let .request(kind, action, surface):
            ("sharing_request", ["kind": kind.rawValue, "action": action.rawValue, "surface": surface.rawValue])
        case let .draftStarted(source):
            ("session_draft_started", ["source": source.rawValue])
        case let .catalogSummary(outcome):
            ("catalog_search_summary", ["outcome": outcome?.rawValue ?? "selected"])
        case let .expansionSelected(catalog):
            ("expansion_selected", ["source": catalog ? "catalog" : "manual"])
        case let .filtersApplied(types):
            ("session_filters_applied", ["filter_count": types.count, "filter_types": types.map { $0.rawValue }])
        case let .prompt(prompt, action):
            ("feature_prompt", ["kind": prompt.rawValue, "action": action.rawValue])
        case .recapShareCompleted:
            ("recap_share_completed", [:])
        }
    }
}

#if os(iOS)
import PostHog

#if !DEBUG && !targetEnvironment(simulator)
extension ProductAnalytics {
    @MainActor
    static func forProductionApp(bundleID: String?) -> Self {
        guard bundleID == productionBundleID else { return .disabled }
        return ProductAnalytics(consent: AnalyticsConsent(defaults: .standard) {
            PostHogConsentSink(bundleID: productionBundleID)
        })
    }
}

@MainActor
private final class PostHogConsentSink: AnalyticsSink {
    // Public PostHog project ingestion token, not an account credential.
    private static let projectToken = "phc_wJXNaQwUcPyxjb3ij7k8oZ5YaDcE8JkuJr6wVsYroxbE"
    private static let purgePreference = "postHogQueuesNeedConsentPurge"
    private let bundleID: String
    private let generation = UUID().uuidString
    private var started = false

    init(bundleID: String) {
        self.bundleID = bundleID
        if UserDefaults.standard.bool(forKey: Self.purgePreference) {
            guard discardQueues() else { return }
            UserDefaults.standard.removeObject(forKey: Self.purgePreference)
        }
        let config = PostHogConfig(projectToken: Self.projectToken, host: "https://us.i.posthog.com")
        config.captureApplicationLifecycleEvents = true
        config.captureScreenViews = false // SwiftUI views explicitly name their screens.
        config.captureElementInteractions = false
        config.captureSwiftUIElementInteractions = false
        config.capturePushNotificationOpened = false
        config.capturePushNotificationSubscriptions = false
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.setDefaultPersonProperties = false
        config.personProfiles = .never
        config.disableGeoIp = true
        config.sessionReplay = false
        config.surveys = false
        config.errorTrackingConfig.autoCapture = true
        // True only when the validated build AND the refreshed analytics consent
        // enable replay. Do not attach additional IDs under the previous consent.
        let diagnosticLinksEnabled = config.sessionReplay
        config.setBeforeSend { (event: PostHogEvent) -> PostHogEvent? in
            let issuedEvents: Set<String> = [
                FeatureAdoption.eventName, "Application Installed", "Application Updated", "Application Opened",
                "Application Backgrounded", "$screen", "$exception", "session_created",
                "session_saved", "play_again_used", "session_editor_discarded",
                "player_added_to_session", "player_removed_from_session", "session_photo_added",
                "score_format_changed", "score_category_added", "session_recap_opened",
                "session_recap_share_tapped", "recap_share_completed", "session_filters_applied", "profile_name_changed"
            ]
            guard issuedEvents.contains(event.event) || ProductEvent.usageFields[event.event] != nil else { return nil }
            let keys: Set<String> = [
                "$lib", "$lib_version", "$app_version", "$app_build", "$os_name", "$os_version",
                "$screen_name", "from_background", "source", "score_mode", "is_edit", "player_count",
                "winner_count", "score_format", "score_category_count", "has_photo", "has_notes",
                "is_new_player", "includes_photo", "filter_count", "operation",
                "$exception_list", "$exception_level", "$exception_source", "$debug_images"
            ]
            var properties = event.properties.filter { keys.contains($0.key) }
            if ProductEvent.usageFields[event.event] != nil {
                properties = ProductEvent.usageProperties(event.event, event.properties)
            }
            if event.event == FeatureAdoption.eventName {
                guard let state = FeatureAdoption.sanitizedProperties(event.properties) else { return nil }
                properties = state
            }
            if event.event == "session_created" {
                properties.merge(GameNameEntry.sanitizedProperties(event.properties)) { _, validated in validated }
            }
            if event.event == "$exception",
               let code = event.properties["sync_code"] as? String, JournalSyncDiagnostic(rawValue: code) != nil,
               let step = event.properties["sync_step"] as? String, JournalSyncStep(rawValue: step) != nil {
                properties["sync_code"] = code
                properties["sync_step"] = step
            }
            if event.event == "$exception" {
                // Keep the SDK's captured ID, including crash-time context. Never
                // replace a missing old ID with the new launch's session.
                properties["$session_id"] = DiagnosticCorrelation.identifier(
                    event.properties["$session_id"], enabled: diagnosticLinksEnabled)
                properties.merge(CatalogFailure.sanitizedProperties(event.properties)) { _, validated in validated }
            }
            if let exceptions = properties["$exception_list"] as? [[String: Any]] {
                properties["$exception_list"] = exceptions.map { exception in
                    var redacted = exception.filter { ["type", "mechanism", "stacktrace"].contains($0.key) }
                    redacted["value"] = "Application exception"
                    return redacted
                }
            }
            if let debugImages = properties["$debug_images"] as? [[String: Any]] {
                properties["$debug_images"] = debugImages.map { image in
                    var sanitized = image
                    if let path = image["code_file"] as? String {
                        sanitized["code_file"] = (path as NSString).lastPathComponent
                    }
                    return sanitized
                }
            }
            properties["$geoip_disable"] = true
            event.properties = properties
            event.options["process_person_profile"] = false
            return event
        }

        config.logs.serviceName = "game-journal-ios"
        config.logs.environment = "production"
        config.logs.setBeforeSend { record in
            // These are populated by the SDK. Ledger never identifies a person.
            record.distinctId = DiagnosticCorrelation.identifier(record.distinctId, enabled: diagnosticLinksEnabled)
            record.sessionId = DiagnosticCorrelation.identifier(record.sessionId, enabled: diagnosticLinksEnabled)
            record.screenName = nil
            record.featureFlagKeys = []
            return record
        }

        // The SDK remains responsible for encoding and retrying; the URL protocol
        // adds a revocable, per-consent network capability for all SDK endpoints.
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [PostHogConsentProtocol.self]
        // Also covers PostHog's separate US remote-config CDN, for which
        // the SDK intentionally does not apply config.requestHeaders.
        session.httpAdditionalHeaders = [PostHogConsentProtocol.key: generation]
        config.urlSessionConfiguration = session
        config.requestHeaders = [PostHogConsentProtocol.key: generation]
        PostHogConsentProtocol.activate(generation)
        PostHogSDK.shared.setup(config)
        started = true
        PostHogSDK.shared.logger?.info("app launched")
    }

    func capture(_ event: ProductEvent) {
        guard started else { return }
        let mapped = event.sdkCapture
        PostHogSDK.shared.capture(mapped.name, properties: mapped.properties)
    }

    func captureWriteFailure(_ operation: JournalWriteOperation) {
        guard started else { return }
        let label = operation == .saveSession ? "save_session" : "rename_profile"
        let sanitized = NSError(domain: "TabletopLedger.JournalWriteFailure", code: operation == .saveSession ? 1 : 2,
                                userInfo: [NSLocalizedDescriptionKey: "Local journal write failed"])
        PostHogSDK.shared.captureException(sanitized, properties: ["operation": label])
        PostHogSDK.shared.logger?.error("local journal write failed", attributes: ["operation": label])
    }

    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {
        guard started else { return }
        let sanitized = NSError(domain: "TabletopLedger.JournalSyncFailure", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Journal sync failed"])
        PostHogSDK.shared.captureException(sanitized, properties: [
            "sync_code": code.rawValue, "sync_step": step.rawValue
        ])
    }

    func captureCatalogFailure(_ failure: CatalogFailure) {
        guard started else { return }
        let sanitized = NSError(domain: "TabletopLedger.CatalogFailure", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Game catalog unavailable"])
        PostHogSDK.shared.captureException(sanitized, properties: failure.properties)
    }

    func stopAndDiscard() {
        guard started else { return }
        started = false
        UserDefaults.standard.set(true, forKey: Self.purgePreference)
        PostHogConsentProtocol.revoke(generation)
        PostHogSDK.shared.optOut() // Keeps the native crash reporter's opted-out marker.
        PostHogSDK.shared.close()  // Any attempted SDK flush is blocked by the revoked capability.
        _ = discardQueues()
    }

    private func discardQueues() -> Bool {
        // Version-specific paths from the pinned SDK. Do not remove the prior
        // process's crash-consent marker or any app-owned files.
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return false
        }
        let sdkData = support.appendingPathComponent(bundleID).appendingPathComponent(Self.projectToken)
        let queueNames = ["posthog.queueFolder.uuid", "posthog.queueFolder", "posthog.queue.plist",
                          "posthog.logsFolder", "posthog.aiFolder", "posthog.replayFolder.uuid",
                          "posthog.replayFolder", "posthog.replayBufferFolder", "posthog.optOut"]
        do {
            for name in queueNames {
                let url = sdkData.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            return true
        } catch {
            return false // Fail closed on the next enable if queue removal did not finish.
        }
    }
}
#endif

final class PostHogConsentProtocol: URLProtocol, @unchecked Sendable {
    static let key = "X-Ledger-Consent-Generation"
    private static let lock = NSLock()
    private static var active: (String, URLSession)?
    private var forwardingTask: URLSessionDataTask?

    static func activate(_ generation: String) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        install(generation, session: URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil))
    }

    private static func install(_ generation: String, session: URLSession) {
        lock.lock()
        let previous = active?.1
        active = (generation, session)
        lock.unlock()
        previous?.invalidateAndCancel()
    }

    #if DEBUG
    static func activateForTests(_ generation: String, session: URLSession) {
        install(generation, session: session)
    }
    #endif

    static func revoke(_ generation: String) {
        lock.lock()
        guard active?.0 == generation else { lock.unlock(); return }
        let revoked = active?.1
        active = nil
        lock.unlock()
        revoked?.invalidateAndCancel()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // uploadTask(from:) exposes its body as a stream to URLProtocol.
        // Materialize it so the forwarded request preserves the SDK payload.
        var outgoing = request
        if let body = outgoing.httpBodyStream {
            var payload = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            body.open()
            defer { body.close() }
            while true {
                let count = body.read(&buffer, maxLength: buffer.count)
                if count == 0 { break }
                guard count > 0, payload.count + count <= 10_000_000 else {
                    client?.urlProtocol(self, didFailWithError: URLError(.requestBodyStreamExhausted))
                    return
                }
                payload.append(contentsOf: buffer.prefix(count))
            }
            outgoing.httpBody = payload
        }

        Self.lock.lock()
        guard let (generation, session) = Self.active,
              request.value(forHTTPHeaderField: Self.key) == generation,
              let url = request.url, url.scheme == "https", url.port == nil,
              url.user == nil, url.password == nil,
              url.host == "us.i.posthog.com"
                || (url.host == "us-assets.i.posthog.com" && request.httpMethod == "GET"
                    && url.path.hasPrefix("/array/") && url.path.hasSuffix("/config"))
        else {
            Self.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        outgoing.setValue(nil, forHTTPHeaderField: Self.key)
        let task = session.dataTask(with: outgoing) { [weak self] data, response, error in
            guard let self else { return }
            if let error { self.client?.urlProtocol(self, didFailWithError: error); return }
            if let response { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        self.forwardingTask = task
        task.resume()
        Self.lock.unlock()
    }

    override func stopLoading() {
        Self.lock.lock()
        let task = self.forwardingTask
        Self.lock.unlock()
        task?.cancel()
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
#endif
