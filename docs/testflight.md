# Production TestFlight delivery

**Production TestFlight** checks `tabletop-ledger/tabletop-ledger` `main` daily at 17:23 UTC (9:23 a.m. PST or 10:23 a.m. PDT). GitHub can delay scheduled runs. The job checks out the current `main` after it acquires the upload concurrency group, so it evaluates all merges available at that point. Use **Run workflow** on `main` to check sooner or retry. Scheduled runs allow one production upload per UTC date. A manual dispatch can deliver additional changed inputs that day.

The workflow compares a SHA-256 fingerprint with the latest Apple-processed production build. An identical fingerprint skips signing, archiving, and uploading. The job validates the configured internal group and grants it access to the existing build if needed. This lets a change to `ASC_INTERNAL_GROUP_ID` reuse the same build and checkpoint. The fingerprint covers tracked app source, assets, resources, the archive scheme and target build graph, dependency manifests and lockfiles, referenced build configuration, the Xcode and iOS SDK builds, and the signing team. Test-only targets and scheme actions, general documentation, and CI orchestration outside the app build are excluded. Declare new build script inputs with the Xcode build phase's input paths or file lists so changes to them enter the fingerprint.

## Closed marketing versions

Both daily production and Monday candidate delivery first check the literal
marketing version on trusted main against Apple's iOS App Store versions using
a GitHub-hosted Linux job. An approved or otherwise closed version (or one
numerically below a closed release) skips the paid Mac entirely, with a summary
asking you to merge the version-bump PR. First releases and versions higher than
the closed train remain eligible. Ambiguous versions, unknown Apple states and
lookup failures fail closed. The Mac checks out the verified commit from the
hosted check and rechecks the actual reserved version before signing and again
immediately before sending the verified IPA. A closed reservation or newly
visible build stops the job without another upload; do not renumber or edit the
reservation to bypass this check. Manual Monday review status and submission
paths do not upload and are unaffected. No new credentials or source-version
override are required. An Apple approval in the narrow interval after the final
lookup and before the send can still be rejected by Apple.

## Configure once

Restrict the GitHub environment `testflight-production` to `main`. The hosted version check, upload and confirmation jobs use this environment. In the existing [NoMac connection](https://nomac.app/docs/ci#sign-and-send-to-testflight), the owner must separately allowlist `.github/workflows/testflight.yml` for `tabletop-ledger/tabletop-ledger` on default branch `main` and bundle `app.luis.GameJournal`. Monday's authorization covers only its own workflow file. Leave Preview, reusable workflows and submission out of this authorization.

Only the direct `upload` job on `nomac` receives `id-token: write`. It uses the same pinned signing and TestFlight actions as Monday. This workflow no longer imports certificates or profiles. Keep existing credentials intact while confirming their other consumers. Scope the Apple API key to the version checks, read-only plan and Linux confirmation step. Daily delivery needs to read the production app, builds, prerelease versions, internal groups and tester notes, and to assign builds and update notes. It never creates a draft, selects a build, submits or releases.

Set up the production CloudKit container and its distribution profile before signing a build with iCloud Sync. [Private iCloud Sync checklist](icloud-sync.md#production-and-testflight-checklist)

| Environment setting | Value |
| --- | --- |
| Variable `APPLE_TEAM_ID` | Apple Developer team for `app.luis.GameJournal` |
| Variable `ASC_INTERNAL_GROUP_ID` | App Store Connect ID of the app's internal TestFlight group |
| Secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | App Store Connect team API key credentials with access to builds, App Store versions, beta groups, and What to Test, such as an App Manager team key. Store the `.p8` contents as the private-key secret. |

## Authenticated catalog search

Both workflows require production App Attest. The owner confirmed the public production API works in #178. PR #260 records approval of version 1.0.1. The confirmation did not identify the tested version/build or include a separate backend event or result selection record.

### Before the first internal build

1. Confirm the shared backend accepts the exact production and Preview App Check identities. Both production paths use `POST https://tabletopledger.com/api/board-games` and require all four `LedgerCatalogFirebase` bindings.
2. Enable App Attest for `app.luis.GameJournal` and register that Apple app for App Check in the same Firebase project as Preview. Confirm the NoMac production distribution profile supports App Attest and the existing CloudKit container.
3. Configure these values independently in the protected `testflight-production` environment.

| Environment setting | Value |
| --- | --- |
| Variable `LEDGER_FIREBASE_PROJECT_ID` | Shared Firebase project ID |
| Variable `LEDGER_FIREBASE_PROJECT_NUMBER` | Shared numeric project number, matching the plist's `GCM_SENDER_ID` |
| Variable `LEDGER_FIREBASE_PRODUCTION_APP_ID` | Exact production `GOOGLE_APP_ID` from the Firebase console for `app.luis.GameJournal` |
| Variable `LEDGER_FIREBASE_PREVIEW_APP_ID` | Exact `GOOGLE_APP_ID` for `app.luis.GameJournal.preview` in the same project. It must differ from the production ID. Both production builds need this value. |
| Secret `LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64` | Base64 of the unmodified `GoogleService-Info.plist` for `app.luis.GameJournal` |
| Variable `LEDGER_CATALOG_APPROVED_SHA256` | Required Firebase digest for daily distributable and Monday builds. Missing or mismatched pins stop delivery. |

Only the planner receives the encoded plist. It checks both Apple app IDs against the project number and matches the production ID, project ID, sender number and bundle to the production plist. For a new archive or retry, it passes the four exact settings and the original plist through a private file on the same runner. Xcode expands those settings in `LedgerCatalogFirebase` on the Release app target. Ship only the production plist. Keep the Preview plist, debug providers and debug tokens out of these jobs. Keep the BGDB provider key on the backend.

Before upload, both workflows check the signed app's bundle and recompute the **Firebase SHA-256** from the four resolved `Info.plist` values and the canonical contents of the bundled `GoogleService-Info.plist`. Missing, unresolved or mismatched values stop delivery. Both repeat the checks on the exported IPA before sending it. Reservations and receipts store only the export audience and digest for this configuration. The shipping fingerprint includes both, so Internal Only and distributable builds stay distinct even at the same commit.

### Verify and promote

1. To verify a configuration change, dispatch **Production TestFlight** with `internal_only=true` from `main`. Verify the bundle, source SHA, build and restricted audience in App Store Connect. Monday builds cannot use this option.
2. Install that build on a real iPhone. With synthetic journal data and an uncached title, correlate a fresh search with a successful Vercel `board_game_provider_request` event for search. Select the returned result, save, reopen and check the linked game and year. In airplane mode, enter a title manually, save it and reopen it.
3. Check the authenticated client's controlled failure tests for rejected proof, HTTP 401/403, 429 with Retry-After, an outage and a transport error. Confirm no request goes to the direct keyless endpoint, cooldown applies and local suggestions and manual saving still work. Avoid inducing failures in production. A green build or Simulator test alone cannot establish attestation.
4. Record the tested build and commit. Pin its 64-character lowercase Firebase SHA-256 in `LEDGER_CATALOG_APPROVED_SHA256`. Changes to either app registration or the production plist require a fresh Internal Only check and approval.
5. Check both job summaries on the next authorized runs. The signed app must have the pinned plist, shared endpoint and App Check header, and production App Attest for the production team and bundle. A weekly reservation from another export audience or digest stops before reuse or selection, even with a receipt. Restore the exact previous configuration to resume that week or wait for the next unreserved week. Never relabel or replace the pinned build to change modes.
6. For public production checks, record the shipped version/build, source SHA, UTC test time, sanitized backend outcome, selectable result, offline save and failure checks in #178. Exclude queries, account or device details, config files, keys, headers and tokens. Do not submit or release as part of testing.

## Build and retry provenance

Daily and Monday deliveries use `nomac` for the Release archive of `GameJournal` and verify iOS SDK 27 or later in the executable. The deployment target remains iOS 17. The daily planner runs on the same Mac because the fingerprint uses the installed Xcode and device SDK builds, Xcode's resolved Release settings and the project graph parsed with `plutil`. The private Firebase handoff stays on that runner. The shared production concurrency lock covers both jobs, including the wait on Linux.

The planner preserves the marketing version and reserves a number above the project's build number and Apple's production numbers. NoMac's suggested number cannot replace it. The archive applies signing settings only to the app target, leaving Swift package resource bundles unchanged. Before sending, it checks the archive signature and verifies the exact team, production bundle, version, build, `JournalCloudContainer` and signed CloudKit service and container in the archive and IPA. The exported app must use the Production environment for `iCloud.app.luis.GameJournal`.

The NoMac upload action takes an IPA. Xcode exports it locally with automatic build-number management disabled. For the manual smoke build the workflow overrides the managed template with Boolean `testFlightInternalTestingOnly=true` and requires the same value in Xcode's generated `ExportOptions.plist` beside the IPA. A missing or contradictory export record stops the send. Never retry a smoke build as regular to work around this check. Regular exports set the flag to false.

The app uses Apple system libraries and iOS Data Protection for local journal storage. The archive must contain `ITSAppUsesNonExemptEncryption` as Boolean `false` in the app's `Info.plist`. The upload step checks the archived plist before export. Review the declaration whenever app code or dependencies change how the app uses encryption.

Keep the small `testflight-intent-<number>` artifact saved before signing and the matching `testflight-uploaded-<number>` receipt saved after an acknowledged NoMac send. A retry reuses the original source and build number for identical inputs. A visible matching Apple build or a matching receipt resumes confirmation without a second upload, including when Apple has yet to list an acknowledged send. If acknowledgment or receipt storage failed, inspect NoMac and Apple before retrying. A reservation for different inputs uses that date's scheduled slot.

Linux waits up to 25 minutes for the exact iOS build to be `VALID` and unexpired. It checks the audience and export compliance, verifies the group is internal and confirms its automatic access or reads back the build assignment. Only then does it record the source commit and fingerprint in English (U.S.) **What to Test**. Keep those two lines when editing tester notes. They preserve the original source across CI-only changes and artifact expiration.

## Monday App Store release candidate

**Monday App Store release candidate** starts on `main` at 16:37 UTC on Mondays (8:37 a.m. PST or 9:37 a.m. PDT). **Run workflow** on `main` starts or resumes the current Pacific week's candidate. To resume a previous week, rerun its original Actions run. A rerun uses the Pacific week when the run was first created.

### Production access

- In the existing [NoMac App Store Connect connection](https://nomac.app/docs/ci#sign-and-send-to-testflight), separately allowlist `.github/workflows/monday-release.yml` on the default branch `main` of `tabletop-ledger/tabletop-ledger` for `app.luis.GameJournal`. Verify the production team, iCloud capability and distribution profile. Leave preview bundles, reusable workflows and App Review submission disabled for this authorization. This allowlist is an account setting. The workflow cannot establish it.
- Only the direct `candidate` job on `nomac` gets `id-token: write`. It uses the pinned NoMac [sign](https://github.com/nomac-dot-app/actions/blob/d69b8c3c21f6ca8be9719edc2165eccbeee0473e/sign/action.yml) and [TestFlight](https://github.com/nomac-dot-app/actions/blob/d69b8c3c21f6ca8be9719edc2165eccbeee0473e/testflight/action.yml) actions.
- The version checks, planner and hosted confirmation step use the existing `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY` from the `main`-restricted `testflight-production` environment. Keep them scoped to these API steps on Monday. NoMac signing and upload do not provide a general Apple API token. Verify that the team key can read the app, iOS versions, builds, prerelease versions and build relationships, [create an App Store version](https://developer.apple.com/documentation/appstoreconnectapi/post-v1-appstoreversions) and [set the version's build](https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-appstoreversions-_id_-relationships-build). Use the least role supporting those operations, typically App Manager. Team keys can cover other apps on the team. Do not grant Admin access for this task. An authenticated lookup alone does not establish write access.
- For an HTTP 401 or 403, verify the protected environment and the key's access to the failing operation before retrying. Do not enable a submission action or remove keys used by ordinary TestFlight or the separate version check.

### Planning and recovery

The first plan reads the Release `MARKETING_VERSION` from the current `main` checkout. It reuses a unique editable iOS draft without changing its release mode. If the version is absent and no other iOS version is in progress, it creates that exact version with manual release. A create conflict requires a fresh lookup of the exact editable version. Resolve a blocked state in App Store Connect or correct the version on `main` before making a new reservation. A different selected build stops delivery. Review it and clear it manually only if a replacement is intended.

After the exact Monday build is selected, the confirmation step fills a blank en-US App Store **What's New** field or replaces notes identical to the latest preceding approved or distributed iOS release with “Bug fixes and improvements to make tracking your game nights even better.” App Store Connect can copy the previous version's notes into a new draft, so a nonblank field does not necessarily contain new release information. Comparison tolerates only surrounding whitespace and line-ending differences. The workflow verifies the saved text, retains distinct custom notes, leaves other languages untouched, and preserves existing notes when the preceding release or its localization cannot be identified unambiguously. Enter specific notes for significant features before the scheduled run ([App Review guideline 2.3.12](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata)); the default is for maintenance releases only. The preflight summary includes the actual localized notes and binds them to the candidate digest. This does not change TestFlight tester notes or build provenance. The production API key must also be able to [update App Store version localizations](https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-appstoreversionlocalizations-_id_).

A new Pacific week reserves its own production number, even for identical shipping inputs. Keep the `testflight-intent-<number>` and `testflight-uploaded-<number>` Actions artifacts for recovery. The reservation fixes the source commit, fingerprint, version and build number for the week. A change on `main` applies to the next unreserved candidate. The archive uses the reserved number regardless of NoMac's suggestion. The workflow verifies the archive, exported IPA and NoMac send result against the reservation.

The workflow holds the daily production lock through the version check, candidate and confirmation jobs. After NoMac acknowledges the send, the workflow saves the matching reservation as an upload receipt. The hosted `confirm` job waits for Apple for up to 25 minutes. If interrupted, rerun the original workflow. An existing receipt or visible reserved build skips signing and upload, even when Apple is still processing. Without either, the workflow retries the reserved source. If a send result fails verification, inspect NoMac and App Store Connect before retrying.

### Verify an authorized run

Dispatch **Monday App Store release candidate** on `main` after confirming production access. Check the job summaries separately.

1. Verify the created or reused iOS draft, Pacific week, source SHA, marketing version and build number.
2. For a new upload, verify the NoMac runner and production signing, then the acknowledged bundle, version and build. A NoMac upload ID identifies the send only. A rerun should report reuse.
3. Confirm Apple reports the exact iOS build as `VALID`, unexpired, eligible for App Store use and export compliant. The job checks the same draft and its current selection, attaches the Apple build ID only when empty and reads the relationship back. A matching selection needs no write.
4. Open **App Store Connect → Tabletop Ledger → Distribution** and compare the iOS draft and selected build with the summary. Verify a second run reuses both. Ordinary manual candidate runs stop at selection. A scheduled Monday run stops at selection too unless the repository has opted into protected App Review submissions below. Check the existing release mode before any manual submission.

### Optional automated App Review submission

1. Configure **app-review-production** before enabling submissions: restrict it to main. A required reviewer is optional, not a prerequisite. Without one, the scheduled submission proceeds automatically after the checks; adding a reviewer pauses it for manual approval. If using a reviewer, allow self-review for a solo maintainer and prefer preventing self-review on teams. Keep REVIEW_ASC_KEY_ID, REVIEW_ASC_ISSUER_ID and REVIEW_ASC_PRIVATE_KEY exclusively in this environment and use a dedicated key with the minimum App Review role. Match the environment's LEDGER_CATALOG_APPROVED_SHA256 to production. Never provide these credentials through repository-wide fallbacks.
2. Set the **repository-level Actions variable** REVIEW_ENABLED to the literal `true` when ready for automated submissions (Settings → Secrets and variables → Actions → Variables). This non-secret opt-in must be repository-level because the scheduler evaluates job conditions before the review environment is entered. Do not define another REVIEW_ENABLED in the deployment environment. Leave it unset or set `false` to disable automated submission and the protected submission path.
3. The scheduled Monday run builds and confirms the exact reserved candidate as before. When enabled and both jobs succeed, it automatically performs read-only preflight using the candidate's matching reservation and verified upload receipt. It submits only if preflight produces a valid build and digest and the submission job confirms the same candidate and digest. Check the preflight summary for Apple metadata, including every localization and the review contact. The automated path excludes apps requiring demo accounts. Apple performs final validation at submission.
4. Without a required reviewer, there is no per-build manual smoke-test or approval pause. Before enabling automation and after any shipping or catalog changes, validate the production TestFlight build on a device, including a fresh catalog search. If a particular release needs manual smoke testing or custom metadata before submission, disable REVIEW_ENABLED in advance, check the selected build and the preflight summary, then explicitly enable and submit as below. The catalog digest proves the reserved configuration matches the approved configuration, not that device attestation or a human smoke test succeeded. Submission requests automatic release after Apple review.
5. Manual recovery/status remains available: dispatch Monday on main with the selected **review_build** number and **request_submission** unchecked to check existing records, even if REVIEW_ENABLED is off. For an already selected build with inherited notes, edit the App Store draft's What's New in App Store Connect first; this status path is read-only and skips confirmation. Fix any missing metadata and dispatch again with **request_submission** checked while enabled to submit the existing build, without archiving or uploading again. Blank manual dispatches prepare candidates only. Neither review job archives or uploads.
6. Repeat the unchecked dispatch to check status. An approved version can still be pending release. Live verification requires the same selected build, distribution state and a matching public US storefront version. This check makes no claim about other regions.

After an interruption, inspect App Review and the release mode first. An incomplete attempt can leave an empty review or automatic release enabled. Resolve empty, unrelated or rejected reviews manually. A fresh enabled run can reuse a ready review containing only the exact version. An in-flight submission needs no further writes. To stop further submissions, unset the repository variable REVIEW_ENABLED or set it to false and cancel any stale pending or in-progress submission job; already-running jobs may still have prior configuration values.

## Daily App Store version bump

**App Store version bump** checks `main` at 16:13 UTC daily. It can also run on demand from `main`. It reads the iOS App Store version for `app.luis.GameJournal` whose version string matches `main`. Approved versions awaiting release, processing for distribution, and released versions can advance the patch. For example, approval of `1.0.1` opens a PR that sets the app's Debug and Release `MARKETING_VERSION` to `1.0.2`.

The workflow serializes runs, checks for an open PR with the same bump, and rechecks `main` before opening a PR. If a run creates the branch and stops before opening the PR, a later run can reuse the branch after verifying its contents. The PR goes through the regular review and test checks.

Create these GitHub environments with deployments restricted to `main`.

| Environment | Configuration |
| --- | --- |
| `app-store-version-check` | Set `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY` to a dedicated App Store Connect team API key with the least privilege needed to list apps and read their App Store versions. |
| `app-store-version-pr` | Set the `VERSION_PR_APP_ID` variable and the `VERSION_PR_APP_PRIVATE_KEY` secret for a GitHub App installed on this repository with Contents and Pull requests write access. |

The built-in GitHub token has read-only permissions. Only the PR job mints a short-lived installation token for the repository so the bot's PR can run the normal `pull_request` checks. App Store Connect credentials are available only to the lookup step.

## Confirm delivery

After owner authorization, verify two fresh **Production TestFlight** dispatches from `main`. Use changed shipping inputs when a new upload is needed. A skip verifies reuse only.

| Dispatch | Expected Apple `buildAudienceType` | Catalog |
| --- | --- | --- |
| Default | `APP_STORE_ELIGIBLE` | Production App Attest with the pinned Firebase digest |
| `internal_only=true` | `INTERNAL_ONLY` | Production App Attest with the tested Firebase digest |

For each run, compare the NoMac send and Linux summary with **App Store Connect → Tabletop Ledger → TestFlight → iOS Builds**. Record the run link, exact source SHA, bundle, version, reserved number, Apple build ID, audience, processing and compliance status, and confirmed internal group access. Check **What to Test** against the source and shipping fingerprint. The NoMac upload ID identifies only the send. Repeat each dispatch with identical inputs to confirm signing and upload are skipped. Leave public approval unset and do not submit a release.

If the wait times out, check Apple's processing status and email, then rerun confirmation. Resolve missing export compliance in App Store Connect before retrying. A rejected build leaves the previous checkpoint available.

The local fixture suite uses synthetic records and mocked Apple and GitHub responses. Run `python3 -B -m unittest discover -s Tests -p 'test_*.py' -v` to check the catalog rollout, fingerprinting, daily batching, weekly reservations and retries, NoMac workflow permissions and action interfaces, archive and receipt validation, draft creation, build selection, and internal group access. It cannot verify account permissions, managed signing or live delivery.

## PostHog release symbols

The signed production TestFlight and Monday candidate jobs can send the app's
matching dSYM to PostHog after NoMac acknowledges the IPA. The job compares the
Mach-O UUIDs with the actual exported IPA first and uploads only the app dSYM,
not the IPA, archive, source, or dependencies. No upload runs on Preview, PRs,
or local builds. A PostHog failure is reported in Actions but doesn't block
Apple delivery. This does not backfill symbols for an existing build.

One-time setup for PostHog project 812482:

1. In a checkout of this repository, use `hog auth login` and run
   `hog ci setup --scope error_tracking:write`. An organization admin must
   approve the workload identity in PostHog. Scope trust to this repository,
   main, the `testflight-production` environment, and the two production
   workflows wherever the trust policy supports those restrictions.
2. After approval, set the GitHub Actions environment variable
   `LEDGER_POSTHOG_DSYM_UPLOAD=true` on `testflight-production`. Do not add
   `HOG_PERSONAL_API_KEY`: the job already has short-lived GitHub OIDC
   credentials, and a personal key would take precedence.
3. On the next production archive, check the upload step and confirm the build's
   matching UUID is present in [PostHog Symbol Sets](https://us.posthog.com/project/812482/error_tracking/configuration#selectedSetting=error-tracking-symbol-sets).
