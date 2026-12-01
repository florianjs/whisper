# Whisper — threat model

Status: 2026-09-30, Android build. What Whisper protects, against whom, and where it stops.

## Goals

1. **Content confidentiality** — only the intended people read messages, photos, group and channel posts.
2. **Anonymity** — no phone number, e-mail or real name; nothing links an account to a person.
3. **Metadata minimisation** — relays learn as little as possible about who talks to whom, when.
4. **Censorship resistance** — messages get through where relays, Tor, or both are blocked.
5. **Device seizure** — a phone taken, unlocked or not, reveals as little as possible, and can be wiped fast.

## Assets

| Asset | Where | Protection |
|---|---|---|
| Identity key (secp256k1) | Android Keystore (AES-GCM wrapped), optionally sealed under Argon2id(PIN) | Never leaves the phone; recovery phrase **never stored**, shown once at creation |
| Messages, contacts, groups, channels | SQLCipher DB, raw 256-bit key in Keystore | Crypto-shredded by deleting the key |
| Channel keys | Derived from the identity key (HMAC) | Recovered with the identity; nothing extra to store |
| Network history (Tor guards, bridge in use) | App-private files | Erased on panic |
| History backups (optional) | File the user saves anywhere | AES-256-GCM, key derived from the identity: useless without the recovery phrase; neutral file name |

## Adversaries and what they get

### Relay operators (Nostr relays)
- **See:** gift wraps (kind 1059) addressed to a pubkey, signed by throwaway keys, timestamps jittered
  up to 2 days; our inbox-relay list (kind 10050); channel events (encrypted); a Tor exit IP.
- **Don't see:** content, sender, group membership (a group message is N separate gift wraps),
  channel names or posts (AES-GCM with a key only invitees hold), which post a reaction targets.
- **Linkability:** the inbox subscription reveals the recipient pubkey (inherent to Nostr). Channel
  subscriptions use a **separate connection and Tor circuit**, so a relay can't tie "pubkey X"
  to "follows channel Y" by connection. Timing correlation between the two remains possible.
- **Sender:** gift wraps for other people, and the lookups of their relay lists, go through a
  third set of connections (the outbox): no account, no subscription, its own Tor circuits. It
  never answers a NIP-42 challenge, so no relay obtains a signed "X published this". On the
  inbox connections the app only authenticates to a relay that refuses to serve gift wraps
  otherwise. Each wrap goes to three of the recipient's relays. Our own copy of a message is
  sent on the inbox connections after a random delay (5 to 60 s).
  **Left:** a relay holding both inboxes sees a wrap for A and one for B arrive within that
  delay; a group message is a burst of wraps on one outbox connection, so its size and
  recipients can be guessed.
- **Anyone, not only the relay:** the default relays hand gift wraps to whoever asks for a
  pubkey's, without authentication (that is what lets a locked app watch its inbox with no
  key). Somebody who knows a pubkey learns when it receives something and how big, and can
  correlate two inboxes. Relays that only serve gift wraps to their authenticated recipient
  close this; the app works with them, they are not the default.
- **A relay answering a lookup with a list it made up** (to reroute messages to relays of its
  choice) is ignored: only a list signed by the contact counts, capped at 10 relays.
- **Can:** drop or delay messages (mitigated by several relays incl. 2 onion services, and by spare relays
  that replace a relay dead for 6 h — only on the default list; the new list is republished as
  kind 10050 and senders re-look it up when delivery fails), refuse
  service, keep copies (a panic sends a NIP-62 "vanish" request; compliance is up to the relay).

### Network observer (ISP, state, Wi-Fi owner)
- Tor on by default, fail-closed: no connection leaves the phone directly while Tor is starting.
- **Plain Tor:** sees Tor use, not Whisper use or destinations.
- **Disguised (obfs4 / Snowflake):** sees random-looking TCP to a bridge, or a CDN + WebRTC —
  verified on device: no Tor relay or Nostr relay IP appears.
- **Ladder:** escalates automatically; with "Disguise my connection" plain Tor is never attempted.

### Contacts and strangers
- Strangers land in **Requests**: no profile photo, no read of our card until accepted; can be blocked.
- Group / channel invites from non-accepted people are held or dropped.
- Profile photos and chat images are re-encoded, EXIF/GPS stripped, size-capped. The photo
  picker's own copy (original metadata included) is deleted from the app's temp directory as
  soon as it is read, at launch, and by the panic wipe.
- Received images must be JPEGs whose real dimensions match what was announced; anything else
  is dropped before it reaches the platform's image decoders. Chunks from people not yet
  accepted share a small quota: they can't push a contact's photo out.
- Nicknames: shown only for accepted contacts, stripped of invisible and text-direction
  characters, capped at 32 characters; a local name I give a contact wins; the chat header always
  shows the key-derived username next to any other name, which exposes a mere copy of a name.
  The username is a short fingerprint (about 25 bits): a key giving the same one can be
  generated in minutes, so it doesn't prove who a contact is.
- Safety numbers (60 digits) let two people verify keys out of band: the only proof.

### Someone holding the phone
- **Locked app:** PIN (Argon2id, lockout) or biometrics; identity and DB key sealed while locked.
  Auto-lock fires when its delay runs out, in the background too: keys don't stay in memory
  until the app is shown again. An unlock costs two key derivations whether or not a duress
  PIN exists.
- **PIN against extraction:** the lockout only holds in the app. Once the sealed keys are
  copied off a rooted or forensically unlocked phone, a 6-digit PIN is a million Argon2id
  guesses: hours. A longer PIN (up to 12 digits) is the defence; binding the key to the
  Keystore and a passphrase option are planned.
- **Duress PIN:** looks like a normal unlock, silently erases everything.
- **Panic button** (hold 1.5 s): DB key → vanish request (≤ 3 s) → identity → DB file → clipboard →
  Tor/PT files → preferences. Each step independent; key first so an interrupted wipe still leaves
  unreadable data.
- **Screen:** FLAG_SECURE (no screenshots, blank in app switcher), history blur, masked input.
- **Spyware / screen readers:** in-app keyboard (no IME ever attached), accessibility services listed
  and content hidden from them on demand, sensitive clipboard auto-cleared.

### Update channel (GitHub Releases)
- **Sees:** a Tor exit asking for the latest Whisper release, about once a day at a random time
  (opt-out), then downloading one APK.
- **Can't push a fake update:** the APK must match `SHA256SUMS.txt`, be signed with the pinned
  release certificate (checked by the app, then by Android itself), and carry a higher version
  (no downgrade to a vulnerable build). The signing key never leaves the maintainer's machine.
- **Can:** withhold updates. A compromised GitHub account alone can't sign an Android update.
- **iPhone:** the IPA is unsigned (SideStore signs it with the user's Apple ID) and its
  checksum is published in the same place. A compromised GitHub account can publish a
  malicious IPA. Signing the checksums with a key kept off GitHub is planned.

## Out of scope / known limits

- **No forward secrecy, no deniability.** NIP-44 derives one long-term key per pair of
  identities. An identity key obtained later (recovery phrase, seized phone) opens every gift
  wrap ever sent to it that someone kept, relays first. Seals are signed: a recipient can prove
  authorship to a third party.
- **Compromised OS or root malware** can read the screen and memory. Paranoia mode reduces, not removes, exposure.
- **Global passive adversary** correlating Tor traffic timing.
- **Group admin trust:** the admin decides membership; a malicious member can leak content.
- **Channel invites carry the read key:** anyone holding one can read and forward. No revocation yet (key rotation planned).
  "From when they follow" is not enforced by crypto: the app hides earlier posts and the admin stops
  re-sending them, but the key opens any a relay still holds. Full history: the admin's phone
  re-publishes its signed posts and edits daily (same ids), relays see the same ciphertext again.
- **Reaction counts** can be inflated by one person with several identities.
- **Relays deleting data** after a vanish request is voluntary.
- **Background delivery** without Google: a foreground service keeps the process, Tor and the
  relay connections alive (permanent low-priority notification). "New message" notifications
  carry a count only — never a name or text. A locked app can't decrypt: it keeps only its
  public key (memory, never disk) and an anonymous subscription for gift wraps addressed to it,
  enough to say "New message" with no count. The relays, which see that key on every gift wrap
  anyway, learn that the client is online while locked.
- **Distribution:** the APK itself may be blocked; F-Droid / direct download / checksum publication planned.
- **Licence:** obfs4 (Lyrebird) is GPL-3; distribution requires a GPL-compatible app licence.

## Verified on device (emulator)

Encrypted DB unreadable without key · panic erases and stays logged out · FLAG_SECURE · paranoia
keyboard never shows the IME · Tor: no direct TCP to relays · obfs4 and Snowflake: only bridge / CDN
visible · onion relays reachable · channel traffic on its own connections · message received and
notified with the activity destroyed · auto-lock and FLAG_SECURE hold when a new activity attaches
to the long-lived engine.

Not yet verified on a real device: biometrics, camera QR scan, Keystore failure path.
