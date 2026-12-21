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
    private let makeSink: @MainActor (Bool) -> any AnalyticsSink
    static let replayPreferenceKey = "shareMaskedSessionReplay"
    let offersReplay: Bool
    private(set) var sharesReplay: Bool
    @ObservationIgnored private var sink: (any AnalyticsSink)?
    @ObservationIgnored private var onSharingEnabled: (@MainActor () -> Void)?
    private(set) var choice: Choice

    var isSharing: Bool { choice == .granted }

    convenience init(defaults: UserDefaults, makeSink: @escaping @MainActor () -> any AnalyticsSink) {
        self.init(defaults: defaults, offersReplay: false) { _ in makeSink() }
    }

    init(defaults: UserDefaults, offersReplay: Bool, makeSink: @escaping @MainActor (Bool) -> any AnalyticsSink) {
        self.defaults = defaults
        self.makeSink = makeSink
        // The previous two-event preference does not grant this consent.
        let savedChoice = defaults.string(forKey: Self.preferenceKey).flatMap(Choice.init(rawValue:)) ?? .unprompted
        choice = savedChoice
        self.offersReplay = offersReplay
        sharesReplay = offersReplay && savedChoice == .granted && defaults.bool(forKey: Self.replayPreferenceKey)
        if isSharing { sink = makeSink(sharesReplay) }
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
            sink = makeSink(sharesReplay)
            onSharingEnabled?()
        } else {
            sharesReplay = false
            defaults.removeObject(forKey: Self.replayPreferenceKey)
            let previous = sink
            sink = nil
            previous?.stopAndDiscard()
        }
    }

    func setReplaySharing(_ enabled: Bool) {
        guard offersReplay, isSharing, sharesReplay != enabled else { return }
        let previous = sink
        sink = nil
        previous?.stopAndDiscard()
        defaults.set(enabled, forKey: Self.replayPreferenceKey)
        sharesReplay = enabled
        sink = makeSink(enabled)
    }

    func capture(_ event: ProductEvent) {
        guard isSharing else { return }
        sink?.capture(event)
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
