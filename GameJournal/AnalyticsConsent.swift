import Foundation
import Observation

enum JournalWriteOperation: Equatable {
    case saveSession
    case renameProfile
}

@MainActor
protocol AnalyticsSink: AnyObject {
    func capture(_ event: ProductEvent)
    func captureWriteFailure(_ operation: JournalWriteOperation)
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep)
    func captureCatalogFailure(_ failure: CatalogFailure)
    func stopAndDiscard()
}

@MainActor @Observable
final class AnalyticsConsent {
    enum Choice: String {
        case unprompted
        case shown
        case declined
        case granted
    }

    static let preferenceKey = "expandedProductAnalyticsConsent"

    private let defaults: UserDefaults
    private let makeSink: @MainActor () -> any AnalyticsSink
    @ObservationIgnored private var sink: (any AnalyticsSink)?
    @ObservationIgnored private var onSharingEnabled: (@MainActor () -> Void)?
    private(set) var choice: Choice

    var isSharing: Bool { choice == .granted }

    var sharingPreference: Bool {
        get { isSharing }
        set { setSharing(newValue) }
    }

    init(defaults: UserDefaults, makeSink: @escaping @MainActor () -> any AnalyticsSink) {
        self.defaults = defaults
        self.makeSink = makeSink
        // The previous two-event preference does not grant this consent.
        choice = defaults.string(forKey: Self.preferenceKey).flatMap(Choice.init(rawValue:)) ?? .unprompted
        if isSharing { sink = makeSink() }
    }

    func recordPromptShown() -> Bool {
        guard choice == .unprompted else { return false }
        save(.shown)
        return true
    }

    // Read live state on launch and each grant. Never queue actions while opted out.
    func whenSharingEnabled(_ observe: @escaping @MainActor () -> Void) {
        onSharingEnabled = observe
        if isSharing { observe() }
    }

    func setSharing(_ sharing: Bool) {
        let next: Choice = sharing ? .granted : .declined
        guard choice != next else { return }
        save(next)
        if sharing {
            sink = makeSink()
            onSharingEnabled?()
        } else {
            let previous = sink
            sink = nil
            defaults.removeObject(forKey: Self.eligibleKey)
            defaults.removeObject(forKey: Self.acceptanceKey)
            previous?.stopAndDiscard()
        }
    }

    func capture(_ event: ProductEvent) {
        guard isSharing else { return }
        if case .inviteAcceptance(.inbox, nil) = event { observeAcceptance() }
        if case .inviteAcceptance(.inviteLink, nil) = event { observeAcceptance() }
        sink?.capture(event)
    }

    // Only local session keys, never part of an event. Remove on completion
    // so neither a new recipient nor a different export route can count twice.
    private static let eligibleKey = "analytics.unsharedCreations"
    private static let acceptanceKey = "analytics.acceptedBeforeSave"
    private static let savedKey = "analytics.observedCreation"

    private func observeAcceptance() {
        if !defaults.bool(forKey: Self.savedKey) {
            defaults.set(true, forKey: Self.acceptanceKey)
        }
    }

    func signals(for session: GameSession, now: Date = Date(), calendar: Calendar = .current) -> SaveSignals? {
        guard isSharing else { return nil }
        var eligible = defaults.stringArray(forKey: Self.eligibleKey) ?? []
        eligible.append(session.id.uuidString)
        defaults.set(eligible, forKey: Self.eligibleKey)
        var first: FirstSaveContext?
        if !defaults.bool(forKey: Self.savedKey) {
            first = defaults.bool(forKey: Self.acceptanceKey) ? .accepted : .noneObserved
            defaults.set(true, forKey: Self.savedKey)
            defaults.removeObject(forKey: Self.acceptanceKey)
        }
        return SaveSignals(hasPhoto: !session.photos.isEmpty,
                           recency: GameRecency(date: session.date, now: now, calendar: calendar), first: first)
    }

    func completedShare(of id: UUID) {
        guard isSharing, var eligible = defaults.stringArray(forKey: Self.eligibleKey),
              let index = eligible.firstIndex(of: id.uuidString) else { return }
        eligible.remove(at: index)
        defaults.set(eligible, forKey: Self.eligibleKey)
        capture(.firstSessionShare)
    }

    func captureWriteFailure(_ operation: JournalWriteOperation) {
        guard isSharing else { return }
        sink?.captureWriteFailure(operation)
    }

    @discardableResult
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) -> Bool {
        guard isSharing, let sink else { return false }
        sink.captureSyncFailure(code, step: step)
        return true
    }

    func captureCatalogFailure(_ failure: CatalogFailure) {
        guard isSharing else { return }
        sink?.captureCatalogFailure(failure)
    }

    private func save(_ choice: Choice) {
        defaults.set(choice.rawValue, forKey: Self.preferenceKey)
        self.choice = choice
    }
}
