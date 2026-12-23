# iPhone PR previews

**Unsigned iOS Simulator build** runs on macOS for every PR, including forks
subject to GitHub's normal Actions approval rules. Its artifact contains a
simulator `.app` and a manifest with the PR number and full head SHA. This is a
compile check. The artifact cannot be installed on an iPhone.

**iPhone preview** signs and uploads reviewed, same-repository PR heads to
internal TestFlight using the `xcode-27` runner. It uses
the `app.luis.GameJournal.preview` bundle ID and the **Ledger Preview** Home
Screen name. The production app and its journal use a separate app container.
The workflow marks the build for internal TestFlight only, which excludes
external testing and App Store submission.

## One-time maintainer setup

Set up the dedicated preview CloudKit container and distribution profile before signing a build with iCloud Sync. [Private iCloud Sync checklist](icloud-sync.md#production-and-testflight-checklist)

1. On the Apple Developer team, register `app.luis.GameJournal.preview` as an
   explicit App ID and create a dedicated iOS app record for it in App Store
   Connect. Create an **App Store Connect** distribution profile for the preview
   App ID and an Apple Distribution certificate with its private key. Create a
   team App Store Connect API key that can upload and look up builds. Use this
   app record for preview workflow uploads so it has its own build numbering.
2. On that app's TestFlight tab, create an internal group for preview testers.
   Add the testers as eligible App Store Connect users and enable automatic
   distribution for the group. Resolve any export compliance prompt on the
   build. If automatic distribution is disabled, add the processed build to
   the group in App Store Connect.
3. Protect the default branch. Configure the GitHub Actions environment
   `iphone-preview` with **Selected branches and tags** allowing only that
   exact branch and no tags. Require a maintainer reviewer, prevent self-review,
   and disable administrator bypass where available. Set these protections
   before adding Apple material. Keep all of the following variables and
   secrets scoped to that environment. If the repository plan cannot enforce
   protected environment approval, use the supervised ad hoc path below.

| Environment variable | Value |
| --- | --- |
| `PREVIEW_TEAM_ID` | Apple Developer team ID |
| `PREVIEW_APP_ID` | Numeric Apple ID of the dedicated App Store Connect app |

| Environment secret | Value |
| --- | --- |
| `PREVIEW_CERTIFICATE_BASE64` | Base64 of the Apple Distribution `.p12` |
| `PREVIEW_CERTIFICATE_PASSWORD` | Password for the `.p12` |
| `PREVIEW_PROFILE_BASE64` | Base64 of the preview app's `.mobileprovision` |
| `PREVIEW_ASC_KEY_BASE64` | Base64 of the App Store Connect API `.p8` key |
| `PREVIEW_ASC_KEY_ID` | App Store Connect API key ID |
| `PREVIEW_ASC_ISSUER_ID` | App Store Connect API issuer ID |

## Authenticated Board Game DB search

Every signed Preview requires its own Firebase registration and production App Attest. The workflow runs trusted scripts from the protected default branch and builds the reviewed PR head.

### Set up the protected `iphone-preview` environment

1. Register `app.luis.GameJournal.preview` as a separate Apple app in the same
   Firebase project as `app.luis.GameJournal`. Configure **App Check → App
   Attest** for Preview. Enable the App Attest capability for the dedicated
   Apple Preview ID, retain its own CloudKit container, and refresh its App Store
   Connect profile in `PREVIEW_PROFILE_BASE64`.
2. Set all four variables in the protected `iphone-preview` environment.
   Use the same values as the [authenticated catalog client](authenticated-catalog.md#configure-an-isolated-build).
   Read them independently from the approved Firebase project and registrations.
   `PREVIEW_APP_ID` remains the numeric App Store Connect ID.

   | Variable | Field in `LedgerCatalogFirebase` | Expected value |
   | --- | --- | --- |
   | `LEDGER_FIREBASE_PROJECT_ID` | `ProjectID` | Shared Firebase project ID (`PROJECT_ID`) |
   | `LEDGER_FIREBASE_PROJECT_NUMBER` | `ProjectNumber` | Shared decimal project number (`GCM_SENDER_ID`) |
   | `LEDGER_FIREBASE_PREVIEW_APP_ID` | `PreviewAppID` | Full `GOOGLE_APP_ID` for `app.luis.GameJournal.preview` |
   | `LEDGER_FIREBASE_PRODUCTION_APP_ID` | `ProductionAppID` | Distinct `GOOGLE_APP_ID` for `app.luis.GameJournal` in that project |

   Both app IDs must have the form `1:<project number>:ios:<identifier>`.
   Replace any earlier `PREVIEW_FIREBASE_PROJECT_ID` and `PREVIEW_FIREBASE_APP_ID`
   settings with the four variables above.
3. Put single-line base64 of the **Preview** registration's
   `GoogleService-Info.plist` in the environment secret
   `PREVIEW_GOOGLE_SERVICE_INFO_BASE64`. Keep it out of the repository,
   dispatch inputs, logs and comments. The Firebase client key belongs to
   that plist. Never supply a Board Game DB provider key or an App Check
   debug token to this workflow.
4. Confirm the shared backend accepts the project number and **exact**
   Preview App Check app ID alongside the separate production registration.
   Search uses `POST https://tabletopledger.com/api/board-games`. No staging
   deployment or endpoint override is needed. Keep the provider key on
   the backend.

Only the preparation step receives these values and the encoded plist.
It writes the four resolved strings to `LedgerCatalogFirebase` in a temporary
`PreviewInfo.plist`. It checks the Preview bundle, project, sender number, app
ID and client key format, and keeps only the required Firebase client options.
The app Release target enables the client's existing `GoogleService-Info.plist`
resource with `LEDGER_FIREBASE_APP_DIR` and `INCLUDED_SOURCE_FILE_NAMES`. It
uses production App Attest alongside the existing
Preview CloudKit entitlements. Leave the local Simulator debug provider off.

Before upload the job checks the distribution profile, signature, entitlements,
Preview app and container IDs, and Release conditions. It reads the signed
app's `Info.plist` and requires all four resolved values and exactly one
matching Preview plist. A missing value, placeholder, wrong registration or
configuration mismatch stops the run. Correct the protected inputs or reviewed
source and dispatch again.

Compare the SHA-256 in the Actions summary and PR comment with the
build under test. The digest covers all four runtime fields and
the canonical contents of the bundled Preview plist. Changing only the
production app ID changes the digest. Converting the plist from XML to binary
preserves it. Each Preview attempt archives a new build, so there is no
separate reuse key. Unsigned Simulator downloads exclude the Firebase plist.

## Request and install a preview

1. Review the full PR diff at its current head. From the protected default
   branch, run **iPhone preview** in GitHub Actions with the open PR number and
   its full head SHA.
   Allow any current preview run to finish first. The environment reviewer
   verifies the PR and SHA in the request before approving
   signing. The workflow rejects forks, closed PRs, other base branches, and
   a head that has changed. Review and dispatch again after a new commit.
2. After upload, open the **Internal iPhone preview** comment on the PR. It
   contains the reviewed SHA, version and build number, and a link to the exact
   signed workflow attempt. It links to the TestFlight build when Apple has
   indexed it and also links to the preview app's TestFlight build list.
   Subsequent successful uploads update the same comment. A workflow attempt
   gets a distinct build number. If Apple rejects an older run retried after a
   newer upload, dispatch a fresh run for the current reviewed SHA.
3. On a physical iPhone, sign into TestFlight with the invited Apple Account
   and accept the internal invitation. Once Apple finishes processing the
   build and it is available to the group, open **Ledger Preview** in
   TestFlight and install the version and build listed in the comment. Use
   **Previous Builds** to select that build if TestFlight offers a different
   one. Test with synthetic journal entries.

### First hosted run and device verification

Once the workflow is on the protected default branch and the environment is
configured, use a same-repository PR to verify the simulator artifact SHA,
environment approval, TestFlight upload, and first install. Upload a second
reviewed revision of that PR and confirm the comment URL stays the same and
the SHA and build number change. On a fork PR, confirm the unsigned build
runs and the preview request fails at the revision gate before signing.

The protected preview archive applies its distribution profile to the app only,
not Swift package resource bundles. When the reviewed source requires CloudKit,
the preview App ID and its profile must authorize the dedicated preview
container; never use the production container for a preview.

Record the PR number, full SHA, version and build number, workflow attempt URL,
physical iPhone model and iOS version, and whether installation and launch
succeeded. Confirm that **Ledger Preview** and **Tabletop Ledger** can both
open if production is installed on that device. The first physical-iPhone
install is pending.

### Authenticated search acceptance on a physical iPhone

- Install the exact **Ledger Preview** build from TestFlight. Create
  a synthetic session, search for a game with multiple editions and select
  one by year. Confirm the selected title persists. Correlate the test time
  with a successful verified Preview search and provider request in Vercel.
  A local suggestion or cached hit alone does not verify App Check.
- With the catalog unavailable, try an uncached title. Check that no request
  goes to `api.theboardgamedb.com/v1/suggest`. Confirm recent suggestions and
  manual entry still work. In airplane mode, save a new manual session and
  reopen it after relaunch.
- Record build, commit, config digest, time and sanitized outcomes.
  Leave queries, headers, tokens, keys and raw logs out of the report.
  An unsigned Simulator build or fixture test cannot verify device attestation.

### Supervised ad hoc distribution

If the dedicated TestFlight app or protected environment is unavailable, a
maintainer can archive the reviewed SHA with the same preview bundle ID and
display name. Register the test iPhones in Apple Developer, create an ad hoc
profile for that App ID and those devices, and export the signed IPA from
Xcode Organizer using **Release Testing**. Install on a registered iPhone
through Apple Configurator or the team's private device distribution service.
Record the SHA, PR number, unique build number, and install result. Share
installation access only with the testers and keep the IPA and signing material
out of GitHub artifacts and comments.
