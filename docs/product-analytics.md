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


## Diagnostic links

When usage analytics is on, PostHog creates a pseudonymous person profile
under the SDK-generated installation UUID. SDK log records carry the same ID
as analytics and exceptions, enabling installation lookup and the person
profile’s Logs tab. Ledger never calls identify with a name, account, or
cross-device ID. Default person properties and geographic enrichment remain
disabled. Existing field redaction still applies. Session IDs are not attached
to logs or exceptions; neither recording nor replay is enabled by this change.
Turning off the current analytics switch revokes future uploads.

Before rollout, verify the profile Logs tab and error association in a separate
PostHog project with a synthetic install. Check that opt-out stops both and
review App Store privacy disclosures before releasing, including whether
the installation identifier makes usage data and diagnostics linked to a user
under Apple’s definitions.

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
a pseudonymous installation identifier after consent; this is not equivalent to
the old independent UUID for every event. Logs retain only the SDK installation
ID for correlation; session and screen context stay off. Events opt out of GeoIP enrichment. Source IP is visible in transit;
keep server-side IP discard enabled. Crash reports contain diagnostic stack
data; redact exception reason strings and do not pass raw application errors.
Pseudonymous installation profiles are enabled. Ledger never identifies a named user.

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

## Product Validation and Growth and Engagement verification

Use consented installations, grouped by the existing installation identity.
A first save here means the first successful local creation observed by this
instrumentation. It can be later than the user's first game or first app use.
Keep missing fields from older versions unknown, report their counts separately
and exclude them from metrics requiring that classification.

- [ ] Check `distribution_channel` on Application Installed, Updated, Opened,
  Backgrounded and product events. In production-bundle release builds an
  existing App Store receipt named `receipt` maps to `app_store` and
  `sandboxReceipt` maps to `testflight`. Missing or unrecognized receipts
  yield `unknown`. This assumes only store-distributed builds in that bundle.
  Compare against known distribution cohorts before filtering dashboards.
  Debug, Simulator and Preview remain excluded. An install event requires
  SDK observation and cannot estimate all downloads.
- [ ] Count `session_created` with true `has_photo` over creations with a
  boolean value. Check a saved photo, then a separate draft with the photo
  removed before save. Failed writes, edits, sync imports and received recaps
  contribute zero creations. Split by `game_date_recency` (today, yesterday,
  older, future, unknown) using local calendar days at persistence. Check a
  save across midnight. Never infer play dates from logging timestamps.
- [ ] Count deliberate visits using only `session_opened` with
  `entry_point=history`. For reach divide distinct visiting installations
  with a previous creation by active installations with a previous creation
  in the same reporting population. Check list navigation, Back and reopen,
  sheet dismissal and redraw. Expect one event per populated presentation.
  On iPad, tap the already selected row after automatic selection or a save.
  Expect one additional History event for that first deliberate tap only.
  Separate `after_save`, `shared_recap` and `unknown` (including automatic
  split-view selection and unclassified routes). Keep `received_recap_opened`
  for existing reporting.
- [ ] Divide `first_session_share` events by eligible `session_created`
  events (new instrumentation with recency and photo fields). Use cumulative
  counts since rollout with matching installation coverage. A share can occur
  much later than creation, so arbitrary date slices cannot measure conversion
  of sessions created in that slice. No session join is available. Compare
  with raw recap and private invite completion totals. Complete an image export,
  restart, then share invites for two recipients. Expect three raw completions
  and one first share. Check the reverse order, cancellation and failure.
  System activity copies count on success. Direct Copy link bypasses the
  activity and stays excluded. Local defaults hold only pending eligible
  session keys, removed on first completion or withdrawal. Legacy sessions,
  received or synced copies and pre-consent saves cannot qualify. Play Again
  creates a separate eligible record. Deletion, opt-out and lost events may
  lower observed conversion.
- [ ] Among creations carrying a known `first_save_context`, divide
  `invite_accepted_before_first_save` by that plus `no_observed_invite`.
  Check both manual and play_again sources. Only explicit successful inbox
  or link acceptance before that save qualifies. Try a failure, preview,
  automatic reconciliation and acceptance after saving. Later saves omit
  context. Withdrawal clears pending acceptance and purges queued data.
  A local first-save flag prevents recounting after re-enabling. These are
  sequences of observed actions and successful attempts, never evidence
  of acquisition or delivery.

### Repeat logging cohorts

Use creation event timestamps in UTC, irrespective of selected game date.
Anchor on the first observed creation (day 0), deduplicate logging days per
installation and use a separate mature denominator for each row. Require
data through the end of the final UTC day for calendar windows. Use the
existing elapsed-time cutoff for the 30-day measure. Exclude truncated
observation windows even for early successes.

| Measure | Numerator among mature first savers | Required follow-up |
| --- | --- | --- |
| Return on days 2–21 | Any distinct logging day with offset 2 through 21 inclusive | Through day 21 |
| Existing 30-day return | Any later UTC logging day within 30 elapsed days of first save | 30 elapsed days |
| Third logging day | At least three distinct days including day 0 through day 60 | Through day 60 |

Check synthetic offsets 0, 0, 1, 60 (30-day and third-day only), 0, 21
(both return measures only), 0, 22 (30-day only), and 0, 2, 61 (both
returns only). With data ending on day 20 none of these cohorts are mature.

### Example sanitized properties

Synthetic examples after the SDK allowlist, omitting optional SDK metadata.

```json
{
  "session_created": {"source":"manual","score_mode":"single","catalog_linked":false,"game_name_source":"manual","catalog_search_outcome":"not_searched","has_photo":true,"game_date_recency":"yesterday","first_save_context":"no_observed_invite","distribution_channel":"app_store","$geoip_disable":true},
  "session_opened": {"entry_point":"history","distribution_channel":"testflight","$geoip_disable":true},
  "first_session_share": {"distribution_channel":"unknown","$geoip_disable":true}
}
```

### Deferred revenue

Revenue per activated user remains unavailable. For a future 30-day cohort,
divide verified net proceeds during each installation's first 30 elapsed
days after activation (first save) by all mature activated installations,
including non-payers. Require a real revenue source, attribution and refund
rules before reporting. No purchase collection or paywall is enabled here.
