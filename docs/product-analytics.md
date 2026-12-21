# Product analytics and diagnostics

The production app starts the pinned PostHog iOS package only after explicit
opt-in. The one-time sheet uses the existing expanded consent preference.
Swiping down leaves the sheet open without recording a choice.
Only **Share analytics** opts in. Choosing **Skip for now** or quitting while
the sheet is visible leaves analytics off and prevents another prompt on
relaunch. An earlier choice for the expanded scope still applies. The older
two-event preference cannot enable expanded analytics.

Use **Me → Settings → Privacy → Share usage analytics** to change the choice.
The sheet and Settings both link to the [Privacy Policy](https://tabletop-ledger.github.io/tabletop-ledger/privacy/).
Settings keeps the link available even in builds without analytics.

Debug and Simulator builds omit production setup. The distinct signed
Preview bundle also cannot initialize the production project.

Supported signals:
- PostHog app lifecycle, and named SwiftUI screens (History, Players, Me,
  All Sessions, Session Detail, and Session Editor).
- Successful saves, Play Again opens, explicit draft discards, player adds
  and removals, photo adds, scoring format/category changes, recap opens/share
  taps and successful shares, applied filters, and successful profile name changes. We send action
  categories and counts, never the title, profile/player/Contact names, scores,
  rating, notes, or photos. Use `recap_share_completed` for successful
  completions (not delivery); it has no share-specific fields. The wizard's
  `session_recap_share_tapped` is a separate measure of intent.
- Automatic PostHog crash/exception reporting after consent; sanitized handled
  errors for failed session saves and profile renames; explicit app launch,
  successful session save, and local journal write failure logs. No OSLog
  forwarding, network tracing, replay, surveys, or ad tracking.
- Game suggestion and expansion lookup errors use the same consent gate. The only custom
  properties are `provider` (`bgdb`), `endpoint` (`suggest` or `game`), `failure_category`
  (`transport`, `http`, `rate_limited`, `unavailable` or `decoding`) and an optional
  numeric `http_status`. Separate cooldowns for search and individual game reads
  suppress repeated rate-limit reports. Empty results and cancellations are
  silent. The SDK receives a fixed error without search text, URLs, response
  bodies, catalog IDs or journal data.

## iCloud Sync and display-name adoption

Use `feature_adoption` snapshots to measure active installations. The first
snapshot follows a successful journal open with existing consent or a new
opt-in from the sheet or Settings. Refresh both fields on each launch,
return from the background, re-grant, saved sync setting change or successful
local display name change. Tracking runs in the journal store so a prompt
can use the same operations as Settings. Sync retries, incoming profiles,
failed writes and unchanged names produce no snapshots.
`profile_name_changed` remains a separate action with no custom properties.

| Event property | Values |
| --- | --- |
| `icloud_sync_enabled` | Boolean from the saved journal switch. It stays true while offline or paused and becomes false after turn-off. |
| `display_name_ever_changed` | String `yes`, `no` or `unknown`. A successful local name change permanently sets `yes`, including after a reset to “Me”. |

These are the only two custom fields. PostHog uses its existing anonymous
installation ID. No names, player or account IDs, CloudKit identifiers,
contacts, journal content or new identifiers accompany the snapshot.
The local journal stores the flag with the rename even while sharing is
off. It never syncs the flag. Opting in later reports the current state
without replaying past actions or sending their dates.

A new journal starts at `no`. Older journals can lack the flag. If the
journal has never been bound to iCloud, a non-default self name or a stored
profile edit version proves a local change, including a version left by a
reset. Once bound, even a disabled journal may contain a name or version
from another device. Without reliable local evidence, report `unknown`.
A profile arriving from another device never counts as a local rename.

### Calculate installation shares

For each reporting window, take the **latest** complete `feature_adoption`
by event time per PostHog `distinct_id` **before** filtering on either field.
Count each installation once, even if it sent many updates. Let N be that
count, Y the number with `yes`, and U the number with `unknown`.

- Sync enabled is the count with `icloud_sync_enabled = true` divided by N.
- Confirmed renames account for Y / N. Report U / N alongside it. The
  true share lies between Y / N and (Y + U) / N for this observed group.
  For the known-history subset only, use Y / (N − U).

Leave ratios undefined for a zero denominator. These measures cover
installations that sent a consented snapshot in the window. Older builds,
opt-outs, undelivered events and app use without a new observation can
leave gaps. A later withdrawal sends no update. Reinstalls or restores can
break continuity. These counts cannot identify unique people or accounts.

## Wizard dashboard mapping

Keep existing production events so current graphs continue to work. Use
`session_created` for a new save and `session_saved` for an edit; together
they replace the wizard's all-saves `session_saved` series without double
counting. `source` and `score_mode` are unchanged on `session_created`.
Use `play_again_used` in place of `session_play_again_started`. Other
wizard events use the original names. Player suggestions now come from the
new search field, so the source label reflects that UI.

## Game names on saved sessions

After a successful new save, the existing consent gate sends one
`session_created`. Its `source` still records where the draft started
(`manual` for Log Game or `play_again`). The following event properties
describe the final title. Typing, receiving suggestions, selecting a title,
discarding, failing to save and editing add no creation events.

| Property | Meaning |
| --- | --- |
| `catalog_linked` | Boolean indicating whether the saved game has a catalog reference. |
| `game_name_source` | `catalog_search` for a catalog selection, `linked_recent` or `unlinked_recent` for a recent selection, `play_again` for an inherited title, or `manual` for typed text. Changing a reused title replaces its attribution. |
| `catalog_provider` | `bgdb` for catalog selections and manual searches, including pending and failed lookups. Absent for reuse and `not_searched`. |
| `catalog_search_cached` | Boolean on completed searches only. True for a fresh in-memory cache hit, false for a live response. |
| `catalog_search_outcome` | Manual titles only, as defined below. |

Only the final trimmed query in the editor matters. Leaving the field keeps
the outcome and cancels unfinished work. No query, title, result text, game
identifier, URL, player or journal content enters these properties.

| Manual outcome | Interpretation |
| --- | --- |
| `results_shown` | The catalog list appeared and the user saved typed text. The reason is unknown. |
| `no_results` | A successful response left zero eligible games after filtering, including responses containing only excluded kinds. |
| `not_searched` | No lookup was scheduled for this title, for example below the length threshold. |
| `pending` | No settled outcome before save or cancellation, including time spent debouncing. |
| `unavailable` | A transport, HTTP or decoding failure prevented results. |
| `rate_limited` | The provider returned 429 or its retry cooldown was active. |

## PostHog Trends for consented new saves

Wait for real, consented saves from an instrumented build. Label these
insights **Saved sessions**. They measure final choices on saved sessions
and cannot estimate all search attempts or identify missing-game requests.
Use **Total count** of `session_created` with **both** `catalog_linked` and
`game_name_source` set on every series. This excludes legacy events. Opt-outs
contribute no observations. Use identical time ranges and intervals across
series and leave rates undefined when the denominator is zero.

| Saved sessions insight | Series and calculation |
| --- | --- |
| Catalog-linked share | A filters to `catalog_linked = true`. B includes all qualifying saves. Use `100 * A / B`. |
| Title source | Break down all qualifying saves by `game_name_source`. |
| Manual entry | Filter to `game_name_source = manual` and break down by `catalog_search_outcome`. Include all six outcomes. |

For provider quality, filter to `catalog_provider = bgdb` and use three
mutually exclusive series with the same baseline filters.

- **A** counts `game_name_source = catalog_search`.
- **B** counts `game_name_source = manual` with `catalog_search_outcome = results_shown`.
- **C** counts `game_name_source = manual` with `catalog_search_outcome = no_results`.

**Manual save rate after suggestions appeared** uses `100 * B / (A + B)`.
This includes displayed cache hits. **No-result rate among saved sessions
with a completed live search** filters every series to
`catalog_search_cached = false` and uses `100 * C / (A + B + C)`.
Neither rate counts reuse, skipped searches, pending requests or errors.
Keep the underlying counts visible when volume is low.

## Consent and verification

App-level event properties are allowlisted. The SDK can associate events using
an anonymous installation identifier after consent; this is not equivalent to
the old independent UUID for every event. Logs remove their SDK identity
context. Events opt out of GeoIP enrichment. Source IP is visible in transit;
keep server-side IP discard enabled. Crash reports contain diagnostic stack
data; redact exception reason strings and do not pass raw application errors.
Person profiles are disabled and the app does not identify a user.

On withdrawal, block the old SDK network generation, cancel its network
tasks, opt out and close the SDK, then remove the version-pinned event/log
queues. The next opt-in checks that cleanup succeeded before starting the SDK.
The SDK's native crash marker is retained so it can recognize a crash recorded
after consent was withdrawn. Reverify all of this before upgrading the SDK;
already delivered data cannot be recalled by turning the switch off.

Run Foundation and native tests using synthetic journals with no production
traffic. Before release, use a separately authorized isolated PostHog test
project to inspect actual event, crash, and log payloads and verify:
- cold launch with no consent sends nothing;
- opt in, lifecycle/screen events and actions produce one intended signal each;
- inspect `feature_adoption` on launch, later opt-in, sync on/off and a rename
  followed by a reset. Verify only the two bounded fields and the expected
  SDK envelope, with no names, journal data or account identifiers;
- induced write errors send only the expected diagnostic data;
- opt out with uploads queued/offline, reconnect, relaunch, and opt in again
  without sending the old payloads;
- run an isolated test crash and verify the native share sheet still opens.

Before release, compare the opt-in sheet, Settings and the
[privacy policy](privacy-policy.md) with the published disclosure. They
should explain the sync setting and rename history. Check that the published
policy covers earlier changes when someone opts in later.
The app manifest declares Product Interaction for analytics. The pinned
PostHog manifest also declares Other Usage Data. Review the combined
archive manifest and App Store Connect classifications for usage data,
identifiers and diagnostics. Review GitHub-hosted and self-hosted CI and
dSYM upload needs. Publish the updated disclosure with the release that
enables collection. No live dashboard or App Store changes are required to
run the synthetic tests.

## Activation and feature use

Use anonymous installation IDs observed while opted in. Consent can start late
or end early. Reinstalls, switching devices and missing events limit these
estimates. Use App Store Connect for downloads and acquisition sources.

* Count each installation's earliest observed `session_created` across all
  available history as first save. For activation, divide installations with
  a save after their first observed `session_draft_started` by installations
  starting a draft in the cohort, using the same follow-up window. A manual
  start means Log Game and play_again means Play Again. Edits create neither
  event. Multiple drafts can precede a save.
* For repeat logging, cohort by first save time and allow a full 30 days of
  observation. Divide installations with another creation on a later UTC
  calendar day within 30 days of that first save by all mature first savers.
  Ignore extra saves that first day.
* Compare explicit `session_editor_discarded` counts by source and last stage
  to draft starts. Stages track title/expansion (game_lookup), roster (players),
  score/winner/format/category (scoring), and notes/photos/save attempt (review).
  These are actions in a single editor. Cancel followed by Keep editing,
  backgrounding, child sheets, failed writes and termination do not close a draft.
  The editor blocks interactive dismissal. Unobserved exits remain unknown.
* Each saved or explicitly discarded editor, including edits, contributes one
  `catalog_search_summary`. A catalog selection wins, otherwise use the last
  eligible lookup (results_shown, no_results, unavailable, rate_limited,
  pending), or not_searched. Divide each outcome by all summaries. This
  measures editor use independently of final saved-title attribution and
  server request/cache rates. `expansion_selected` counts additions committed
  from the picker by catalog or manual source. Divide by all additions.
* `session_filters_applied` includes filter_count and filter_types (game,
  outcome, player, date, shared). Count applications containing each type
  over all applications including clears. Types overlap.
* For `feature_prompt`, divide explicit actions by shown events per kind.
  Sync accept and skip mean Enable and Not now. Display name continue means
  Save and preview, skip means continue unchanged, cancel means close.
  Swiping away gives no explicit answer. Use feature_adoption for state.

### Private sharing

* Sender totals separately count `private_invite_created` per new recipient
  after group save and `private_invite_share_completed` per completed system
  activity including copy. Re-sharing is possible. Neither measures delivery.
* Recipient `private_invite_acceptance` records accepted or failed per explicit
  attempt from inbox or invite_link. Divide accepted by completed attempts per
  surface. Failures group into account, offline, unavailable, conflict, invalid
  or unknown. Cancellation, preview and automatic Inbox reconciliation are excluded.
* Count `received_recap_opened` once per populated presentation including repeat
  visits. Report installations changing stats over installations opening recaps
  and the enabled/disabled split of `received_stats_changed` transitions.
  Neither event implies a new acceptance.
* `sharing_request` counts successful connection and player_match actions by
  surface where performed (inbox, recap, sharing_connections). Report requests,
  withdrawals and disconnects separately. Among decisions report accepted or
  approved over all decisions including declined, per kind. Automatic sharing
  has no request flow yet. Never join accounts or interpret sender and
  recipient totals as a matched conversion rate.

The opt-in describes actions and excludes journal contents. Settings describes
optional usage and diagnostics. Review the updated policy and confirm published
disclosures before shipping. In an isolated project check that no free text,
links, record IDs or recipient identifiers accompany the categories above.


## Masked session replay (not enabled in shipping builds)

An earlier analytics opt-in never grants replay. In a validation build, the
single analytics setting can grant replay only after its disclosure is accepted.
Existing opted-in users see a one-time offer and can keep their existing
analytics without replay. Turning analytics off closes and revokes the SDK
connection and discards queued data; already received recordings are not
automatically deleted. Replay keeps SDK text, image, and system-view masking
enabled and disables replay network telemetry.

Before setting the Boolean `LedgerMaskedReplayValidated` Info.plist key in a
shipping build, validate on a physical iPhone with a separate PostHog test
project and invented private data. Inspect **received** recordings across
History, Me, the editor, photos, Contacts, sharing and system sheets, including
animations, overlays and keyboard transitions. Verify text, scores, notes,
names, game titles, photos, contacts and share links cannot be reconstructed,
and confirm snapshots stop after either opt-out, including after relaunch.
Confirm receipt in the dashboard and update App Store privacy disclosures before
release. Do not use a real journal or enable recording in the production project
for this validation.

The gate reads the actual processed Release `GameJournal/Info.plist`. For the
local synthetic-device build, add
`<key>LedgerMaskedReplayValidated</key><true/>` to the top-level dictionary
and locally substitute the separate test-project ingestion token in
`PostHogConsentSink.projectToken`. Archive and install that isolated Release
build only on the test iPhone; do not commit either validation-only edit.
Before rollout, if the audit passes, make a separate release PR adding that
Boolean key to `GameJournal/Info.plist` while retaining the production token.
Verify the final archive's effective key with
`/usr/libexec/PlistBuddy -c 'Print :LedgerMaskedReplayValidated' <app>/Info.plist`.
The pinned SDK discovers SwiftUI text/image layers via native class and layer
heuristics; source inspection alone does not guarantee there are no gaps.
Console capture in replay is explicitly disabled as well.
