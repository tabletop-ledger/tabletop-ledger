# Authenticated catalog

Signed iPhone releases use App Attest. Shared Simulator downloads use direct lookups without Firebase configuration.
Use synthetic journals for verification. The app sends the search to
`POST https://tabletopledger.com/api/board-games` with `X-Firebase-AppCheck`.
There is one URL for new signed builds. No staging deployment is needed.
Before shipping a build with this URL, deploy and verify the API from
`tabletop-ledger/website` and the legacy compatibility route at
`https://api.luis.app/api/board-games`. Previously installed builds still use
the old URL; it must continue to accept authenticated requests without a
client-side redirect. Do not remove it while those builds remain supported.

Distribution builds exclude the Firebase SDK debug providers and its default
factory, which otherwise selects a debug provider on Simulator. Signed apps
install the App Attest factory explicitly. The archive and Simulator packaging
checks reject binaries that still contain the debug provider.

## Set up the registrations and backend

1. In **one Firebase project**, register both Apple apps below. Download each
   app’s own `GoogleService-Info.plist` and keep the files outside the checkout.
   Configure App Attest for both registrations. The signed iPhone builds need
   the matching App ID and App Attest capability, including the production
   App Attest environment for TestFlight and App Store distribution.
2. Coordinate with the `tabletop-ledger/website` maintainer before enabling any build.
   The shared verifier must check the signature, expiration, issuer and
   audience for the expected Firebase project number and allow **only** the two
   exact Firebase app IDs as subjects. Use the full `GOOGLE_APP_ID` strings.
   A single-app configuration needs updating before Preview can work.
   Keep the BGDB key and its rotation entirely in the backend secret manager.
3. Confirm the backend rejects missing, expired and other-app proofs with
   401. Resolve any 503 configuration error. Verify a short proof lifetime,
   scoped abuse limits, timeouts, shared quota and permitted server caching.
   Confirm the [BGDB plan](https://theboardgamedb.com/pricing) permits this
   distribution and update privacy disclosures for Ledger’s server and
   Firebase before rollout.

## Configure an isolated build

| Build | App bundle ID | App Check provider |
| --- | --- | --- |
| Production Release on iPhone | `app.luis.GameJournal` | App Attest |
| Ledger Preview Release on iPhone via TestFlight | `app.luis.GameJournal.preview` | App Attest |
| Private Debug run on iOS Simulator | `app.luis.GameJournal.preview` | Debug, with the local opt-in below |

Use an unshared build configuration outside the repository. Set
`LEDGER_FIREBASE_CONFIG_DIR` to an absolute directory containing these paths.

```text
app.luis.GameJournal.preview/GoogleService-Info.plist
app.luis.GameJournal/GoogleService-Info.plist
```

The app target selects the subdirectory using `PRODUCT_BUNDLE_IDENTIFIER`.
The resource is excluded by default. To include only the matching registration,
set `INCLUDED_SOURCE_FILE_NAMES = $(inherited) GoogleService-Info.plist`.
Supply the following public build settings from the approved project and
backend allowlist independently of the copied file.

| Build setting | Expected value |
| --- | --- |
| `LEDGER_FIREBASE_PROJECT_ID` | Shared Firebase project ID (`PROJECT_ID`) |
| `LEDGER_FIREBASE_PROJECT_NUMBER` | Shared decimal project number (`GCM_SENDER_ID`) |
| `LEDGER_FIREBASE_PREVIEW_APP_ID` | Full Firebase Apple app ID for Preview |
| `LEDGER_FIREBASE_PRODUCTION_APP_ID` | Distinct full Apple app ID for production in the same project |

Missing or mismatched configuration, unsupported App Attest or rejected proof
leaves online search unavailable. Local suggestions and manual saves remain
available. There is no keyless retry.

## Live checks, in order

1. **Private Simulator.** Use Debug, an iOS Simulator and the Preview bundle ID.
   Append `LEDGER_LOCAL_CATALOG_DEBUG` to `SWIFT_ACTIVE_COMPILATION_CONDITIONS` in this local
   build only. Use a fresh journal with synthetic entries and leave UI test
   fixtures off so the app uses the live transport. Start one search to
   initialize Firebase. In a private Xcode console, take the SDK-generated
   local debug token to Firebase Console → App Check → Apps → Preview →
   Manage debug tokens. Register it for this Simulator only. The first exchange
   can fail before registration. Never register it for production or put it
   in source, build settings, schemes, app resources, CI, downloads, screenshots
   or shared logs. Keep the console private even after registration. Revoke
   the token when finished or immediately if disclosed.
2. **Simulator search.** Relaunch, paste `Dune` once and check the returned
   editions, publication years and linked attribution. Select one and reopen
   the saved session to verify the edition. Confirm a successful authenticated
   request from the Preview registration using sanitized backend results.
   This verifies live search only. It cannot establish device attestation.
3. **Preview TestFlight.** Install the exact Ledger Preview build on a supported
   iPhone through TestFlight. Confirm the Preview bundle, Release configuration
   and App Attest registration. Repeat the search, selection and reopen checks
   and verify backend acceptance for Preview using App Attest. Check offline
   recent titles, a typed save and reopening it without a network connection.
   Repeat these checks with the production
   registration on a supported iPhone before wider distribution.

Stop on 429 and honor `Retry-After`. Check cooldowns and proof failures with
synthetic responses. Record only build, route, status and pass/fail. Keep
queries, identifiers, headers, tokens, keys and response bodies out of reports.
Monitor upstream 429s per actual BGDB attempt by operation using
`board_game_provider_request`, excluding rejected auth, cache hits and
cooldowns. Keep [consent-gated app diagnostics](product-analytics.md) separate.

## Updating Firebase with SwiftPM

Firebase 13.3.0 supports iOS 15 and later and requires Xcode 26.2 or
later (Swift 6.2.3 or later). The app targets iOS 17 and uses FirebaseCore
and FirebaseAppCheck through SwiftPM with the default package traits.
The SDK's Simulator debug token lookup applies only to the debug provider.
Keep that provider behind the existing local Simulator flags. Signed device
releases must continue to use App Attest for authenticated search.

Dependabot groups the Firebase graph separately from PostHog. If a grouped
update leaves incompatible pins, start from a clean checkout of main, change
the exact Firebase version in GameJournal.xcodeproj/project.pbxproj and
regenerate the complete lockfile with Xcode from the repository root.

```sh
lock=GameJournal.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
rm "$lock"
xcodebuild -resolvePackageDependencies -project GameJournal.xcodeproj -scheme GameJournal
git diff -- "$lock"
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -configuration Release -disableAutomaticPackageResolution \
  'EXCLUDED_SOURCE_FILE_NAMES=$(inherited) FIRDefaultProviderFactory.m FIRAppCheckDebugProvider*.m GACAppCheckDebugProvider*.m AppCheckCoreDebugProvider*.swift' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

Review all revisions before submitting the project and lockfile together.
For Firebase 13.3.0 the other changed pins are Abseil 1.2025051202.0,
gRPC 1.83.1, GoogleAppMeasurement 13.2.0, AppCheck 12.1.0 and
GoogleAdsOnDeviceConversion 3.8.0. PostHog remains at the base branch’s 4.6.0.
After the combined update lands, close any remaining superseded dependency
PRs (#268–271). Verify both signed app identities and catalog search on
devices, including manual entry when offline.
