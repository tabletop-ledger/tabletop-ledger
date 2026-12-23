# Private session invitations

Open a saved session and choose **Invite to session**. The same sheet handles one person, several people and existing invitations. Tap the game banner to preview the read-only recap. **Share recap** in Session actions still exports an image.

Nobody starts selected. Pick the players you want to invite, using the row number and score to distinguish namesakes. Your own row is excluded. A **Connected** badge means Ledger has verified the saved player’s connection. When exactly one row matches the saved player, selecting it uses the confirmed account and suggests that exact entry. If Ledger can’t verify a unique match, enter the address yourself. For other players, enter their Apple Account email. You can type part of a name or address and tap a suggestion from the Contacts you allow. Selecting an address only fills the field. Manual entry works without Contacts.

Choose **View only** on a selected row to omit its suggestion. **Add a view-only guest** lets you enter an address without selecting a player. Use a separate Apple Account for each invitation. You can invite up to 20 people with individual links.

Tap **Review** to check each new recipient, question, player number and score or view-only status. Go back to make changes. **Create** authorizes the listed accounts in iCloud. Guests may see the invitation in Inbox right away. You can also use **Copy link** or **Share link** for each person. You decide whether to send a message. Closing the sheet or canceling delivery leaves access in place.

**Link shared** and **Link copied** describe your last successful action for that person. They don’t confirm delivery or acceptance. Canceling or encountering an error leaves the previous label in place. The labels clear when you close **Invite to session**.

Reopen **Invite to session** to retrieve a private link, check acceptance, or invite more people. Only new recipients appear in the next review. Existing links, participation choices and suggestions stay in place. New guests can see any gallery already shared with this set of invitations.

Under **Current invitations**, **Pending** and **Accepted** show the status of each private iCloud invitation, including those for **View only** guests. Copying or sharing a link leaves the status unchanged. The badge reveals nothing about the guest’s decision to count a play.

Reopen the sheet, tap Refresh or pull down to check again. If Ledger can’t verify a guest against the original invitation, their row has no badge. An unassigned group link has no individual status.

Tap a current recipient to change their suggestion or remove access. A change shows the current and new player before you confirm. Only that guest needs to confirm again. Switching to **View only** stops counting the play and keeps recap access. **Remove access** revokes only that guest’s invitation. Changes to the proposed player also end any connection based on that proposal.

## Earlier invitations

An original Apple-managed invitation still has **Manage access** inside **Invite to session**. Keep using it for its existing participants and link. Their original photo setting is separate. New people can receive individual links alongside the original invitation. An existing participant or reserved row cannot be added again this way. Use the original controls to resend an existing link.

Earlier individually addressed invitations keep their roster, links and photo setting. Tap the share icon beside a current recipient to retrieve their link again.

## Inbox

**Inbox → Pending** puts connection and player requests first, then every pending session invitation. Unread invitations come first, even when they’re older. Opening one checks access and marks it read on this device. **Not now** leaves it pending. **Accept invitation** opens the read-only recap. Only a separate participation confirmation counts a play.

The Inbox badge counts unread player requests and invitations, plus incoming connection requests that need a reply. Suggestions and sent requests don’t add to the badge.

Tap **Recent recaps** beside Pending to jump to the three most recent accepted recaps by play date. When there are more, **See all shared sessions** opens **All Sessions** with the **Shared sessions** filter on. Older recaps keep their access and stats choices. You can also find them in History.

Inbox works with private journal sync off. The app checks on launch, in the foreground, while active, on reconnect and when you pull down to refresh. While offline, invitations and connection actions are hidden and opening recaps from Inbox is disabled. Previously downloaded recaps remain available in History. Switching iCloud accounts clears the previous account’s items.

Creating an invitation for a player or a view-only guest can make it visible in their Inbox immediately, even if you cancel the link sheet. Both people need an updated build in the same CloudKit environment. The recipient must have opened Ledger online with the invited account. If setup finishes after creation, the sender’s next refresh retries delivery. For older builds, a missing account identifier, an ordinary Apple sharing sheet or a missing invitation, send the private link with **Messages** or **Mail**. Open it there to review it. Ledger never guesses an account from a name or address book entry.

## Player requests

On an accepted view-only recap, tap **I played in this session**. Choose the player by name, position, score and result, then tap **Send request**. The host’s row and reserved rows are unavailable. Closing the sheet sends nothing. Private **Link** controls stay separate. **Withdraw request** cancels a pending request without giving up access.

On the host’s device, **Inbox → Pending → Player request** opens the saved session for review. Check the guest and player, then choose **Approve** or **Decline**. Either choice keeps the recap read-only. Approval identifies the guest as **You** on that row in their recap. Only the guest can choose **Count in my stats** or **Don’t count**. The existing duplicate review still applies. A match applies to this session alone and creates no sharing connection.

Both people need an updated app and access to iCloud. For older recaps the host must refresh first to publish eligible rows and register their Inbox key. Ledger checks for requests during the existing refresh cycle. It doesn’t send push alerts.

## Sharing connections

After a guest accepts a private invitation with a verified suggested player, look for **Remember [player] for future invites?** in **Inbox**. This works for a single invite or an individually addressed guest in a group. The suggestion has no badge. Check the player, game, date, row, score and result, then tap **Ask to connect** or **Dismiss**. Accepting a recap never sends a request. Repeated sessions with that player and guest account share one suggestion.

Dismissing the suggestion leaves **Ask to connect** available in **Me → Settings → Sharing connections** and under **Invite to session** on the saved session. Choosing **Not now** on the session also leaves the manual action available in **Sharing connections**. All three places show the same **Pending** request and **Cancel request** action. Sent requests have no badge.

The **Connect for sharing** card appears above session invitations in **Inbox → Pending**. Check who is asking and the proposed player, then choose **Connect** or **Decline** right there. Tap the game to review the recap if you like. You can also reply from the recap or **Sharing connections**. Ledger uses the name provided by iCloud when available. Only Inbox shows a badge. Answering or canceling clears the request across these screens on refresh. Neither choice changes recap access, counts a play or sends another invitation. Declining sends no separate notification.

As a guest, accept the invitation and confirm your suggested row in the recap. In **Inbox → Recent recaps**, tap **Ask to connect…** next to your confirmed player. For an older session, open its recap from **See all shared sessions**. Check the sender, player, game, date, score and result. **Not now** sends nothing. Only **Ask to connect** sends a request. A view-only invitation or a private link to a co-player cannot verify your own row. Ledger never uses names or Contacts to find a match.

**Withdraw request** is available while you wait. Stopping participation also withdraws a pending guest request. Once connected, either person can disconnect separately. The original sender can **Approve** or **Decline** in **Inbox → Pending**. The same pending request appears in **Sharing connections** and on the session. Approval lets the sender select the saved player in **Invite to session**. It leaves all invitations, recap access and stats choices unchanged. If both people ask at once, the sender’s request takes priority and the guest still chooses whether to connect. A second request cannot approve the first.

A link icon and **Connected for sharing** identify the confirmed player in recent results and search. The badge works without Contacts. A connection alone never sends a game. Ledger checks the connection again before creating an invitation. If it changed, reselect the player and review the recipient again.

Either person can disconnect in **Me → Settings → Sharing connections**. This leaves recap access and stats choices alone. The sender can ask again on an eligible accepted invitation or select the player in a new session, enter their email and ask after acceptance. Reconnecting requires fresh consent. Revoking the original invitation or removing the proposed player ends the connection on refresh.

## Automatic recaps

Automatic sharing starts off for each connection and works in one direction. The person who logs the game can offer it once from **Inbox → Suggestions**, without a badge. **Dismiss** leaves the manual offer in **Me → Sharing connections**. An offer creates an empty, private, read-only feed for that guest. It stays pending until the guest chooses **Accept** or **Decline** in Inbox, or the sender taps **Cancel offer**. Connecting or accepting a single recap does not enable the feed.

When logging a new game, including **Play Again**, check **Share this recap** above Save. Tap a name to skip that player or turn the switch off for this game. The button shows the number of selected recipients. Each person receives only their own copy of the recap with the game, date, names, final scores and winners. Notes, ratings, photos and the delivery list remain private. Only a verified, connected player in this game can be a recipient. If access cannot be verified, save the game and use **Invite to session**.

The journal saves locally before delivery. An unconfirmed delivery appears on the saved game. **Retry sharing** rechecks the original recipients. It never adds later connections. On the other side, **Inbox → New recaps** lets the guest open the read-only recap or mark it read. Read status is local to the device. The separate **Count in my stats** decision is still required.

Use **Me → Sharing connections** to stop sending or receiving future recaps, or disconnect. Neither action removes past recaps. To withdraw a previously shared game, use **Remove access** for that player under **Automatic recaps** on the saved game. Corrections update existing copies. Removing the nominated entry or deleting the game withdraws the corresponding copies on refresh. Reconnecting needs a fresh offer and acceptance.

## Photos and accepted sessions

**Include all photos** appears in the invitation sheet when a session has photos. It starts off. Turn it on to see the entire gallery in saved order. People who accept now or later will see these photos and any you save later. Changing the main image has no effect. Existing invites start with photos off. Choose **Photo sharing** under **Current invitations** to change the setting without sending new invitations. Turning it off leaves the recap available. You can’t recall screenshots or copies saved outside Ledger.

The editor calls out new photos beside Save when the gallery is shared. If Ledger hasn’t been able to check the sharing status, it warns that new photos could be shared. Removing the last photo leaves the setting on for future photos until you turn it off.

Ledger uses the Apple Account signed in to iCloud. Opening the original invitation shows a compact system dialog with no session details. **Not now** dismisses it without accepting. **Accept invitation** opens the read-only recap once iCloud confirms access.

Accepted recaps have a **Shared** badge. **History → Recent sessions** shows the three newest sessions by play date, including accepted recaps. Open **See all sessions** in History or Me for the full list. The **Shared sessions** switch in the filter sheet limits results to accepted recaps. Game and date filters apply to both kinds of session. A shared date keeps the owner's calendar day across time zones. Accepting an invitation leaves your stats unchanged.

## Counting a play

If the owner suggested your row, check the name, row number, score and result under **Did you play as [player]?** The row shows **You** only after you confirm. **Keep view only** preserves access. **Review suggested player** lets you reconsider. **Count in my stats** includes one play in History, Me, Games Played, weekly activity and most-played game totals. Your player and **My outcome** filters use that choice. Wins include co-wins. A session with no winner counts as a play and stays out of win rate. Scores alone never determine the winner.

If your journal contains the same game on the same calendar day, choose **Count both** only for separate plays. Ledger compares titles ignoring case and repeated whitespace. A newly synced match or a corrected title or day can require another review. Neither record is merged or deleted.

**Stop counting** keeps read-only access. **Remove from my view** also hides the recap on this installation. Reopening and accepting the invitation restores the recap without confirming participation. Owner corrections update the result. Removing the proposed row or revoking access ends the contribution. Your own entries and saved players stay in your journal. Me and All Sessions distinguish logged and shared counts.

## Linking other players

Tap **Link** beside a score in an accepted recap. Check the row number, name and score. Search your saved players and use their game history to distinguish namesakes. Choose one and tap **Save link**, or choose **Create a new player**, review the name and tap **Add & link player**. Closing the sheet discards the draft. You can leave any other row unlinked. The suggested row for your own participation stays separate.

Only you see your links. Tap a linked name to correct it or choose **Remove link** and confirm. This keeps the player in your Players list. The picker never searches Contacts or selects a player based on the shared name.

Once you confirm you played, each linked co-player counts once in **Most played with** and **Played with**. A view-only session adds no credit. Reordering rows or correcting scores preserves the links. Replacing or removing a row ends its contribution. Stopping participation, removing the recap, or losing access ends all credit from that recap. Your logged games still count independently.

Links and newly created players save together in your local journal. Turn on private **iCloud Sync** to use them on another device with that account. Older recaps can be linked once the owner refreshes them with an updated app.

If Ledger is absent, install the distributed build and reopen the original invitation in the app that delivered it. For ordinary share links, opening Ledger alone cannot recover the invitation. Any install instructions should contain only generic installation and reopening steps.

## CloudKit data and access

Each invitation shares one record hierarchy rooted at `LedgerSharedRecap` in an account-scoped `LedgerSessionShares-…` custom zone. Its sole application field, `recap`, is JSON containing the game title, the owner's calendar day normalized to midnight UTC, and an ordered list of session-scoped display names, optional displayed final scores, and recorded winner flags. Breakdown sessions also include ordered category names and optional integer scores in player order. Existing totals-only recaps keep that scope on refresh. The ordered `rowIDs` list holds opaque hashes scoped to the share, entry and player. A new invitation gets different tokens. Recipients store only a hash of the account-scoped share key and token paired with their saved player ID, outside the shared hierarchy. A nominated recap also carries a `proposal` with a random ID, current row index and a hash of the share and participant IDs. Only an enabled gallery adds `photoIDs`, an ordered array of random keys for child records. The preview and the read-only detail use the same recap model and card. The invitation title is generic and has no thumbnail.

The full `LedgerRecord` and its contents asset, the private journal zone, unrelated sessions, notes, private photo records, ratings, category IDs, inactive scoring fields, saved player records and IDs, and device and contact identifiers stay outside the shared hierarchy. A sibling `LedgerSharedRecapSource` in the owner's private database tracks the session version and date, plus the profile or player record versions for the names in that session. It has no parent or share reference. For a shared gallery, this private stamp also binds the opt-in to the share and maps attachment versions to random child keys. Older stamps carry no grant. The owner reconciles photo versions separately from recap edits, retaining entries while a private attachment is still downloading and remembering removals to prevent an older device from restoring them. The server enforces participant permissions on the shared root. The public permission is `none`, and Apple's sharing options limit participants to specified recipients with read-only access.

Each `LedgerSharedPhoto` child has the recap as its CloudKit parent and one `image` asset. Ledger redraws the image as a bounded JPEG, including for legacy photos. Uploads, removed child records, the ordered keys and the owner stamp change atomically. The private sync setting and the exported recap image are independent of invitation sharing.

Viewers fetch recap metadata first, then load each photo separately when they open the detail. Downloaded photos remain available in memory while offline during that app session. Missing photos retry on reconnect. Removal, disabling photos, or loss of access drops the affected cache entries and closes an open gallery when the change reaches the viewer. Removing the session from view or switching accounts clears the corresponding cache immediately.

For earlier Apple-managed invitations the private source also stores the selected entry and player IDs. Once Apple's sheet establishes a single invitee, the owner's next refresh binds the proposal to that CloudKit participant. Only the matching accepted, read-only private participant gets the choice. The binding follows reordered rows and ends when the row is replaced. Older recaps without a proposal remain view only.

The owner's unshared nomination optionally stores a connection binding with a fresh random request ID, a digest scoped to both accounts and the request, and the identity of a separate private share. Only the original accepted private participant with read-only access can be nominated. The recap's optional `connectionOffer` contains the request ID and a restricted iCloud invitation URL. That URL grants no access to other participants. The corresponding `LedgerSharingConnection` marker is an independent, empty hierarchy with one specified read-only invitee. Its record name binds the request to the proposal. No saved player IDs or account digests enter either share.

Only an explicit Connect accepts the marker. The guest checks the original recap, container, owner zone, marker ID and permissions before accepting. The owner checks both shares on refresh and before creating an invitation for a connected player. Leaving the marker share or deleting its root disconnects the pair. No device address book is used to find an iCloud account.

The sender's device pins the first displayed suggestion to its original nomination. An opaque key scopes it to the container, sender, saved player and guest account. Dismiss and Ask save a fieldless, unshared `LedgerSharingConnection` record at this key in the sender’s private zone. This keeps a suggestion from returning after a cancellation, decline, disconnect or later invitation. A manual request still requires a current eligible match.

Decline saves the guest’s private dismissal for this recap and offer. An encrypted guest signal identifies the declined offer. If delivery is interrupted, the replying device can queue an opaque receipt using the existing public `LedgerInboxEnvelope` type. The record has no application fields or routing bucket. Its ID is derived from the container, both accounts, recap share, proposal and random offer ID. CloudKit still supplies creator and timestamp metadata. For either path the owner verifies that the nominated guest created and last wrote the record and that it matches the exact pending request. The owner clears the offer and private binding and deletes the consent marker together. A different offer or a confirmed connection is unaffected.

The replying device retries queued receipts on refresh while the verified offer remains pending and removes the receipt after a complete refresh no longer finds the offer. Older private dismissals stay private. Both people need an updated build for new declines to resolve on both sides. Journal sync, notifications and push permission are independent of these checks.

A guest can initiate a connection only for a currently accepted read-only share with the matching participant key and a privately confirmed proposal. Before sending, Ledger reads the current recap and private participation choice again. The guest writes a `LedgerConnectionSignal` by opaque record ID. CloudKit checks its change tag to prevent overwriting a newer request. Its ChaChaPoly-encrypted payload holds only a random request ID and optionally the ID of a declined sender offer. Withdrawal and guest disconnection replace the request ID with an empty state. The address, encryption key and reply digests use distinct purposes scoped to the container, both accounts, random proposal and share-specific participant key. There is no public query or plaintext session content. The owner checks CloudKit’s creator and last writer against the verified private participant. Possession of ciphertext or a display name grants no access.

The owner’s answer is an opaque `connectionReceipt` digest for that request, saved atomically with the private nomination and the read-only recap. An approval is valid only while the matching guest request, participant, private saved player and published proposal all remain valid. A decline or owner disconnect closes that request. A new request has a fresh ID. Ledger checks connections across both Apple-managed and individually addressed shares. Inbox, Me, session actions, player badges and invitations use this same list. A private change tag prevents simultaneous owner actions on separate sessions from reserving the same player or account. A forward marker takes priority over a crossed guest request, which is closed without accepting the marker.

For new invitations Ledger resolves each email or verifies the selected connection and uses its CloudKit account ID to create a separate private, read-only share. Each guest root has a common opaque session prefix and a random suffix. The guest’s proposal is bound to the share and participant before delivery. No one-time links are used. The single owner-only source contains the roster, email addresses or connected player labels and IDs, share bindings, optional row selections, consent bindings and photo grant. A shared root never contains the roster or other guests’ proposals. If photos are enabled, each root has its own photo children. The group limit keeps changes to all eight photos per guest, roots and private source in one atomic operation. Updates check the source change tag so concurrent hosts cannot reserve the same row twice. Score, name and order edits retain the proposal ID for a surviving entry and player. Changing the assignment generates a new ID.

The original Apple-managed hierarchy and an addressed group cannot safely share a private source. When an Apple-managed root exists, new invitations use an independent owner-only `invitations-recap-…` source of the same record type. An existing addressed group continues using its own source. Adding a guest preserves the original share, source and photo grant. When a new guest gets a player row, Ledger removes the offer for that row from the original recap in the same transaction. Revocation, connection changes and gallery edits use the corresponding source. Session deletion removes both hierarchies and their connection markers.

The recipient's private iCloud database holds one unshared `LedgerSharedParticipation` record per account-scoped share ID (or logical session for an addressed group), independent of journal sync. The `choice` bytes contain the proposal ID, the decision and share-specific hashes of reviewed local matches. No journal entries or outcomes are copied into that record. Every device derives stats from the current accessible recap and a matching decision. Saving the choice requires a connection.

Editing the saved session or changing a participating player’s display name refreshes the shared recap. Removing the local session deletes its shared root when iCloud is reachable. Recipients keep recaps in memory and recheck access in the foreground, on reconnect, and during active polling. When CloudKit confirms access has ended, Ledger removes the recap from the list and closes its detail. The viewer's removal list stores only opaque keys scoped to the viewer's iCloud account and share.

## One-off invitation delivery

An unaccepted private share needs a URL for CloudKit metadata lookup. The sender writes a private, unshared dispatch in the same transaction as each newly addressed share. Its ID binds the container, sender, recipient and exact share. The sender rechecks the original pending read-only participant before sending. A repeated refresh uses the same ID. No existing recaps are backfilled. This uses CloudKit without a separate server, push notifications, notification permission, subscriptions or an ongoing feed.

The recipient registers an encryption key in the matching CloudKit container. Other authenticated users can fetch the public key by an already known CloudKit user ID. The sender checks the server-provided writer of that key. The dispatch encrypts only the iCloud URL using CryptoKit HPKE (X25519, SHA-256 and ChaChaPoly), bound to the two accounts, container and envelope ID. CloudKit's public database contains ciphertext, a routing bucket that can match multiple recipients and CloudKit system metadata including the creator and timestamps. The bucket is the first byte of the public key digest. It only narrows a query. Never put plaintext links, account addresses, session data or private keys in those records.

The recipient checks the record creator and writer, decrypts locally, and passes iCloud URLs only to CloudKit. Fresh metadata must agree with the signed-in account, sender, container, owner zone, share, recap root and private read-only permission. The app checks again before review, acceptance and reopening. A public record alone cannot make a row visible. Repeated deliveries converge on one invitation. Only opaque read markers persist on the viewer's device. When the sender sees acceptance or removal, it cleans up the encrypted reference and private dispatch. A delayed cleanup cannot restore revoked access.

### Player request delivery

For view-only recipients the root’s optional `matches` field maps eligible row tokens to random offers. Correction and reordering retain an offer. Removing, replacing or reserving a row retires it. An addressed group uses each guest’s own root and the shared owner-only reservation list. A system share can serve several viewers. Its responses use separate opaque keys derived from the container, both accounts, share and participant. Only the matching viewer projects the approval into a participation proposal. The proposal ID changes with each approval.

When both kinds of invitations coexist, Inbox checks each root against its own source. Approving either kind of request removes competing offers for that entry. Both use the original root’s change tag to prevent concurrent assignments.

A guest writes one change-tagged `match-` record per participant in the existing `LedgerInboxEnvelope` type. For this prefix, `sealedURL` holds two separately encrypted copies of a request ID, opaque root name and offer ID, one for the host and one for the guest’s devices. These records never go through invitation URL handling. Withdrawal clears the ciphertext and bucket with a conditional write. The guest’s app also clears them when it sees the exact answered request. A stale or inaccessible request can remain encrypted but cannot authorize a match.

The host checks the CloudKit writer against the currently accepted private read-only participant and verifies the local session, private source, published row and offer. At approval or decline the host fetches the request again, then saves the share, source and affected roots together with change-tag checks. Concurrent assignments must refresh after a conflict. The public request and the owner’s private transaction are in separate databases. Test simultaneous withdrawal and approval with two signed accounts.

### Automatic delivery boundaries

The owner saves a dismissal or consent binding in the original unshared nomination. The original recap carries only an optional `automaticOffer` with a fresh nonce and restricted iCloud URL. Its target is a new fieldless `LedgerSharingConnection` root shared with one specified read-only participant. The root name binds the nonce to the original nomination, participant and connection generation. Each feed has its own encrypted `LedgerConnectionSignal` reply scope using the existing creator and last-writer checks. The sender requires both CloudKit acceptance and an affirmative in-app reply. A guest stop records withdrawal while preserving the receipt needed for earlier recaps. Neither side relies on push, a public URL or an additional server.

Each opted-in guest gets a separate `LedgerSharedRecap` child under that guest’s feed. The app rechecks the single participant, the original connection, the exact entry, the guest signal and the account before publishing. A change-tagged, unshared `LedgerSharedRecapSource` sibling per owner, session and guest records the binding and source versions. The child and stamp are saved atomically. A revoked stamp prevents delayed retries from adding a child back. Corrections preserve the participation proposal and share-specific row tokens. A change in audience requires a new offer. Refresh and reopening validate the current read-only participant, feed and matching receipt before displaying the child.

Use the record types and permissions listed below. Both users need a compatible build. The owner’s private transaction and the guest’s public signal are separate CloudKit operations. Verify concurrent withdrawal during a send on signed devices. The earlier two-account Preview experiment did not validate this implementation or third-account isolation.

### CloudKit setup and signed checks

Prepare and verify these fields separately in the Preview and release containers. The app uses the existing `JournalCloudContainer` setting. Preview uses `iCloud.app.luis.GameJournal.preview` and the release uses `iCloud.app.luis.GameJournal`. Each needs its own schema, including the applicable Development or Production environment.

| Database | Record type | Fields and access |
| --- | --- | --- |
| Private, default zone | `LedgerInboxKey` | `material` as encrypted bytes. Keep this record unshared. |
| Private, session sharing zone | `LedgerInboxDispatch` | `shareName` as a string. No parent or share. |
| Public | `Users` | `ledgerInboxKeyV1` as bytes. Authenticated read by user ID, only that user may write their key. |
| Public | `LedgerInboxEnvelope` | `bucket` as a queryable string and `sealedURL` as bytes. Allow authenticated read and create, creator-only update and delete. Decline receipts use the same type with both fields absent. |
| Public | `LedgerConnectionSignal` | `sealedIntent` as bytes. Authenticated read and create, creator-only update and delete. No query index needed. |
| Private, session sharing zone | `LedgerConnectionSignal` | `sealedIntent` as bytes on one unshared revision record. No parent or share. |

Signed verification remains separate from Simulator tests. Use synthetic data with owner A, recipient B and uninvited account C. Record the app build, container, environment and result of each check.

1. Start with no notification permission and journal sync off. Open Ledger online as B. As A, select B’s connection and create an invitation. On another session, include B with several guests. Cancel link delivery. Launch or foreground B. Check both pending rows and the unread badge. Repeat refresh, launch and reconnection without duplicates or a permission prompt.
2. Verify C sees neither item. Check that a copied encrypted envelope, a forwarded share link and a switch to C during review cannot grant access. Check the public fields above and confirm the dispatch, private key, roster and journal are inaccessible to C.
3. Review one invitation on B, defer it and relaunch. Check the read state. Accept it, verify the exact read-only recap and unchanged statistics, then reopen from Inbox. Repeat with a second device on B. Open the same link from Messages and confirm just one accepted recap.
4. Revoke another pending invitation during review. Remove an accepted share while B is disconnected. Reconnect B and check that the row, badge, detail and photo cache update. Leave A offline after creation, then verify retry and cleanup after A reconnects.
5. Check an older Apple-managed invitation and an account without a registered key using a manual link. Repeat discovery in the other container. Confirm no keys, invitations, badges or accepted recaps cross between Preview and release builds.

## Signed-build verification

Use synthetic games, names, scores, notes, and photos. Record the build, CloudKit environment, iOS versions, and results. Use the matching app and container for all participants. To prepare a distributed build, create `LedgerSharedRecap.recap`, `LedgerSharedRecapSource.source` and `LedgerSharedParticipation.choice` as bytes, the fieldless `LedgerSharingConnection` record type and `LedgerSharedPhoto.image` as an asset in Development using a signed synthetic-data run, and deploy those types to the matching Production container. An install-and-reopen check needs a distributed build and its matching CloudKit environment.

1. On account A, save a session with a date, multiple players, scores, a blank score, and winner flags. Add private notes, a photo, and a score breakdown. Open **Invite to session**, compare the preview to the saved display, then send an invitation to account B through an available Apple channel. Confirm **Current invitations** shows **Pending** for B.
2. On B, record the existing History and Me stats. Check that the delivery preview and the compact invitation dialog on iPhone and iPad use generic text. Tap **Not now** and verify that neither list changes. Reopen the original invitation, accept, and verify that the read-only recap opens directly. Repeat with Ledger already running and from a cold launch.
3. With B signed in, verify the read-only detail matches A's preview. For a recent game, check its date order and VoiceOver badge in both Recent sessions and Me → See all sessions. Turn on **Shared sessions**, check the match count, then clear it. Verify B's journal, players, activity, outcomes and highlights stay the same. With a signed test client using B's shared CloudKit database, attempt to modify the recap root and verify the server rejects the write. Inspect the raw shared hierarchy as B and confirm the root's field and JSON keys match the allowlist above. In particular, verify the owner-only source record and private journal data are inaccessible.
4. Forward the original invitation to a third, uninvited Apple Account C. Verify that account cannot accept the share or access the recap. For the installation case, send a fresh invitation to an invited account on a device without Ledger. Install the distributed build, reopen that invitation from its delivery channel, and verify that acceptance opens the recap.
5. As A, save visible edits to the game, date, score, and winner flags. As B, verify the updated recap and the new ordering in both lists after opening the app. Then rename A’s profile without editing the session and verify that B sees the new name with the same scores, results and date. Choose **Remove from my view**, relaunch, and confirm the row stays hidden in both lists and the filtered results. Reopen and accept the eligible invitation to restore it.
6. Open the shared detail as B. As A, tap B in **Current invitations** and choose **Remove access**. Check that the open detail closes and both lists and the shared filter lose the row after foregrounding B's app. Repeat with B disconnected during revocation and verify the same result when B reconnects. Reopening the old invitation should show an unavailable status.
7. Send a fresh invitation from A to B with a proposed player, using two same-name rows with different scores. On B, verify the row, decline and reopen. Check that stats change only after confirmation. Reaccept on B and on a second device using B's account. Expect one play. Check that a viewer added later cannot claim B's row and that A cannot see B's decision.
8. Correct the score, change the winner from B to another player, then clear all winners. Verify B sees a win, loss and undecided result in sequence. Check weekly and game totals, filter results and unchanged companion stats. Reorder the rows, then remove B's row and verify the contribution disappears.
9. Repeat with B's own matching entry. Try both choices in the duplicate prompt. Verify the original remains after stopping, removing, accepting again and revoking. Repeat with two view-only recipients and verify neither receives a participation prompt.

## Player request checks with signed accounts

1. Have two viewers accept the same private recap. Include two players with the same name. Send one request, reopen it on a second guest device and verify one unread host item. Withdraw it during review and verify a stale approval fails after refresh.
2. Decline another request. Confirm continued access, private links and unchanged stats. Request the same remaining row from both viewers and approve concurrently from two host devices. Verify a single assignment, **You** on the intended account only, and no credit until the guest explicitly chooses to count.
3. Repeat with individually addressed group invitations, then with one original Apple-managed viewer and one individually addressed viewer of the same session. Try a host suggestion for an already approved row. Check that revocation, removal and replacing a player invalidate pending requests, while score corrections and reordering retain the correct entry. Check that neither account gains a saved connection or future access.
4. Check simultaneous withdrawal and approval around the final request read. After refresh both accounts should agree on the outcome. Inspect only synthetic records and verify that the shared roots contain no journal IDs or stats choices and that the public envelopes contain no plaintext session or player details.

## Two-account player link checks

1. On A, invite B to a game with two same-name co-players and a separate suggested row for B. On B, link one co-player to the second of two same-name saved players. Start creating the other and cancel. Check the Players list, then confirm creation and leave a fourth player unlinked. Verify A sees no private changes.
2. Verify B gets no credit until confirming participation. Check the logged and shared split, reaccept the same invitation twice, then enable private sync on a second B device. Verify one contribution for each linked player and one copy of each newly saved player. Relink and unlink on either device and check both after sync.
3. Reorder and rescore on A, then remove one linked row. Verify B retains credit only for the remaining link. Test removal on B, reacceptance and renewed participation, then revoke from A. Verify B’s independent logs and saved players survive, including any same-day match reviewed separately.

## Automatic sharing checks with signed accounts

1. Use synthetic games with notifications denied and journal sync off. Connect owner A and guest B. Dismiss the quiet suggestion and check a second A device. Send an offer manually, refresh B twice, decline and confirm neither device enables delivery. Repeat with cancellation while B is reviewing, then accept a fresh offer.
2. Log one game with B skipped, one with sharing off and one with sharing on while B is closed. Include private notes and a photo. Interrupt the response and retry. Verify one new read-only recap on B, no per-game acceptance, no notes or images and no stats change until B confirms the row.
3. Check unrelated account C before inviting it. Try the restricted offer URL and direct reads of B’s feed, child and private source as C. Verify denial. Establish a separate connection with C, accept separately, and test games for B only, C only and both. Inspect each shared hierarchy for the expected audience and payload.
4. Correct the score and reorder entries. Confirm one updated play after participation. Remove B’s access to that game while B is offline, then reconnect and check that B’s open view and stats update while C retains access. Retry from a stale A device. The withdrawn game must stay withdrawn.
5. Stop future sharing on each side in separate runs, disconnect and revoke the original connection. Verify past recaps survive, new games stay private, an older device cannot restore consent, and one-off invitations still work. Check simultaneous cancellation, acceptance, opt-out and Save from separate devices, and switch accounts during each operation.

## Two-account connection checks

1. With notifications denied and journal sync off, invite B to a specific player. Before acceptance, check that A cannot ask to connect. After acceptance, confirm A sees one unbadged suggestion and B has no request. Repeat with the same player and accounts. Dismiss the suggestion, refresh, relaunch and check another device on A. Verify manual initiation from **Me → Settings → Sharing connections** still works. Cancel it. With another eligible pair, ask from Inbox. Confirm the same Pending state in Inbox, the saved session and Sharing connections. Check that a second viewer sees no request and the saved player ID stays private.
2. Leave B offline during delivery. Reconnect with an unrelated unread invitation and check for one request above it, Inbox badge 2 and no Me badge. Decline inline. Refresh both accounts and a second device on B. Check that A’s pending state clears and B keeps the invitation, badge 1, recap and stats. Check the encrypted reply. Interrupt delivery and verify that any queued receipt has no application fields and is cleaned up after B sees the offer removed. Repeat with a new request and Connect inline. Test a response from the recap and from Sharing connections. Start a request in the session and cancel in **Sharing connections**, then reverse the entry points. Try withdrawing while B is viewing a request. Verify a stale action cannot affect a replacement offer.
3. With two same-name players and Contacts disabled, check recent results and search on both of A's synced devices. Only the confirmed row should have the link and spoken value. Verify that saving a new session and canceling invitation review produce no invitation. Reopen **Invite to session**. Select the connected player and verify the suggested row and score, even when the namesake appears first.
4. Create the private invitation and send the link. Verify only B can accept. On B, check **Did you play as [player]?** appears on first open and stats are unchanged. Tap **Count in my stats** and verify **You** appears on that row and one play counts.
5. On another session, select the connected player and switch to **View only**. Go back from review and verify the choice persists. Create and send the invitation. Check that B receives a read-only recap without a participation prompt or a change in stats.
6. Repeat with a group and two individually addressed guests. Check each suggestion against its accepted invite, change one assignment and verify that the other request stays intact. Check that a view-only guest is ineligible.
7. Disconnect as B, including after hiding the recap. Refresh both of A's devices. Check that the badge disappears and existing shares remain available. Repeat with A disconnecting, revoking the source invitation, replacing the player, and switching iCloud accounts while a request is open.

## Guest connection checks

1. With push and private journal sync off, have A send B a private recap with two same-name players. Give C view-only access. Verify only B can confirm the proposed row. Check that B can ask only after confirming the match and that C never sees the option.
2. Confirm B’s match, record both journals’ counts, then dismiss the review sheet. Confirm A sees nothing. Send a request, withdraw on B and verify A cannot act from a stale card. Repeat and decline on A. Refresh both accounts, including another device on each account.
3. Cross a request from A on a second session with one from B. Check there is no saved connection until an explicit reply. Verify one player badge after approval and no new invitations. Repeat with B asking first and A approving directly in Inbox. Check counts and recap access again.
4. Disconnect on each side in separate runs. Reassign the guest, remove the saved player, revoke the recap and switch accounts during review. Check for stale actions in Inbox, Me and the session after refresh. Repeat for an individually addressed group.

## Signed mixed and compatibility checks

1. On A, open a session with a verified player B and an unconnected player C. Confirm neither is selected. Select both, check B’s exact suggestion, enter C’s email, switch B to **View only** and back, then review. Cancel and verify no new share exists. Reopen, review and create both. Copy each private link separately and verify that B and C cannot accept each other’s links.
2. Accept both. Check the questions and independent participation decisions. Ask to connect with C while C is still deciding whether to count the play. Confirm that only C sees the request. Add viewer D later and confirm B and C retain their original URLs, acceptance, suggestions, stats choices and connections. D should receive no question.
3. Disconnect B. Ensure the original recap and participation remain. Create a single invitation in another session by selecting B’s row and typing the address. After acceptance ask again and verify the connection returns only after B agrees.
4. Start with an Apple-managed invitation from an older build with photos on and a confirmed participation. Upgrade A, add a new recipient from the same sheet and leave photos off. Verify the old link, **Manage access**, original gallery and participation still work and the new guest sees no photos. Revoke only the new guest and repeat in the opposite order. Repeat the add-later check with an existing addressed group.

## Signed group invitation checks

Use one host A, separate Apple Accounts B and C, and a viewer D. Use synthetic sessions, two players with the same display name and different scores, a player without a score, and a private note. These steps require a signed build and real CloudKit access.

1. Give B and C the two same-name rows and leave D as a viewer. Verify each assigned row is locked for other guests. Create the invitations and send each guest their own link. Try forwarding B’s link to C before B accepts. C must not get B’s recap or suggestion.
2. Check **Pending** on A before and after sending or copying links. Accept as C, D, then B. On A, reopen **Invite to session**, tap Refresh and pull down between acceptances. Verify that only the matching badge changes to **Accepted**, including for viewer D. Compare visible rows and inspect each shared root. Expect only the intended suggestion, no roster or host-only fields and no suggestion for D. Verify no stats change until confirmation. Decline on C, review again, then count the play on both B and C. Check that these choices leave A’s badges unchanged. Reopen C’s invitation and accept on C’s second device. Expect one play per account.
3. As A, edit a score, toggle the winner and reorder the rows. Check the same assignments and updated outcomes on B and C. Reassign C to the blank-score row, cancel once, then confirm. Verify C alone stops counting until reconfirmation. Verify B’s choice is unchanged and D has no prompt. Add a new viewer and verify no suggestion.
4. Remove C’s access while C is offline. On reconnect verify the recap, photo cache and contribution disappear for C alone. Retry C’s old link and verify it fails. Verify an independently logged match on C survives. Reinvite C as a viewer and ensure no old confirmation returns. Finally delete the source session and verify all remaining guests lose access.

## Two-account gallery checks

Use synthetic content in the matching CloudKit environment. Record results separately from unsigned Simulator tests.

1. With private sync off, invite B to a photo-free session, then to a session with one photo. Leave the switch off. Check that B sees the recap alone and cannot fetch any photo children. Check a share created before gallery support as well.
2. As A, add two more photos and choose the last as the main image. From **Photo sharing**, enable all three. Without another invitation, verify B can page through them in saved order. Inspect B’s shared database for just the recap, share and expected image children. Confirm no private notes, source stamp, contact details, original metadata or unrelated records are accessible.
3. Disconnect B during a partial download. Confirm the recap remains readable, downloaded photos open, and missing items retry on reconnect. On A, cancel an editor addition, then save another after checking the warning. Verify only the saved addition appears. Change the cover and check the order again.
4. Keep an image open on B while removing it on A. After refresh, check the viewer closes, the cached image disappears and the old child record is inaccessible. Disable the gallery and repeat for all remaining images. Check that the recap still opens. Re-enable without reinviting B.
5. Revoke B while B is offline. On reconnect verify the detail and any open browser close, the session and cached photos disappear, and old child records cannot be fetched. Repeat with a new invitation starting with photos off, then with photos on at invitation time.
