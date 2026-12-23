# Tabletop Ledger

Tabletop Ledger is one local-first SwiftUI app for iPhone and iPad, starting with iOS and iPadOS 17. You can log games without an app account. Optional private iCloud Sync keeps your journal available on both devices.

## Open and run

1. Open `GameJournal.xcodeproj` in Xcode.
2. Select the **GameJournal** scheme and an installed iPhone or iPad simulator, then Run.
3. For live iCloud checks, use the same build and Apple Account on both devices. Follow the [two-device checklist](docs/icloud-sync.md#two-device-checks).

To install a reviewed PR on an iPhone with TestFlight, see [iPhone PR previews](docs/iphone-previews.md).

## Implemented

- Illustrated forest-and-sun header, warm cream/forest palette, SF Symbols, terracotta action button.
- Session history and personal statistics. On iPad, History and All Sessions show the selected session alongside the list. Narrow windows use one column. The editor and Me arrange related sections side by side when space permits.
- Type a game title, choose a recent game or search [The Board Game Database](https://theboardgamedb.com/). The editor shows publication years to distinguish editions. Manual entry and recent games work offline.
- Use **Expansions played** below the game name to choose any number of linked expansions or add one by name, even offline. Tap **Done** to update the draft. Saved sessions show the names in their details. New plays start with no expansions, and statistics stay grouped by base game.
- Date, reusable internal players, optional scores, multiple winner selection (including no recorded winner), optional single session rating, notes.
- Read-only session detail screens with an Edit action. Unsaved changes are discarded only after confirmation.
- Optional photo-library selection and camera capture. Images are resized to a maximum 1600 pixels and JPEG-encoded, stripping source metadata. Camera permission is requested only when you tap Take photo.
- In the session editor, tap the **…** on a photo, choose **Set as Main Image**, and save to use it in History, All Sessions, and player history. The **Main** badge marks the selection, which defaults to the first photo. Changing the cover keeps the gallery in order and leaves recap sharing unchanged.
- Player profiles and histories, multiple-winner-aware win rates, and head-to-head counts.
- Local atomic JSON persistence, including photo data. New players are added to the internal list only when their session is saved. [Privacy policy](docs/privacy-policy.md)
- Open the gear on Me to edit your display name, manage private iCloud Sync, or share usage analytics. Sync and analytics start off. [iCloud Sync](docs/icloud-sync.md) · [Product analytics](docs/product-analytics.md)

## Statistics

Every selected winner receives one win. Win-rate denominators include only sessions in which the player participated and at least one winner was recorded. No-winner sessions count as games played but not toward win rate. Shared wins are excluded from head-to-head win/loss counts. This first version does not track team assignments, so head-to-head is based on recorded outcomes rather than inferred teams.

## Verification

- Xcode Debug iPhone Simulator builds and model regression tests pass. Simulator resources use local ad-hoc signing.
- Foundation tests passed: ties/multiple winners, losses, no-result exclusion, zero denominator, Codable round-trip, photo-byte round-trip, atomic disk write/read.
- Run `bash scripts/ci/foundation-tests.sh --coverage` for model, store and catalog tests, including a simulated clock and network responses.
- Simulator launch verified on iPhone 18 Pro / iOS 27.2: installed, launched, and visually checked the rendered home screen. The earlier CoreSimulator version mismatch is no longer blocking launch. Session detail/edit navigation, saving, cancellation, and launch animation have been checked in the simulator. Broader device testing remains pending.

### Direct catalog checks for Simulator downloads

- [ ] Confirm that Ledger’s intended distribution qualifies for keyless noncommercial use under the current [BGDB API terms](https://theboardgamedb.com/api-terms). Check attribution, quotas and [caching requirements](https://docs.theboardgamedb.com/guides/limits-and-caching/) before shipping.
- [ ] In an authorized live check, paste `Dune` and `Parks Europe` once each into the editor. Compare the [suggest response](https://docs.theboardgamedb.com/reference/operations/suggest_games/) with the displayed games and years. Check that expansion-only matches stay out of the list. Stop on a rate limit. Automated tests use synthetic responses.
- [ ] During that authorized check, select one game with known expansions. Confirm that `GET /v1/games/{id}` returns the selected `data.id` and direct `data.relations.expansions` entries with `id` and `name`. Verify the individual read quota and cache headers. Check that editing a saved play offline retains its choices.

### Authenticated catalog

Production and Ledger Preview iPhone releases use App Attest with `POST https://tabletopledger.com/api/board-games`. Shared Simulator downloads use direct suggestions and expansion lookups without Firebase configuration. The [setup and live verification guide](docs/authenticated-catalog.md) covers both Firebase registrations and the private Debug Simulator option.

Each authenticated request sends a current Firebase App Check token and a JSON body with the search text or the selected game’s BGDB UUID. Searches require at least two trimmed characters, at most 100 UTF-16 code units and no control characters. If proof or a request fails, recent titles and manual saves still work. The app never retries through another endpoint. A 401 requests fresh proof on the next read. A 429 pauses the affected operation across editors for `Retry-After`.

## Preparing the iPad listing

Keep the existing Tabletop Ledger App Store record, app identifier, and universal app icon. Before enabling iPad distribution, prepare a 13-inch iPad screenshot set for the supported listing languages alongside the iPhone screenshots. A full-screen 13-inch iPad Pro Simulator produces 2064 × 2752 portrait and 2752 × 2064 landscape captures. Show the journal with a selected session, the editor, and Me using synthetic records. Review the final images in the iPad slots in App Store Connect. Windowed and accessibility test captures are for review only.

Run the [iPad Simulator checks](Tests/README.md#ipad-simulator) and complete the [same-account iPhone and iPad checks](docs/icloud-sync.md#two-device-checks) before release.

## TestFlight

The [production TestFlight workflow guide](docs/testflight.md) covers the daily schedule, signing setup, build provenance, and how to confirm delivery in App Store Connect.

## Intentionally not done yet

- Authenticated catalog rollout, user accounts, team management, monetization.
- Public App Store release and support page.
- End-to-end device validation of camera, Photos picker, keyboard behavior, accessibility/Dynamic Type, and relaunch persistence.
- Session deletion/export and player merging. Existing records can be edited.

This is a compiling first implementation, not an App Store-ready release.

## Tabletop Ledger branding
The display name is Tabletop Ledger; the existing `app.luis.GameJournal` bundle identifier and `game-journal-v1.json` storage remain unchanged. The Xcode scheme is still GameJournal.

`TabletopLaunchScreen.storyboard` supplies the static launch surface. `LaunchExperience` starts with the same 75%-visible brand as the static system screen, finishes the fade over 0.2 seconds, then translates a fixed-height composited landscape and content together over 0.85 seconds. The underlying header stays hidden until handoff. Reduce Motion uses a 0.47-second fade sequence without translation. No network request is required. Returning from background does not replay the animation. Assets are in `GameJournal/Assets.xcassets`.

### Simulator launch-screen signing
Build simulators with local ad-hoc signing enabled (no developer account needed):
```
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal -sdk iphonesimulator -configuration Debug -derivedDataPath /tmp/GameJournalBuild CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
```
Do not use `CODE_SIGNING_ALLOWED=NO`: this iOS runtime rejects unsigned storyboard resources with error -67056 and displays a black system launch screen. Ad-hoc signing was verified to resolve it without resetting the simulator or journal data.

## Repository hygiene

The repository contains source, tests, and app artwork only. Local session data, feedback recordings, build products, provisioning profiles, and signing credentials are excluded.
