# Firebase Setup — iKova

Firebase is used **only** for: Authentication, public key directory,
WebRTC signaling, and presence. It never stores messages or media.

## 1. Create the project

```bash
# Install the CLIs (one-time)
npm install -g firebase-tools
flutter pub global activate flutterfire_cli

# Login + configure (run inside the project root)
firebase login
flutterfire configure \
  --project=<your-firebase-project-id> \
  --platforms=android,ios \
  --android-package-name=com.devtrisoft.ikova
```

`flutterfire configure` generates:

- `lib/core/config/firebase_options.dart` — already referenced by the app
- `android/app/google-services.json`
- `ios/Runner/GoogleService-Info.plist`

> The generated files contain API keys that are *not* secrets (they identify
> the app, they don't grant data access — Firestore rules enforce that).
> Still, do not commit them to public repos; add them to `.gitignore` if the
> repo is shared.

## 2. Enable services (Firebase Console)

1. **Authentication → Sign-in method**: enable **Anonymous**
   (fits the Peer-ID model — no phone number, no password). Optionally also
   enable Email/Password later.
2. **Firestore Database → Create database** → production mode → pick a
   region close to your users.
3. **Project settings → Your apps**: confirm the Android app SHA-1 is added
   (required only if you later enable phone auth or Dynamic Links — not
   needed for anonymous auth).

## 3. Deploy security rules

```bash
firebase deploy --only firestore:rules
```

Rules live in `firebase/firestore.rules`. They enforce:

- `users/{uid}/keys/**` — public key material, world-readable, owner-write
- `signals/**` — only caller/callee can read/write; self-cleaning
- `presence/**` — owner writes own status
- Everything else — denied

## 4. STUN / TURN

**STUN (required):** free Google STUN works for development:

```
stun:stun.l.google.com:19302
```

For production prefer a self-hosted STUN (e.g. coturn in STUN-only mode) to
avoid depending on Google's endpoint.

**TURN (optional fallback):** only needed for symmetric NATs. Self-host coturn:

```bash
# Minimal coturn setup (Linux server)
turnserver -n --listening-port=3478 \
  --realm=ikova.example.com \
  --user=<username>:<long-random-password> \
  --fingerprint --lt-cred-mech --no-cli
```

Then fill in `lib/core/config/turn_config.dart` (or inject at build time):

```dart
static const iceServers = [
  RTCIceServer(urls: 'stun:stun.l.google.com:19302'),
  RTCIceServer(
    urls: 'turn:turn.ikova.example.com:3478',
    username: '<from-coturn>',
    credential: '<from-coturn>',
  ),
];
```

Never commit real TURN credentials — use `--dart-define` or a private config
in production.

## 5. Verify the restrictions hold

After setup, confirm in Firestore console that the only collections that
receive writes are `users/*/keys`, `signals`, and `presence`. If you ever
see message-looking data there, a bug has violated the architecture — the
rules should make such writes fail anyway.

## 6. Firestore chat transport + RTDB presence (added)

Text messages now travel through Firestore — WebRTC is media-only.

- Deploy updated rules: `firebase deploy --only firestore:rules`
- The `chats/{chatId}/messages` rules allow members to append only their
  own ciphertext and the *other* member to update only `status`/`readAt`.
- Message bodies are Signal ciphertext (lane deviceId 2) — plaintext
  never touches Firestore.

### Optional: Realtime Database presence

For instant online/offline (onDisconnect), create an RTDB instance and
add its URL to `DefaultFirebaseOptions` (`databaseURL` field), then:

```bash
firebase deploy --only database:rules   # uses firebase/database.rules.json
```

Without `databaseURL` the app automatically falls back to the Firestore
presence heartbeat — no code change needed.

### Optional: FCM push wakes

`PushService` already uploads `users/{uid}/fcmTokens/{token}`. To actually
wake killed apps, deploy a small Firestore-triggered Cloud Function
(serverless — not a custom backend) that reads the recipient's tokens and
calls the FCM HTTP v1 API. See Firebase docs "Send messages with the Admin
SDK".

### App Check

Debug builds activate the App Check **debug** provider (token printed to
logcat — register it in Firebase console → App Check). Release builds use
Play Integrity / App Attest and need those providers registered per app.
