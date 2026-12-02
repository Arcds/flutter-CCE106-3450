# CourtFlow — Implementation Plan

Companion plan for [`agent_context.md`](./agent_context.md) (copy of the project spec).
The root `courtflow_agent_context.md` remains the original source of truth; this plan records
approved deviations and build progress.

Scope reference: `CourtFlow_Chapters_1_and_2_Final-v7.docx`.

---

## 0. Approved Amendments

### 2026-11-26 — No payment gateway (Phase 1)

The hosted gateway (PayMongo/Xendit), checkout redirect, webhook and Secret Manager keys are
**out of scope for now**. Payment is simplified to a demo flow:

| Method | Phase 1 behavior | Phase 2 behavior |
|---|---|---|
| `online` | "Pay now" instantly marks the booking `verified` and issues a demo QR token | Callable `completeMockPayment` verifies the hold and marks the booking `verified`; still no gateway |
| `ewallet` | Player submits a reference number → `payment_review`; staff Approve/Reject | `submitPaymentProof` / `approvePayment` / `rejectPayment` callables; screenshot upload still Phase 3 |
| `cash` | Hold with `cashHoldMinutes` capped at slot start; staff Verify & Check In | `verifyAndCheckIn` callable; unchanged business rule |

Consequences:

- No `createCheckout`, no `paymentWebhook`, no gateway secret, no `/pay/return` route.
- Server-authoritative rule still applies in Phase 2: a callable (not the client) must flip
  payment status once Firestore is wired. Phase 1 keeps it in memory.
- QR tokens are `CFDEMO.<base64url(payload)>`, unsigned, and clearly labelled as demo.
  Real Ed25519 signing/verification remains Phase 4 work.
- `online` is auto-verified; e-wallet review and cash check-in still exercise the staff queue.

---

## 1. Current Repository State

| Area | Status |
|---|---|
| Flutter scaffold | ✅ present |
| Dependencies | ✅ `firebase_core`, `firebase_auth`, `cloud_firestore`, `cloud_functions`, `firebase_storage`, `firebase_messaging 17.1`, `flutter_local_notifications 23.0`, `image_picker`, `flutter_riverpod 3.5`, `go_router 18.1`, `qr_flutter 4.1`, `cryptography 2.9`, `mobile_scanner 7.5`, `screen_brightness 2.1`, `intl` |
| `lib/main.dart` | ✅ `ProviderScope` + Firebase init + optional emulator wiring + notification service |
| Theme / router / models / providers | ✅ Phase 1 UI + Phase 2 auth + Phase 3 app store |
| Screens (player, auth, staff, scanner, notifications) | ✅ Phase 1 UI; data screens read `AppStore`, auth uses Firebase behind a flag, scanner uses `MobileScanner` with a manual fallback |
| Data | ✅ `AppStore` facade: demo mode mirrors `DemoStore`; Firebase mode owns scoped Firestore streams |
| Firebase Auth | ✅ email/password + `users/{uid}` bootstrap, `USE_FIREBASE` flag |
| Firestore repositories | ✅ venue/court/slot/booking/open-play reads + callable wrappers |
| Cloud Functions | ✅ `reserveSlot`, `releaseExpiredHolds`, payment review/check-in, open-play join/leave callables, booking/roster notification triggers, Ed25519 QR issuance, `onCheckInCreated` |
| `firestore.rules` / `storage.rules` / indexes | ✅ created; emulator-verified; not deployed |
| Emulator + seed | ✅ config + `tools/seed`; seed + 67-check suite pass (FCM sends skipped) |
| Tests | ✅ 37 Flutter tests + 11 Functions tests + 67 emulator checks |
| `flutter analyze` | ✅ no issues |

### Phase 1 delivered

```
lib/
├── main.dart / app.dart
├── core/
│   ├── router/app_router.dart          # go_router + /staff guard, deep link /club/:id
│   ├── theme/app_theme.dart            # evergreen palette
│   ├── utils/formatters.dart           # dates, peso, countdown
│   ├── utils/demo_qr_token.dart        # CFDEMO issue/parse (unsigned)
│   ├── utils/iterables.dart
│   └── widgets/                        # HoldCountdown, StatusPill
├── models/                             # venue, court, slot, booking, open play, user
├── data/
│   ├── demo_seed.dart                  # 3 clubs, slots, bookings, sessions
│   └── demo_store.dart                 # Riverpod notifier: reserve, pay, review, scan
├── providers/app_providers.dart        # selected date/court, pending booking intent
└── screens/
    ├── auth/auth_screen.dart           # demo player/staff login, guest exit
    ├── shell/app_shell.dart            # bottom nav + hold sweeper
    ├── player/
    │   ├── club_discovery_screen.dart
    │   ├── club_storefront_screen.dart # date strip, court chips, slot cards
    │   ├── booking_confirmation_sheet.dart
    │   ├── my_passes_screen.dart       # QR pass, pay/proof actions
    │   ├── open_play_screen.dart
    │   ├── notifications_screen.dart
    │   └── profile_settings_screen.dart
    └── staff/
        ├── staff_control_center_screen.dart
        └── qr_scanner_screen.dart      # manual token + demo validation
```

### Demo flows to try

1. **Guest → auth gate:** open a club → Reserve → Confirm → routed to `/auth` → player login →
   sheet reopens with the same slot → confirm → pass issued.
2. **Online:** pay online → booking verified → QR visible in My Passes → open QR full screen.
3. **E-wallet:** upload a reference → appears in Staff → For Review → Approve → player pass
   unlocks (switch to the staff demo account from Profile).
4. **Cash:** pay at desk → Staff → Verify & Check In → no QR.
5. **QR scan:** Staff → scan icon → "Use demo pass" → Validate → checked in; validate again →
   "Already checked in". Seeded pass is valid around the current hour.
6. **Capacity:** Open Play shows 13/16 and a full 12/12 session.
7. **Hold expiry:** a pending booking's countdown runs; `expireStaleHolds` frees the slot and
   marks the booking expired. Slots also treat lapsed holds as available independently.

### Known Phase 1 limitations

- All state is in memory; restarting the app resets data.
- No real auth, no Firestore, no Cloud Functions, no push notifications.
- E-wallet screenshot upload is a reference-number field only.
- QR tokens are unsigned demo strings; scanner is manual-entry (no camera).
- Brightness boost, offline roster cache and FCM are not implemented.
- `online` verification is a client-side demo action; it must move server-side in Phase 2.

### Verification

```bash
flutter analyze   # no issues
flutter test      # 23 tests pass
flutter run -d chrome
```

The booking-flow test drives the real app: discovery → storefront → Reserve → guest auth gate →
demo sign-in → resumed confirmation → simulated online payment → QR pass. Slots that already
started are rendered as `Past` and cannot be reserved.

### Phase 2 delivered (2026-11-28)

**Backend**

```
functions/
├── src/
│   ├── reserveSlot.ts          # atomic slot hold + server-computed total
│   ├── releaseExpiredHolds.ts  # scheduled hold sweeper
│   ├── payments.ts             # completeMockPayment, proof, approve/reject, check-in
│   ├── bookingOps.ts           # slot ownership + hold transitions
│   ├── domain.ts               # Manila time, hold windows, money
│   ├── staff.ts / validation.ts
│   └── index.ts
├── package.json / tsconfig.json
firestore.rules                 # public reads, staff writes, no client booking/slot writes
storage.rules                   # e-wallet proof uploads (owner) + staff reads
firestore.indexes.json          # collection-group booking/slot/open-play indexes
tools/seed/seed.mjs             # Auth + Firestore emulator seed (player + staff)
```

**Flutter**

```
lib/core/config/app_config.dart          # USE_FIREBASE / USE_EMULATORS flags
lib/core/firebase/firebase_bootstrap.dart# Auth/Firestore/Functions emulators
lib/services/auth_service.dart           # email/password + users/{uid} bootstrap
lib/services/firestore_paths.dart
lib/services/venue_repository.dart       # venues, courts, synthesized free slots
lib/services/booking_repository.dart     # player/staff streams + callable wrappers
lib/services/open_play_repository.dart
lib/services/functions_service.dart
lib/providers/backend_providers.dart     # auth controller, repositories, auth readiness
```

`Venue`, `Court`, `Slot`, `Booking`, `OpenPlaySession` and `AppUser` now have Firestore
`fromMap` mappers. The auth screen and profile use `AuthController`, which delegates to the
demo store by default and to Firebase Auth when `USE_FIREBASE=true`.

**Run the backend locally**

```bash
# Requires JDK 17+ for the Auth/Firestore emulators
firebase emulators:start --only auth,firestore,functions,storage

cd tools/seed && npm install && npm run seed
cd functions && npm install && npm run build && npm test

flutter run -d chrome --dart-define=USE_FIREBASE=true
```

Demo remains the default (`USE_FIREBASE=false`) so the app still runs with no emulator.
Phase 3 replaced the auth/session bridge: in Firebase mode the screens read `AppStore`, which
owns scoped Firestore listeners and server-callable mutations.

**Phase 2 limitations**

- The emulators were not available during Phase 2; Phase 3 later added JDK-backed emulator
  verification for the seed, rules, Storage and callables.
- `completeMockPayment` leaves `qrToken` null; signed QR issuance remains Phase 4.
- E-wallet proof upload was reference-only in Phase 2; screenshot upload landed in Phase 3.
- Open-play joining was client/demo logic in Phase 2; the capacity callables landed in Phase 3.

### Phase 3 delivered (started 2026-11-28)

**Flutter data layer**

```
lib/data/app_store.dart                  # backend-aware AppState/AppStore facade
lib/services/proof_storage_service.dart  # e-wallet screenshot → Firebase Storage
```

- Demo mode: `AppStore` mirrors `DemoStore`, so existing demo flows and tests keep working.
- Firebase mode: `AppStore` subscribes to public directory venues, staff-managed private venues,
  facility slots (synthesized free hours), facility open-play sessions, player bookings and
  staff facility bookings. All listeners are scoped by auth and cancelled on sign-out.
- Screens now watch `appStoreProvider`; mutations are async and route through callables.
- `reserveSlot`, online payment, e-wallet proof, staff approve/reject/check-in and open-play
  join/leave all have optimistic local updates that Firestore listeners replace.
- Hold countdowns use Firestore `holdExpiresAt`; lapsed holds still render as available.
- E-wallet dialog now picks a screenshot with `image_picker`, uploads to
  `paymentProofs/{facilityId}/{bookingId}/{file}` and passes the Storage path to
  `submitPaymentProof`.
- Storage emulator wiring added on port `9199`.
- New open-play callables `joinOpenPlay` / `leaveOpenPlay` enforce `maxCapacity` inside a
  transaction and keep `participantIds` + `currentCount` consistent.
- Added collection-group index for `slots(facilityId, date)`.
- Added collection-group read rules for `bookings`, `slots` and `openPlaySessions`; the
  player-booking and facility-slot queries now pass the emulator rules.
- `isPublicVenue` guards a missing venue before reading `publicDirectoryVisible`.
- Added `tools/verify/phase3.mjs`, which seeds the emulators and checks Auth, rules,
  collection-group reads, callables, Storage, tenant isolation and concurrent races.
- Fixed the seed script's `dayMs` initialization order.

**Push notifications (FCM)**

```
lib/services/notification_service.dart       # token sync + foreground/background handlers
functions/src/notifications.ts               # booking-status + open-play roster triggers
android/app/src/main/res/drawable/ic_stat_courtflow.xml
```

- Uses **legacy FCM registration tokens** (`getToken` / `onTokenRefresh` / `deleteToken`)
  stored in `users/{uid}.fcmTokens`. `firebase-admin` 13 only sends to
  `MulticastMessage.tokens` and does not accept Firebase Installation IDs, so the client was
  kept on tokens instead of the FID APIs.
- Tokens are saved only after sign-in and permission; sign-out removes the token from the
  profile and deletes it locally. The sender prunes tokens FCM reports as stale.
- Foreground messages and data-only payloads render through `flutter_local_notifications`
  on the `courtflow_updates` Android channel; the background isolate uses the same channel
  and status-bar icon.
- `notifyBookingStatus` covers payment review, verification, rejection, check-in and hold
  expiry. `notifyOpenPlayRoster` notifies participants when the roster changes.
- Firebase access in the notification service is lazy, so demo mode and widget tests never
  touch `Firebase.app`.

**FCM limitations**

- No Android SDK is installed on this machine, so the APK was not built.
  `flutter_local_notifications` 23 requires `compileSdk = 37`.
- iOS has no `ios/Runner/GoogleService-Info.plist` and no APNs key, so iOS push cannot deliver
  yet.
- Web push is intentionally not implemented; it needs a VAPID key and a service worker.
- Emulator verification logs both triggers but skips the actual FCM send.

**Phase 3 limitations / next**

- `USE_FIREBASE` still defaults to `false` intentionally; the emulator suite passes, but the
  default is kept for `flutter run`/widget tests while device push delivery is unverified.
- FCM/local notifications are implemented, but delivery was only verified through emulator
  triggers (which skip the send); no Android/iOS device or credential setup exists yet.
- Signed QR issuance and camera scanning remain Phase 4. In Firebase mode the pass screen says
  the signed QR arrives in Phase 4, and the scanner rejects manual tokens with that message.
- `releaseExpiredHolds` is not exercised in the suite because the Pub/Sub emulator is not
  started; the callable/transaction logic is covered by the domain tests.

### Verification (Phase 3 current)

```bash
flutter analyze                 # no issues
flutter test                    # 30 tests pass
flutter build web --release     # succeeds
flutter build web --release --dart-define=USE_FIREBASE=true  # succeeds
cd functions && npm test        # 6 domain tests pass
firebase emulators:exec --only auth,firestore,functions,storage \
  "node tools/seed/seed.mjs && node tools/verify/phase3.mjs"
# 58 passed, 0 failed
# notifyBookingStatus / notifyOpenPlayRoster run; FCM sends are skipped in the emulator
```

### Phase 4 delivered (2026-12-02)

**Signed QR backend**

```
functions/src/qrToken.ts      # Ed25519 sign/verify + Secret Manager binding
functions/src/qrToken.test.ts # 5 signing/tamper/window/dev-key tests
functions/src/checkIns.ts     # onCheckInCreated promotes the earliest scan
functions/src/payments.ts     # completeMockPayment/approvePayment issue qrToken
functions/src/index.ts        # exports onCheckInCreated
```

- Payload: `base64url({bookingId, facilityId, nbf, exp, nonce}).base64url(signature)`.
- `nbf` is 30 minutes before the slot; `exp` is the slot end. Times are Unix seconds.
- Production reads `QR_SIGNING_KEY` from Secret Manager and throws when it is missing.
  Both signing callables declare the secret.
- The emulator **always** uses the deterministic dev key, even if the machine can
  reach a production secret. This guarantees emulator tokens match the bundled
  dev public key. The emulator logs a harmless Secret Manager warning because the
  Functions runtime still resolves declared secrets before invoking.
- `onCheckInCreated` reads every scan for the booking, promotes the earliest
  `scannedAt` to `checked_in`, marks later scans `duplicate`, and writes
  `result: rejected` + a reason when the booking is not verified. It also sets
  `checkInConflict` when more than one device scanned the same pass.

**Client QR + offline**

```
lib/core/utils/qr_token.dart        # Dart Ed25519 verify + payload parsing
lib/data/app_store.dart             # local signature check + check-in write
lib/screens/staff/qr_scanner_screen.dart  # MobileScanner, torch, debounce
lib/screens/player/my_passes_screen.dart  # brightness boost on full pass
assets/qr_public_key.txt            # dev public key
tools/qr/generate-keypair.mjs       # production keypair generator
```

- Scanner flow: verify signature locally → enforce facility + time window →
  find the booking in the cached roster → write
  `venues/{facilityId}/checkIns/{bookingId}_{deviceId}`. The write does not
  pre-read the document, so a missing connection cannot stall the camera.
- Firestore persistence is enabled in `firebase_bootstrap.dart` (web defaults to
  memory-only). Writes queue offline; if persistence is unavailable the result
  is `offlineQueued` and the roster keeps the local checked-in state for retry.
- Duplicate scans: the deterministic document id plus create-only rules reject a
  repeat from the same scanner immediately. Scans from another device are
  resolved by `onCheckInCreated` (earliest wins; later ones become duplicates).
- Brightness is boosted while the full-screen pass is open and restored in a
  `finally` block.
- iOS camera and photo-library usage strings were added to `Info.plist`.
  Android camera permission comes from the `mobile_scanner` plugin manifest.

**Phase 4 verification**

```bash
cd functions && npm test        # 11 tests pass
flutter analyze                 # no issues
flutter test                    # 37 tests pass
flutter build web --release     # succeeds
flutter build web --release --dart-define=USE_FIREBASE=true  # succeeds
firebase emulators:exec --only auth,firestore,functions,storage \
  "node tools/seed/seed.mjs && node tools/verify/phase3.mjs"
# 67 passed, 0 failed
# Includes: signed token issuance/payload, check-in rules, trigger promotion,
# duplicate scan, unverified-booking rejection, plus all Phase 3 checks
```

**Production Firebase setup (required before Firebase mode is usable)**

The emulator needs nothing extra. Production needs a real keypair and matching
public key:

```bash
# 1. Generate a keypair (writes tools/qr/out/, which is gitignored)
node tools/qr/generate-keypair.mjs tools/qr/out

# 2. Store the private seed in Secret Manager
firebase functions:secrets:set QR_SIGNING_KEY \
  --data-file tools/qr/out/qr_signing_key.txt

# 3. Publish the matching public key. Either replace the bundled asset:
Copy-Item tools/qr/out/qr_public_key.txt assets/qr_public_key.txt
# or pass it at build time:
flutter build web --release --dart-define=USE_FIREBASE=true \
  --dart-define=QR_PUBLIC_KEY=<production-public-key>

# 4. Deploy functions, Firestore rules/indexes and Storage rules
firebase deploy --only functions,firestore:rules,firestore:indexes,storage
```

The deploying account needs Secret Manager Admin (or Secret Manager Secret
Accessor + Version Adder) on the project. Never deploy the production secret
while leaving the bundled **dev** public key in place: passes would verify on
the server but fail on staff devices.

**Phase 4 limitations**

- Bookings that were verified before this change have `qrToken: null`; they must
  be re-created/re-verified, or backfilled if they exist in production.
- Rotating the signing key requires rebuilding the app with the new public key.
- Android APK/iOS builds remain unverified on this machine (no Android SDK; no
  `GoogleService-Info.plist` or APNs key for iOS).
- Offline single-use is best-effort: two offline devices can both accept the
  same pass, and the server resolves the conflict when they reconnect.


---

## 2. Next Build Order

### Phase 2 — Architecture, auth, security (Days 3–4) — started

- [x] Firebase Auth (email/password), auth state provider, user doc bootstrap.
- [x] Firestore repositories for venues, courts, slots, bookings and open play.
- [x] `firestore.rules` / `storage.rules` per context §4; emulator config + seed script.
- [x] Cloud Functions project (TypeScript) with `reserveSlot`, `releaseExpiredHolds`,
      `submitPaymentProof`, `approvePayment`, `rejectPayment`, `verifyAndCheckIn`,
      `completeMockPayment` (replaces gateway checkout).
- [x] Keep `online` verification server-side; no client writes to payment/QR fields.
- [x] Move the demo seed into `tools/seed/` (Admin SDK; refuses live projects by default).
- [x] Migrate screens from `DemoStore` to repository streams (completed in Phase 3).
- [x] Run the emulator suite, rules tests and concurrent `reserveSlot` tests (JDK now available).

### Phase 3 — Firestore UI + payments (simplified) + open play (Days 8–10)

- [x] Wire real booking/slot streams and hold countdowns to Firestore behind `AppStore`.
- [ ] Flip `USE_FIREBASE` to the default once the streams replace `DemoStore` and emulators pass.
- [x] E-wallet proof upload (`image_picker` → Storage `paymentProofs/{facilityId}/{bookingId}`).
- [x] Staff queue actions through callables; reject resets a fresh 15-minute hold.
- [x] Open-play join transaction with `maxCapacity`; roster management.
- [x] Emulator-verified rules, collection-group reads, Storage and callables (`tools/verify`).
- [x] FCM + `flutter_local_notifications` for confirmations, review, expiry, roster updates
      (registration tokens; delivery pending an Android/iOS build).

### Phase 4 — QR + offline (Days 11–13) — complete

- [x] `qrToken.ts`: Ed25519 sign `{bookingId, facilityId, nbf, exp, nonce}`; private key in
      Secret Manager; issue on verification.
- [x] Bundle the public key; replace `DemoQrPayload` with offline signature verification.
- [x] `mobile_scanner` camera + reticle + torch + lifecycle handling.
- [x] Check-in writes `venues/{facilityId}/checkIns/{bookingId}_{deviceId}`; trigger picks the
      earliest `scannedAt` and flags conflicts; Firestore offline persistence for the roster.
- [x] `screen_brightness` boost on the pass screen.

### Phase 5 — Testing & pilot (Days 14–16)

- [x] Unit tests: hold windows, slot keys, QR verify, expired-hold availability.
- [x] Emulator tests: concurrent `reserveSlot`, reject → new hold, open-play capacity.
- [x] Emulator tests: duplicate scans (Phase 4 QR).
- [ ] Execute TC-01 … TC-11 (TC-08…11 first time); re-run TC-05/06 against the new flow.
- [ ] Device tests: QR lighting, offline sync, push foreground/background.
- [ ] Seed the pilot club, deploy rules/functions/indexes.

---

## 3. Definition of Done (per pillar)

**Pillar 1** — Guests browse and pick a slot without logging in; confirming redirects to auth
and resumes; two devices racing one slot produce exactly one success; a lapsed hold is
re-reservable without the cleanup job.

**Pillar 2** — A session never exceeds `maxCapacity` under concurrent joins; roster streams
live; full sessions disable joining.

**Pillar 3** — Verified passes are server-issued, offline-verifiable, single-use; forged,
out-of-window and duplicate scans are rejected with no write; cash check-in works without QR.

---

## 4. Non-Negotiables

1. Client never writes slots or booking status/payment/QR fields — callables only.
2. Secrets only in Secret Manager / Functions config (once functions exist).
3. Expired holds are treated as available inside the transaction itself.
4. Payment success is decided by the server (mock callable now, gateway later), never by a
   return deep link.
5. All time math is server-side `Asia/Manila`.
6. No unspecified features (cancellation/refund, staff-created bookings, dynamic pricing,
   recurring bookings, waitlist, open-play payments).

---

## 5. Open Decisions

1. **Auth methods:** email/password is implemented; add Google sign-in for players?
2. **Seeding:** Admin SDK script chosen (`tools/seed`); pilot club still needs a curated seed.
3. **Public key distribution:** resolved — the key is bundled in
   `assets/qr_public_key.txt`, with a `--dart-define=QR_PUBLIC_KEY=...` override. Key rotation
   still requires an app rebuild.
4. **Open-play payments:** still out of scope unless requested.

---

## 6. Suggested Next Commits

1. `feat: phase 1 demo UI (discovery, storefront, passes, staff, scanner)` (done)
2. `chore: firebase auth + firestore repositories behind existing providers` (done)
3. `feat: rules + emulator + seed script` (done)
4. `feat: reserveSlot + releaseExpiredHolds + completeMockPayment` (done)
5. `feat: e-wallet proof upload + staff review callables` (done)
6. `feat: migrate screens to Firestore streams` (done — `AppStore` facade)
7. `feat: open play capacity transaction + notifications` (done)
8. `feat: signed QR + scanner + offline check-in` (done)
9. `test: TC-01…TC-11`
