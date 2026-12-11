# iKova — Private Direct-to-Device Messaging

Architecture and implementation guide. Firebase is **only** an identity +
connection coordinator. All messages and media travel device-to-device over
WebRTC DataChannels, encrypted at the application layer with the Signal
Protocol (X3DH + Double Ratchet via `libsignal`).

---

## 1. Architecture

```
┌────────────────────────────┐         ┌────────────────────────────┐
│         Device A           │         │         Device B           │
│                            │         │                            │
│  UI (Flutter)              │         │  UI (Flutter)              │
│    │                       │         │    │                       │
│  ChatController            │         │  ChatController            │
│    │                       │         │    │                       │
│  ┌─▼───────────────────┐   │         │  ┌─▼───────────────────┐   │
│  │ SignalCryptoService │   │         │  │ SignalCryptoService │   │
│  │ (X3DH + Double      │   │         │  │ (X3DH + Double      │   │
│  │  Ratchet, libsignal)│   │         │  │  Ratchet, libsignal)│   │
│  └─┬───────────────────┘   │         │  └─┬───────────────────┘   │
│    │ ciphertext bytes      │         │    │ ciphertext bytes      │
│  ┌─▼───────────────────┐   │         │  ┌─▼───────────────────┐   │
│  │ WebRTC DataChannel  │◄──P2P──────►│  │ WebRTC DataChannel  │   │
│  │ (ordered, reliable) │  DTLS-SRTP │  │ (ordered, reliable) │   │
│  └─┬───────────────────┘  direct or │  └─┬───────────────────┘   │
│    │                      TURN relay│    │                      │
│  ┌─▼───────────────────┐   │         │  ┌─▼───────────────────┐   │
│  │ ChatRepository      │   │         │  │ ChatRepository      │   │
│  │ (SQLite + files)    │   │         │  │ (SQLite + files)    │   │
│  └─────────────────────┘   │         │  └─────────────────────┘   │
└───────┬────────────────────┘         └───────┬────────────────────┘
        │                                      │
        │  ONLY these calls leave the device:  │
        ▼                                      ▼
┌───────────────────────────────────────────────────────────────┐
│  Firebase (connection coordinator — stores NO content)        │
│                                                               │
│  • Firebase Auth        → user identity (uid)                 │
│  • users/{uid}/keys     → PUBLIC key material only            │
│    (identity pubkey, signed prekey, one-time prekeys,         │
│     safety-number fingerprint) — needed for X3DH              │
│  • signals/{sessionId}  → ephemeral SDP offer/answer + ICE    │
│    candidates. Deleted on connect or after TTL (~60 s).       │
│  • presence/{uid}       → online/offline + lastSeen           │
│                                                               │
│  NEVER: messages, media, private keys, chat history.          │
└───────────────────────────────────────────────────────────────┘
```

### Trust boundaries

| Component | Sees plaintext? | Sees ciphertext? | Notes |
|---|---|---|---|
| Firebase Auth | identity only | — | uid, provider data |
| Firestore `keys` | public keys only | — | X3DH *requires* public prekeys; they are not secret |
| Firestore `signals` | SDP/ICE blobs | — | SDP contains no message content |
| STUN server | IP addresses | — | unavoidable for NAT traversal |
| TURN relay (fallback) | ciphertext bytes | DTLS-encrypted transport + app-layer Signal ciphertext | **double-encrypted**; relay cannot read content |
| Both devices | plaintext | — | decrypt locally, store locally |

### Why app-layer E2EE on top of WebRTC

WebRTC already encrypts the transport with DTLS-SRTP. That protects against
passive network observers, but a TURN relay terminates DTLS and forwards
SRTP — the relay operator *could* see the inner payloads. Our Signal-layer
ciphertext means the relay only ever forwards opaque bytes. It also gives us
perfect forward secrecy and post-compromise security per message, which
transport encryption alone does not.

---

## 2. Data flow

### 2.1 Registration / key upload (once per device)

```
Device                          Firestore
  │  generate IdentityKeyPair (Ed25519/X25519)
  │  private key ──► Android Keystore (flutter_secure_storage)
  │  generate signed prekey + N one-time prekeys
  │
  ├── write users/{uid}/keys/{deviceId}
  │     { identityPub, signedPreKey{...}, preKeys[], regId,
  │       safetyFingerprint }                (PUBLIC material only)
  │
  └── private keys NEVER leave the device
```

### 2.2 Call setup (signaling)

```
Caller A                          Firestore                    Callee B
   │  create signals/{callId} = {caller: uidA, callee: uidB,
   │                            state: 'ringing', createdAt}
   │──────────────────────────►│                               │
   │                            │  (B listens on signals
   │                            │   where callee==uidB)
   │                            │◄──────────────────────────────┤
   │  createOffer()             │                               │ createAnswer()
   │  gather ICE candidates     │                               │ gather ICE
   ├─ offer + candidates ──────►│── signals/{callId}.offer ────►│
   │                            │                               │
   │◄── answer + candidates ────│◄── signals/{callId}.answer ───┤
   │                            │                               │
   │  setRemoteDescription, addIceCandidate ... connectionState → connected
   │
   │  on connected: DELETE signals/{callId}
   │  on timeout (~60 s):  DELETE signals/{callId}
```

SDP offer/answer and ICE candidates are exchanged through a single ephemeral
document per session. Nothing else is ever written there.

### 2.3 First message (X3DH session bootstrap)

```
A wants to send to B:
  1. A fetches B's PUBLIC prekey bundle from users/{uidB}/keys (cached)
  2. SessionBuilder.processPreKeyBundle(addrB, bundle)
     → performs X3DH, establishes Double Ratchet session
  3. cipher.encrypt(addrB, plaintext) → SignalMessage ciphertext
  4. ciphertext goes through the DataChannel as a wire envelope
  5. B receives → SessionCipher.decrypt(addrA, ciphertext)
     → plaintext → ChatRepository.insert → UI updates
```

The prekey bundle is public key material — safe for Firestore. The X3DH
exchange itself happens inside the encrypted channel; even if the bundle is
observed, only the holder of B's private keys can decrypt.

### 2.4 Steady-state messaging

Every app-level payload is a `WireEnvelope`:

```json
{
  "v": 1,
  "type": "text|media-meta|receipt|typing|key-exchange",
  "msgId": "uuid",
  "sentAt": 1733500000000,
  "body": "<base64 Signal ciphertext>",
  "media": { "name": "...", "mime": "...", "size": N, "sha256": "...",
             "chunks": N, "transferId": "uuid" }
}
```

- `text` — body is the ratchet ciphertext of the UTF-8 message.
- `media-meta` — announces a file transfer (name/mime/size/hash). The actual
  bytes follow as `media-chunk` envelopes, each chunk ratchet-encrypted,
  reassembled in order, SHA-256 verified before being written to the media
  store. Chunks are ~16 KiB so each fits comfortably in one SCTP message.
- `receipt` — delivery/read acks (msgId references).
- `typing` — ephemeral, never persisted, never retried.

All envelope *types* are visible to a relay; contents never are.

### 2.5 Offline behaviour (and its honest limits)

There is **no server-side queue**. If B is offline:

- A's message stays `pending` in A's SQLite DB.
- A retries the WebRTC session (new `signals/{callId}` doc) when B's
  `presence` shows online, or on the next app foreground/network change.
- **Limitation:** if B never comes online during A's session, the message
  remains pending on A's device only. It is *not* delivered later
  automatically across app restarts unless A re-opens the chat while B is
  reachable. This is the deliberate privacy trade-off of zero server storage.
- Delivery/read receipts are end-to-end confirmed; "sent" only means
  written to A's local DB.

### 2.6 TURN fallback

ICE gathers host → srflx (STUN) → relay (TURN) candidates in that order.
`iceTransportPolicy: all` lets the browser/stack prefer the cheapest pair.
If only a TURN pair works, media flows A → TURN → B. The TURN server sees
DTLS-SRTP ciphertext *and* our Signal ciphertext inside it. TURN credentials
are short-lived (REST API / time-limited) and stored per-session, never in
Firestore.

TURN is **optional**: run a coturn server (or use a managed one) and put its
URL + credentials in `lib/core/config/turn_config.dart` (or inject via
`--dart-define`). With no TURN configured, P2P still works for most NAT
topologies; symmetric NATs will fail — that failure is surfaced to the UI as
"cannot connect directly", never silently downgraded to cloud storage.

---

## 3. Folder structure

```
lib/
├── main.dart
├── app.dart                          # MaterialApp, theme, routing
├── core/
│   ├── config/
│   │   ├── firebase_options.dart     # generated (flutterfire configure)
│   │   └── turn_config.dart          # STUN/TURN endpoints (no secrets in repo)
│   ├── crypto/
│   │   ├── signal_crypto_service.dart# libsignal wrapper: identity, sessions,
│   │   │                            #   encrypt/decrypt, fingerprint
│   │   ├── key_bundle_codec.dart     # prekey bundle <-> Firestore JSON
│   │   └── secure_key_store.dart     # flutter_secure_storage (Keystore) bridge
│   ├── webrtc/
│   │   ├── signaling_service.dart    # Firestore ephemeral signaling docs
│   │   ├── presence_service.dart     # online status heartbeat
│   │   └── peer_session.dart         # RTCPeerConnection + DataChannel,
│   │                                #   ICE handling, reconnect, state machine
│   ├── storage/
│   │   ├── chat_database.dart        # sqflite schema + DAOs
│   │   ├── media_store.dart          # images/videos/audio/docs dirs
│   │   └── pending_outbox.dart       # offline outgoing queue
│   ├── models/
│   │   ├── wire_envelope.dart        # serialized message envelope
│   │   ├── signal_docs.dart          # Firestore doc models
│   │   └── chat_message.dart         # domain model (extends existing)
│   └── controllers/
│       └── chat_controller.dart      # orchestrates crypto+webrtc+db+ui
├── data/                             # mock data (existing, for previews)
├── screens/                          # existing 9 screens, wired to services
├── theme/                            # existing design system
└── widgets/                          # existing design-system widgets

firebase/
├── firestore.rules                   # strict rules (see §5)
└── firestore.indexes.json

docs/
├── ARCHITECTURE.md                   # this file
└── FIREBASE_SETUP.md                 # console + CLI setup steps
```

---

## 4. Required packages

```yaml
dependencies:
  flutter_webrtc: ^1.6.3        # RTCPeerConnection, DataChannel
  firebase_core: ^3.x           # Firebase bootstrap
  firebase_auth: ^5.x           # identity (anonymous or phone-less acct)
  cloud_firestore: ^5.x         # signaling + public keys + presence ONLY
  libsignal: ^9.0.1             # Signal Protocol: X3DH + Double Ratchet
  sqflite: ^2.x                 # local chat database
  path_provider: ^2.x           # app dirs for media
  path: ^1.x                    # path joins
  flutter_secure_storage: ^9.x  # Keystore/Keychain-backed private keys
  connectivity_plus: ^6.x       # network-change detection
  uuid: ^4.x                    # message/session ids
```

Security notes on the choices:

- **`libsignal`** — official Signal library (Rust core via FRB), not a
  hand-rolled ratchet. Provides X3DH, Double Ratchet, prekeys, safety-number
  fingerprints. In-memory store implementations are provided; we persist
  identity keys in `flutter_secure_storage` and session records in SQLite.
- **`flutter_webrtc`** — the standard Flutter WebRTC plugin (libwebrtc).
- **`sqflite`** — local-only DB; the file lives in the app sandbox and is
  excluded from backups unless explicitly configured.
- **`flutter_secure_storage`** — uses Android Keystore / iOS Keychain;
  private keys are never written to SQLite or Firestore in plaintext.
- **No analytics, no crash-SDK-with-PII, no ads.** `firebase_analytics` and
  `firebase_crashlytics` are deliberately absent.

---

## 5. Firebase configuration

See `docs/FIREBASE_SETUP.md` for the full walkthrough. Summary:

1. Create a Firebase project, add Android (`com.devtrisoft.ikova`) and iOS
   apps, download `google-services.json` / `GoogleService-Info.plist`.
2. Enable **Authentication** — use Anonymous auth (no phone number needed,
   consistent with the Peer-ID UX) or Email/Password. The `uid` becomes the
   device's signaling address.
3. Enable **Cloud Firestore** (production mode).
4. Deploy `firebase/firestore.rules` — the rules enforce:
   - `users/{uid}/keys/**` — world-readable (public keys), writable only by
     the owner uid.
   - `signals/**` — readable/writable only by caller or callee uid;
     docs carry a `createdAt` TTL field deleted client-side; a scheduled
     function (optional) sweeps expired docs.
   - `presence/**` — owner-writable, world-readable status only.
   - **No collection may contain message bodies or media.**
5. STUN: `stun:stun.l.google.com:19302` (or self-hosted). TURN: optional,
   self-hosted coturn recommended — see `lib/core/config/turn_config.dart`.

---

## 6. WebRTC connection implementation

`PeerSession` (`lib/core/webrtc/peer_session.dart`):

- Creates `RTCPeerConnection` with `iceServers` = STUN (+ TURN if configured)
  and `iceTransportPolicy: all`.
- `onIceCandidate` → writes candidates into the session's signal doc.
- DataChannel `chat` created by the caller (`negotiated: false,
  ordered: true`), `reliable: true` — ordered reliable delivery, required for
  correct ratchet sequencing and chunk reassembly.
- Connection state machine:
  `idle → ringing → connecting → connected → reconnecting → closed/failed`
- Reconnect: exponential backoff (1 s → 30 s cap), re-runs signaling with a
  fresh `callId`; the Signal session survives reconnects (ratchet state is
  independent of the transport).
- Network change: `connectivity_plus` listener triggers ICE restart
  (`restartIce()`) rather than full teardown when possible.
- Timeout: 60 s to reach `connected`, else fail and clean up signal docs.

## 7. Direct text messaging

`ChatController.sendText()`:

1. Look up/create Signal session for peer address `(uid, deviceId)`.
2. `SessionCipher.encrypt` → `SignalMessage` bytes.
3. Wrap in `WireEnvelope(type: 'text')`, JSON-encode, UTF-8.
4. `dataChannel.send(UTF8.encode(json))`.
5. Persist locally as `pending` → on DataChannel `bufferedAmount` drain /
   SCTP ack → mark `sent`; on peer `receipt` → `delivered`/`seen`.

Inbound: DataChannel message → parse envelope → if `receipt`/`typing`
handle immediately; else `SessionCipher.decrypt` → insert into SQLite →
notify UI stream.

## 8. Direct media transfer

`MediaTransfer` protocol over the same DataChannel:

1. Sender hashes file (SHA-256), splits into 16 KiB chunks.
2. Sends `media-meta` envelope (name, mime, size, sha256, chunkCount,
   transferId).
3. For each chunk: ratchet-encrypt chunk bytes → `media-chunk` envelope
   `{transferId, index, total, body: b64}`.
4. Receiver buffers per `transferId`, verifies ordering, decrypts each
   chunk, concatenates, verifies SHA-256.
5. Writes to `MediaStore` (`{filesDir}/media/{images|videos|audio|docs}/`),
   inserts message row with local `filePath` + thumb path.
6. Progress = `receivedChunks / total` streamed to UI; retry = re-request
   missing indices via `media-nack` envelope; integrity failure = abort +
   delete partial file.

## 9. E2EE implementation

- **Library:** `libsignal` (official Signal Protocol, Rust core). No custom
  primitives anywhere.
- **Identity:** `IdentityKeyPair.generate()` at first launch; private key in
  `flutter_secure_storage` (Android Keystore-backed). Registration ID
  persisted alongside.
- **Prekeys:** signed prekey + batch of one-time prekeys generated at
  install; public halves uploaded to `users/{uid}/keys/{deviceId}`; private
  halves in the prekey stores. Low-water mark triggers replenishment.
- **Session:** X3DH via `SessionBuilder.processPreKeyBundle` using the
  peer's published bundle → Double Ratchet via `SessionCipher`.
- **Persistence:** session records serialize via `SessionRecord` — stored
  in SQLite (`signal_sessions` table); identity/prekey stores bridged to
  secure storage + SQLite. (Phase 2 hardening: full durable store impls.)
- **Safety numbers:** `fingerprint` from both identity public keys shown in
  the Verify Key UI — users can compare out-of-band.
- **What the server sees:** uids, public keys, SDP/ICE, envelope *types*,
  ciphertext lengths/timing. Never plaintext, never private keys.

## 10. Local database & file storage

SQLite (`chat_database.dart`) — database file in app sandbox:

```sql
conversations(peer_uid, peer_name, last_msg_at, unread, encrypted INTEGER)
messages(id, conv_id, direction, type, body, status,
         sender_msg_id, created_at, media_path, media_meta_json,
         ratchet_header BLOB)          -- serialized SessionRecord per peer
signal_sessions(peer_addr, record BLOB, updated_at)
pending_outbox(id, conv_id, envelope_json, attempts, next_retry_at)
media_transfers(id, direction, peer, name, mime, size, sha256,
                path, status, progress)
```

Files: `{appDocs}/media/{images,videos,audio,docs}/<msgId>_<name>`.
Thumbnails via `flutter_image_compress`-style downscale (phase 2).
Outbox holds encrypted envelopes only — pending messages are ciphertext at
rest too.

---

## 11. Build order (phases)

| Phase | Deliverable | Status |
|---|---|---|
| 1 | Architecture, deps, signaling + WebRTC + crypto + storage services | **this commit** |
| 2 | Auth + key upload flow, presence, contact discovery | next |
| 3 | Wire ChatController into chat screen; text E2E over DataChannel | next |
| 4 | Media send/receive with chunking + progress + integrity | next |
| 5 | Receipts, typing, offline outbox, reconnect | next |
| 6 | Security hardening: durable signal stores, cert pinning, rules deploy | next |
| 7 | iOS parity pass + physical-device testing | next |
