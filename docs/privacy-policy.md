# Tabletop Ledger Privacy Policy

Tabletop Ledger stores game titles, selected expansions, session dates, player names, scores, ratings, notes and photos in your journal on your device. You can log sessions without signing in to Tabletop Ledger. Your iOS backup settings control whether the journal is included in device backups. The app does not send journal content to its analytics provider.

Recent game suggestions come from your journal on this device. When you pause while typing a game name, Ledger trims the search text. If at least two characters remain, Ledger sends that text to [The Board Game Database](https://theboardgamedb.com/) for suggestions. The service can see your IP address. Selecting a catalog game saves its ID and publication year, when available, with the title in your journal. You can always save a typed title offline.

When you select a catalog game or a linked recent game, Ledger uses its catalog ID to request expansion choices from the same service. Opening **Expansions played** for a previously linked game can also trigger this request. Ledger saves the names and available IDs of the expansions you select with the session. You can add expansions by name for any game. Ledger never sends manually entered expansion names to the catalog. If you enable iCloud Sync, your choices sync with the rest of the session.

You can attach a photo you select from the system photo picker or grant camera permission to take one. You can remove an attached photo by editing the session. If you share a recap, you choose where to send it and whether it includes the photo.

Private session invitations use the Apple Account signed in to iCloud. After accepting, people you invite can see the game title, session date, displayed names, final scores, category names and scores, and winner flags shown in your preview. Invitations that previously showed only totals keep showing only totals when refreshed. Notes, ratings, expansions and saved player records stay private. Photos are excluded by default. If you enable **Include all photos**, everyone who accepts can view the full gallery for that session, including photos you save later. Choosing a main image does not limit what you share.

When you use Ledger with iCloud, Inbox works even with journal sync off. Ledger stores a private decryption key in your private iCloud database and a public encryption key on your CloudKit user record. When you create a private invitation, the recipient may see it in Inbox before you send a message. Their device can show your name from iCloud and the invitation time before acceptance.

To deliver an invitation, Ledger puts an encrypted link and a routing number that multiple accounts can share in the app’s public CloudKit database. Other authenticated users can read those fields and CloudKit metadata such as the sender’s app-specific user identifier and the creation time. The link is encrypted for the invited account. The sender’s app removes the encrypted link when it detects acceptance or withdrawal. Ledger stores read status on the recipient’s device. Inbox does not request notification permission.

You can remove individual photos from the session, stop sharing the gallery under **Photo sharing**, or open **Invite to session** and tap a current recipient to remove access. Earlier Apple-managed invitations retain separate **Manage access** and photo controls. When the change syncs, Ledger clears affected photos from the viewer’s in-memory cache. A disconnected device may still display previously downloaded photos until it reconnects. Screenshots and copies kept outside Ledger cannot be recalled.

When you create invitations, Ledger uses your selected sharing connections or sends the Apple Account email addresses you enter to iCloud to identify the invited accounts. Ledger stores the recipient list and assignments in your private iCloud database. Each guest gets a separate invitation and can see only their own suggestion. Changing a suggestion requires that guest to confirm again before the play counts.

If you suggest a player when inviting someone, the recap can include the suggested row and an identifier specific to that invitation. Accepting alone leaves the recipient’s stats unchanged. If you receive a suggestion, you can confirm or decline. Ledger stores your decision and identifiers for any matching entries you reviewed in your private iCloud database, even when journal sync is off. The sender cannot see your choice. Ledger does not match players by contact or name.

If you ask the host to match you to a player, Ledger sends encrypted references to the session and row through Inbox. The host can see your iCloud display name when available and the row you selected. The public CloudKit database stores a routing number, sender metadata and copies encrypted for the host and your own devices. Your app clears the encrypted request when you withdraw or when it receives the host’s answer. If you lose access first, the encrypted request may remain. The recap includes available rows and responses under invitation-specific identifiers. Approval applies only to that session. Your choice about counting the play stays private.

Each player row has an identifier specific to the share. You can privately link a row to a player in your journal. Ledger saves the link on your device and syncs it with your saved players if you turn on iCloud Sync. The owner and other recipients cannot see your links. Removing a link leaves the saved player in your journal.

Sharing connections are optional. After you accept an invitation, the sender can ask to remember you as a particular player. Only you can accept that separate private iCloud invitation. Once you confirm your suggested player, you can also ask the sender to remember you. Only the sender can approve that request. The other person may see your name from iCloud. The player’s saved ID stays in the sender’s private iCloud data. Ledger remembers dismissed and completed suggestions using an opaque identifier on your device and in your private iCloud data. Ledger does not use address book identifiers, names or phone numbers to discover connections or check who installed the app.

To deliver a guest’s request or a reply declining a sender’s request, Ledger stores encrypted request identifiers in the app’s public CloudKit database. Other authenticated users can read the encrypted data and CloudKit metadata such as the guest’s app-specific user identifier and timestamps. This record can remain after a request ends. It contains no session details or participation choice. Withdrawing a request or disconnecting as a guest clears the active request identifier. The sender’s reply to a guest request adds an opaque confirmation code to the shared recap. Declining a request clears the pending action on refresh.

If you decline a sender’s request, Ledger saves that choice in your private iCloud database. If delivery of the encrypted reply is interrupted, the replying device can send a receipt with a random-looking identifier in the app’s public CloudKit database. Other authenticated users may see the identifier and CloudKit metadata such as your app-specific user identifier and the creation time. The receipt contains no names, session details or invitation link. Your device retries delivery and removes the receipt when it sees that the request is gone. The sender gets no separate notification.

Picking a connected player never sends an invitation. You choose whether to create one for each session. Either person can disconnect in **Me → Settings → Sharing connections** without changing stats or existing session access. To revoke access, open **Invite to session** on the saved session.

Usage analytics and diagnostics are optional and off by default. If you agree to share them, we use PostHog to measure app launches, screen visits and feature use, and diagnose errors and crashes.

If you opt in, we also record whether iCloud Sync is turned on and whether you’ve ever changed your display name on this device. Ledger remembers a successful change locally, even if you change the name back to “Me” or analytics is off. When you opt in later, Ledger sends the current setting and this history flag. If an older installation can’t tell whether you changed your name, it reports “unknown.” We never send your display name, Apple Account or iCloud identifiers to PostHog.

If you opt in, each new save tells us whether you used Play Again or a scoring breakdown, how you entered the game name and whether you linked it to a catalog. For typed names, we record whether suggestions appeared, the search found no games, the service was unavailable or rate limited, or the search never started or finished. We also record the catalog provider and whether results came from the app’s cache.

We also count draft starts, the stage where you discard a draft, catalog search outcomes when you save or discard, how you add expansions, types of filters applied and responses to feature prompts. For sharing, we count invitation creation, completed share actions, acceptance attempts and broad failure categories, received recap views, changes to whether a recap counts in stats and actions on sharing and player requests. We may record which part of the app you used. We don’t send the destination, recipient, invitation link, session ID or shared content to PostHog. PostHog may associate actions using an anonymous installation identifier. Diagnostics can include app and OS versions, stack traces, and limited operational logs. PostHog receives no search text, game titles, expansion names or IDs, catalog identifiers, suggestion names, player names, contacts, scores, ratings, notes or photos. We disable geographic enrichment; PostHog can see the connection's IP address in transit and is configured to discard it. We do not use this data to follow you across other companies' apps or sites.

You can stop future collection by opening **Me → Settings → Privacy** and turning off **Share usage analytics**. This does not remove events already sent. Contact [hello@luis.app](mailto:hello@luis.app) with privacy questions.


### Optional masked session replay

Session replay is not enabled in shipping builds at present. If it becomes
available, the analytics opt-in will disclose replay and require explicit
permission. An earlier analytics opt-in does not grant replay. PostHog would receive masked screen recordings
and interaction coordinates to help diagnose usability issues. Text, images,
system pickers and network telemetry are excluded. You can stop future sharing
by turning off Share usage analytics in Settings → Privacy. Turning it off does not delete recordings
already received.
