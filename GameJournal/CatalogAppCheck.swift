import DeviceCheck
import FirebaseAppCheck
import FirebaseCore
import Foundation

/// Initialized only for an eligible search on supported devices or an opted-in local Simulator.
@MainActor
enum CatalogAppCheck {
    enum Provider { case appAttest, simulatorDebug }

    static var configuration: (provider: Provider, factory: AppCheckProviderFactory)? {
        #if DEBUG && targetEnvironment(simulator) && LEDGER_LOCAL_CATALOG_DEBUG
        return (.simulatorDebug, AppCheckDebugProviderFactory())
        #elseif !DEBUG && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        guard DCAppAttestService.shared.isSupported else { return nil }
        return (.appAttest, AppAttestProviderFactory())
        #else
        return nil
        #endif
    }

    // Read the required fields explicitly. Missing or mistyped values in a plist must
    // fail before Firebase sees them, including fields its API assumes are non-null.
    private struct Registration: Decodable {
        let bundleID, appID, projectID, senderID, apiKey: String

        enum CodingKeys: String, CodingKey {
            case bundleID = "BUNDLE_ID"
            case appID = "GOOGLE_APP_ID"
            case projectID = "PROJECT_ID"
            case senderID = "GCM_SENDER_ID"
            case apiKey = "API_KEY"
        }
    }

    static func options(for provider: Provider, bundleID: String?, pins: [String: String],
                        plist: Data) -> FirebaseOptions? {
        let previewBundle = "app.luis.GameJournal.preview"
        guard let bundleID, bundleID == previewBundle || bundleID == ProductAnalytics.productionBundleID,
              provider == .appAttest || bundleID == previewBundle,
              let number = pins["ProjectNumber"], number.wholeMatch(of: #/[0-9]+/#) != nil,
              let preview = pins["PreviewAppID"], let production = pins["ProductionAppID"],
              preview != production, [preview, production].allSatisfy({
                  $0.hasPrefix("1:\(number):ios:") && $0.wholeMatch(of: #/1:[0-9]+:ios:[0-9a-fA-F]+/#) != nil
              }),
              let registration = try? PropertyListDecoder().decode(Registration.self, from: plist),
              registration.bundleID == bundleID, registration.senderID == number,
              !registration.projectID.isEmpty, registration.projectID == pins["ProjectID"],
              registration.appID == (bundleID == previewBundle ? preview : production),
              !registration.apiKey.isEmpty else { return nil }

        let options = FirebaseOptions(googleAppID: registration.appID, gcmSenderID: number)
        options.bundleID = bundleID
        options.projectID = registration.projectID
        options.apiKey = registration.apiKey
        return options
    }

    private static let client: AppCheck? = {
        // Never inherit a provider or registration configured by another feature.
        guard let configuration, FirebaseApp.allApps?.isEmpty != false,
              let pins = Bundle.main.object(forInfoDictionaryKey: "LedgerCatalogFirebase") as? [String: String],
              let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let options = options(for: configuration.provider, bundleID: Bundle.main.bundleIdentifier,
                                    pins: pins, plist: data) else { return nil }

        AppCheck.setAppCheckProviderFactory(configuration.factory)
        FirebaseApp.configure(options: options)
        guard let app = FirebaseApp.app() else { return nil }
        return AppCheck.appCheck(app: app)
    }()

    static func token(forcingRefresh: Bool) async throws -> String {
        guard let client else { throw URLError(.userAuthenticationRequired) }
        // Let the SDK reuse only current tokens. Force a refresh after a backend rejection.
        let proof = try await client.token(forcingRefresh: forcingRefresh)
        guard proof.expirationDate > Date() else { throw URLError(.userAuthenticationRequired) }
        return proof.token
    }
}
