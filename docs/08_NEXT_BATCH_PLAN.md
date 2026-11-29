# 08 — Next Batch Plan: Deletion, History/Retention, Privacy Disclosure, iOS Sign-In

**Status:** planning only. No code, schema, config or cloud state was changed to produce this document.
**Snapshot verified by reading the repo:** `backend/src/index.ts`, `backend/src/services/{gemini,rag,devotional}.ts`,
`backend/src/middleware/firebaseAuth.ts`, `backend/migrations/0001_initial_schema.sql`, `backend/test/*.test.mjs`,
`backend/wrangler.jsonc`, `mobile/lib/**`, `mobile/test/*.dart`, `mobile/pubspec.yaml`, `mobile/README.md`,
`mobile/tool/configure_firebase_beta.py`, `mobile/ios/Runner/Info.plist`, `mobile/ios/Runner.xcodeproj/project.pbxproj`,
`mobile/ios/Flutter/{Debug,Release}.xcconfig`, `mobile/android/app/build.gradle.kts`, `docs/01–07`, `HANDOFF.md`, `MEMORY.md`.
**Not read (per constraints):** `backend/.dev.vars*`, `backend/.env*`, `mobile/.env.firebase-beta.json`,
`mobile/android/app/google-services.json`, `mobile/ios/Runner/GoogleService-Info.plist`.

> **Legal/policy text in this document is DRAFT.** Nothing here is a legal conclusion. Item 3 copy and all store-form
> answers require review by the lead and, where the lead deems necessary, a qualified reviewer before publication.
> No crisis hotline numbers are proposed; existing app text deliberately says "local emergency services" and that
> pattern is preserved.

---

## 0. Verified current state (what this batch changes)

| Area | Verified today | Evidence |
| --- | --- | --- |
| Account deletion | No route. `DELETE /v1/account` exists only in `docs/05_API_SPEC.md` §8 and `docs/02` scope. | `grep app.delete` → only `/v1/prayers/:id` |
| Chat persistence | Server writes both turns (`messages`) inside `waitUntil` after each reply; client keeps threads in a `StateProvider` and a widget-local `_conversationId`. | `index.ts` `respond()`; `companion_screen.dart` |
| Chat read-back | No `GET /v1/conversations`, no `GET /v1/conversations/:id/messages`. Server only reads the last 8 turns of the current `conversationId` as model context. | `index.ts` history query |
| Retention | None. No cron trigger, no `scheduled` export, no TTL/age predicate anywhere. | `wrangler.jsonc` has no `triggers` |
| Memories | Table + writes exist (Pro-only extraction); `GET /v1/memory` / `DELETE /v1/memory/:id` are specified but unimplemented. | `index.ts`; `05_API_SPEC.md` §8 |
| Cascade | Every child table declares `FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE`; `messages` also cascades from `conversations`. | `0001_initial_schema.sql` |
| Crisis turns | Not persisted (crisis path returns before the history write), so self-harm disclosures are not stored. | `index.ts` `if (!result.crisis)` |
| Media | Raw audio and image bytes never persisted; `audio_r2_key` always null; OCR text not stored, only the prompt + reply. | `index.ts`; `05_API_SPEC.md` §5–6 |
| Client auth | Google via `GoogleSignIn` + `signInWithCredential`; Apple button behind `ENABLE_APPLE_SIGN_IN`, uses `signInWithProvider(AppleAuthProvider())`. | `auth_gate.dart` |
| Deletion UX | Profile screen has preferences only — no privacy section, no delete, no policy link. A first-use safety notice and a distinct crisis card now exist, but account-deletion UI does not. | `profile_screen.dart`, `app.dart`, `main.dart`, `core/first_use_notice.dart` |
| iOS | Bundle id `com.niyatway.biblecompanion`; no `DEVELOPMENT_TEAM`; no Sign in with Apple capability; no ATS block; Google reversed-client-id URL scheme templated via `$(GOOGLE_REVERSED_CLIENT_ID)`; SPM (no Podfile). | `project.pbxproj`, `Info.plist`, `Flutter/*.xcconfig` |
| Tests | 15 backend tests on `node:test` + `node:sqlite` with signed Firebase fixtures and a mocked global `fetch`; Flutter has 26 analyzer-clean tests (unit + widget) incl. crisis, first-use, voice-cap and BSB coverage. | `backend/test/`, `mobile/test/` |
| Firebase ids | Project `christiancompanion-erp`, app id `com.niyatway.biblecompanion` (console registration pending). | `mobile/README.md`, `configure_firebase_beta.py` |

**Coordination hazard.** The parallel local hardening handout has now landed **locally** (prose guard narrowed, one-shot 503 fallback for chat/voice/vision, Flutter safety UI). It is **not deployed**. Every backend step below still touches `index.ts` and `routes.test.mjs`, so sequence this batch after that work is reviewed and re-baseline the test count (currently 15 backend tests) before adding assertions.

---

## 1. Account deletion

### 1.1 LOCAL IMPLEMENTATION

**Backend — `backend/src/index.ts` (new route, ~15 lines, placed next to the prayer routes)**

```
DELETE /v1/account
Auth: Bearer <firebase id token>          (same middleware as all /v1/*)
Success: 204 No Content, always — deleted or already absent (idempotent)
Errors:  401 Unauthorized (no/invalid token, WWW-Authenticate: Bearer)
         503 Authentication unavailable   (FIREBASE_PROJECT_ID unset or JWKS down)
         413 Body too large               (existing jsonLimit middleware; no body expected)
```

Implementation rules:

1. One statement: `DELETE FROM users WHERE id=?` bound to `c.get('uid')`. All six child tables
   (`conversations`, `messages`, `prayer_journal`, `memories`, `daily_usage`) disappear through the existing
   `ON DELETE CASCADE` FKs. Do **not** hand-delete children — that duplicates the schema contract and will silently
   rot if a table is added.
2. Return `204` regardless of `meta.changes`. Never `404`: the client retries and a second call must be a no-op.
3. No response body, so no PII echo and nothing for the client to parse.
4. `console.log(JSON.stringify({ event: 'account_deleted' }))` at most — event label only, never the uid.
5. R2 is unbound today, so there is no object cleanup. Leave a single `// TODO(r2): delete avatars/{uid}/ and tts/{uid}/`
   marker so the future R2 batch cannot forget it.
6. Do **not** special-case in-flight `waitUntil` writes: the users-row delete happens last in the transaction, so a
   concurrent background history write fails its FK and is swallowed by the existing background catch. A concurrent
   *foreground* chat after deletion surfaces as `503` from `onError`; acceptable and documented.

**Migration — `backend/migrations/0002_*.sql`**

No new table. Add one assertion-friendly index only if item 2 needs it (see 2.1); do not touch `0001`.
If foreign-key enforcement ever needs an explicit per-session `PRAGMA foreign_keys = ON`, put it at the top of the
migration file, not in application code — but treat cascade correctness as a *test* assertion, not an assumption.

**Tests — `backend/test/routes.test.mjs`** (extend the existing single signed-fixture test, plus one focused test case)

| # | Assertion |
| --- | --- |
| 1 | Seed alice with profile, a completed chat conversation (2 turns), an answered prayer, a manual `memories` row and a `daily_usage` row. |
| 2 | `DELETE /v1/account` as alice → `204`, empty body. |
| 3 | `SELECT count(*)` is `0` for alice in `users`, `conversations`, `messages`, `prayer_journal`, `memories`, `daily_usage`. |
| 4 | Bob's identical seed survives untouched (row counts unchanged) — the multi-tenant guard. |
| 5 | Second `DELETE /v1/account` as alice → `204` (idempotency). |
| 6 | `DELETE /v1/account` with no token → `401`; provider call counter unchanged. |
| 7 | After deletion, `POST /v1/chat` as alice succeeds and `ensureUser` recreates a fresh `users` row with zero inherited history. |
| 8 | After deletion, `GET /v1/prayers` returns `{ "prayers": [] }` (200, defaults) rather than 404 — confirms no partial rows. |

Prefer assertions 3 and 5 against `sqlite.prepare(...)` in the shared harness rather than response shapes.

**Flutter — three files**

1. `mobile/lib/core/worker_api.dart`
   - `Future<void> deleteAccount() => _dio.delete<void>('/v1/account');`
   - Extend `requestError()`: `409`→"Sign in again, then retry deletion.", `503`→existing message, `_`→fallback.
     Do **not** add a `404` case (never returned).
   - Add `Future<void> clearChatHistory()` only when item 2 lands.

2. `mobile/lib/core/account_deletion.dart` (new, ~90 lines) — one class so the sequencing logic is unit-testable
   without widgets:

   ```
   class AccountDeletion {
     AccountDeletion({required FirebaseAuth auth, required WorkerApi api, required Future<AuthCredential?> Function() reauth});
     Future<DeletionOutcome> run();   // enum: deleted, cancelled, serverFailed, firebaseFailed
   }
   ```

   Order and reasons (this is the design decision; keep it in code comments too):
   1. Read `auth.currentUser!.getIdTokenResult()` → if `now - authTime > 5 min`, prompt reauth first.
      Proactive reauth avoids the worst state: server data gone, Firebase account stuck behind `requires-recent-login`.
   2. `api.deleteAccount()` (idempotent 204). Any throw → `serverFailed`, surface the message, **stop**; nothing is lost.
   3. `auth.currentUser!.delete()`.
   4. On `FirebaseAuthException` code `requires-recent-login` (or `user-token-expired`): run the reauth callback once and
      retry `delete()` exactly one time.
   5. Call `GoogleSignIn.instance.signOut()` (and sign out of Apple if used) so a deleted account cannot silently
      re-enter through a cached provider session. `AuthGate` re-renders through `authStateChanges`.
   6. Map `network-request-failed`, `too-many-requests`, `user-disabled` to a single user-facing message; log the code only.

   Reauth callback for Google (Android + iOS): re-run `GoogleSignIn.instance.authenticate()` and build
   `GoogleAuthProvider.credential(idToken: ...)`. For Apple: `reauthenticateWithProvider(AppleAuthProvider())`.
   `firebase_auth 7.1.0` exposes `User.reauthenticateWithCredential` and `User.delete` with the documented
   `requires-recent-login` code (verified in `mobile/.tooling/pub-cache/hosted/pub.dev/firebase_auth-7.1.0/lib/src/user.dart`).

3. `mobile/lib/features/profile_screen.dart` + `app.dart` wiring
   - New "Privacy & data" section at the bottom of the Profile list: *Delete conversation history* (item 2),
     *Delete my account*, and *Privacy policy* (opens `PRIVACY_POLICY_URL`, item 3).
   - Delete flow: `AlertDialog` with plain-language consequence sentence, a "This cannot be undone" line, and a required
     type-to-confirm field (`DELETE`) so a stray tap cannot erase a journal.
   - Disable the tile while `_saving`; on success show a SnackBar **before** the auth stream tears the widget down, then
     let `AuthGate` return to the sign-in screen. Do not call `Navigator.pop` on an unmounted context.
   - Offline preview (`workerApiProvider == null`): render the tile disabled with "Available after sign-in".
   - `CompanionApp` needs one new optional callback (`onDeleteAccount`) threaded from `_AuthGateState`, mirroring the
     existing `onSignOut` pattern; construct `AccountDeletion` in `_AuthGateState` where `FirebaseAuth` and `WorkerApi`
     already live, and expose it through a Riverpod provider override next to `workerApiProvider`.

**Flutter tests — `mobile/test/account_deletion_test.dart` (new)**

- Fake `FirebaseAuth`-shaped seam (wrap rather than mock the plugin): server 204 + `delete()` succeeds → `deleted`.
- `delete()` throws `requires-recent-login`, reauth callback returns a credential, second `delete()` succeeds → `deleted`,
  reauth invoked exactly once.
- Reauth callback returns `null` (user cancelled) → `cancelled`, no second `delete()` attempt.
- `api.deleteAccount()` throws `DioException(503)` → `serverFailed`, `delete()` never called.
- Widget test: dialog requires the confirm word; cancelling leaves the API untouched.

**Docs in this batch:** `docs/05_API_SPEC.md` §8 — replace the placeholder line with the contract above (204-only,
idempotent, cascade semantics, no R2 today). Add a line to `docs/02` scope that deletion is in-app **and** web-linked.

### 1.2 LEAD DECISIONS (console / signing / deployment — out of local scope)

| # | Lead must | Why |
| --- | --- | --- |
| L1.1 | Deploy the migration + Worker and re-run a real authenticated delete on the emulator | Local `node:sqlite` proves SQL, not D1 cascade behaviour on the live binding |
| L1.2 | Decide the **web deletion link**: a static page (e.g. `https://<domain>/delete-account`) that explains how to delete in-app and offers a request form/email | Google Play's data-deletion policy asks for a web-accessible deletion route for account-creating apps; Apple requires the in-app path. Confirm the current text at submission — treat as policy requirement, not a legal opinion |
| L1.3 | Publish that URL and paste it into Play Console (Data safety → account deletion) and the App Store privacy answers | Local work cannot fill console forms |
| L1.4 | Decide whether to keep an **orphan Firebase account** when the client dies between steps 2 and 3 of `run()` | Today the design favours "server data gone, Firebase sign-in record remains"; the alternative (Firebase first) risks an unusable token |
| L1.5 | Decide whether deletion should notify/support-log anything beyond the event label | Affects whether any operational log retains a uid |
| L1.6 | Register Firebase apps for `com.niyatway.biblecompanion` (see §5 "do not start until") | Nothing deletion-related should be finalized against temporary placeholder registrations |

### 1.3 RISKS / DEPENDENCIES / ORDERING

- **D1 cascade is unverified live.** The migration's `PRAGMA foreign_keys = ON` is a *session* setting; treat the live
  cascade as an assumption until the emulator (or a `wrangler d1 execute` read-back by the lead) proves zero rows.
- **Auth-token lifetime after deletion.** A deleted Firebase user's ID token stays cryptographically valid until `exp`
  (`firebaseAuth.ts` checks signature/`exp`/`iat`/`auth_time` only). Deleting server rows *first* is therefore the only
  order that works without revocation; document it so a future "delete Firebase first" refactor does not break it.
- **Reauth on emulator.** Google reauth needs a usable Google account on the device and may re-open the account chooser.
  The 5-minute `auth_time` window may be shorter or longer than Firebase's actual threshold; the retry-on-error path is
  the real guarantee. Do not encode a hard-coded threshold as a correctness requirement.
- **Shared-file conflict:** `backend/src/index.ts` and `routes.test.mjs` are owned by the parallel hardening handout.
  Land this after that merge and re-run the whole suite.
- **Ordering:** 1 → (2 in parallel, same migration file) → deploy together → then store forms. Store submission is
  blocked on 1 + 3.
- **Crisis-content asymmetry:** deleting an account removes stored religious/mental-health content, but crisis turns were
  never stored, so post-deletion there is nothing to explain to a user who only ever had a crisis conversation.

### 1.4 Definition of done — item 1

- [ ] `DELETE /v1/account` returns 204 for a fresh call, a repeat call, and an unknown uid; 401 without a token.
- [ ] All eight route assertions in §1.1 pass, including the Bob-isolation and re-signup cases.
- [ ] No child table is hand-deleted; the route body is a single `DELETE FROM users WHERE id=?`.
- [ ] `AccountDeletion` returns the four outcomes with a test for each; reauth runs at most once.
- [ ] Profile screen exposes the delete tile, confirm dialog, busy state, offline-preview state, and no-crash sign-out.
- [ ] `docs/05_API_SPEC.md` §8 updated; `requestError()` covers 409/503.
- [ ] `flutter analyze` clean, backend `tsc --noEmit` clean, full backend suite green.
- [ ] (Lead) live emulator delete verified end to end; row counts read back as zero; web deletion URL published and
      entered in both consoles.

---

## 2. Chat history, retention and read-back

### 2.1 LOCAL IMPLEMENTATION

**The mismatch, stated precisely.** The server persists every non-crisis turn (`messages`), plus a `conversations` row,
`detected_emotion`, `suggested_prayer` and `citations_json`, indefinitely. The client keeps the visible thread in a
Riverpod `StateProvider` and the `conversationId` in `_CompanionScreenState`. Consequences today: closing the app loses
the visible thread while the server keeps it; the user has no way to see or delete it; nothing ever expires; and
`08`'s sibling risk is that a beta tester's religious/mental-health disclosures accumulate with no retention statement.

**Options**

| | A. Full read-back | B. Context-window only | **C. Recommended: retention + delete-all now, read-back spec'd, UI deferred** |
| --- | --- | --- | --- |
| Routes | `GET /v1/conversations`, `GET /v1/conversations/:id/messages`, `DELETE /v1/conversations/:id` | none new; retention sweep | `DELETE /v1/chat/history` + retention sweep (+ memory routes); list/read spec'd in `05_API_SPEC.md` but not built |
| Client | sidebar/history UI, pagination, title generation | none | one "Delete conversation history" action |
| Effort | 3–5 days incl. UI + tests | ~1 day | ~1.5 days |
| Store/privacy burden | must disclose retained history and support per-thread deletion | smallest | small, honest |
| Fit with current beta | contradicts today's session-only UX | matches today's UX | matches UX, and does not create a history promise the app cannot honour |
| Risk | ships a feature before deletion/retention exist | none material | must not silently ship read-back later without the retention statement |

**Recommendation: C.** Build the write-side hygiene now (retention + user-initiated delete), specify read-back, and do not
ship a history UI in the free beta. Rationale: the app already behaves like "threads are temporary", the client has no
title/pagination model, and building read-back first would create a new disclosure obligation (retained religious
conversation history) before the privacy surface of item 3 exists.

**Proposed retention window** (a product decision the lead may override; write the chosen numbers into the policy):

| Data | Proposed retention | Rationale |
| --- | --- | --- |
| `messages` + `conversations` | **30 days** from the conversation's last activity | Long enough for a returning beta tester to keep context, short enough to bound sensitive-content storage |
| `memories` (Pro only, currently unused) | **90 days**, refreshed on re-extraction | Matches "long-term companion memory" without unbounded history |
| `prayer_journal` | **Indefinite until the user deletes** | User-authored content the product promises to keep; covered by per-item and account delete |
| `daily_usage` | **90 days**, then pruned | Only today's row is needed for limits; the rest is abuse forensics |
| Raw audio / image / OCR text | **Never stored** (already true) | Keep it true; do not add R2 media retention in this batch |

**Backend steps**

1. **`backend/migrations/0002_retention.sql`** — `CREATE INDEX IF NOT EXISTS idx_messages_created ON messages(created_at);`
   (the sweep filters on `created_at`, and the existing index is `(conversation_id, created_at DESC)`).
   Add nothing else here; keep 0002 append-only and do not edit 0001.
2. **New route `DELETE /v1/chat/history`** → `204`, idempotent: `DELETE FROM conversations WHERE user_id=?`
   (messages cascade). Do not delete `memories` here — separate user intent.
3. **Retention sweep** in `backend/src/index.ts`:
   - Convert the default export to `export default { fetch: app.fetch, scheduled }` and keep `export { app }`/default
     app accessible to the tests. This is a small but real refactor of the module the whole test suite imports —
     land it alone and re-run the suite before adding the sweep logic.
   - `scheduled` runs one bounded `db.batch([...])`:
     `DELETE FROM messages WHERE created_at < datetime('now','-30 days')`,
     `DELETE FROM conversations WHERE updated_at < datetime('now','-30 days')`,
     `DELETE FROM memories WHERE created_at < datetime('now','-90 days')`,
     `DELETE FROM daily_usage WHERE usage_date < date('now','-90 days')`.
   - Bound each statement (e.g. `WHERE rowid IN (SELECT rowid ... LIMIT 5000)`) and log row counts + `event` only, so a
     first run on a large table cannot hit a D1 statement limit.
   - Fail soft: any statement error logs `{event:'retention_failed'}` and does not throw.
4. **`backend/wrangler.jsonc`** — add `"triggers": { "crons": ["0 3 * * *"] }` (UTC). Local edit; deploy is the lead's.
5. **Defence in depth.** The 8-turn context query already filters by `conversation_id`; add the same age predicate so a
   stalled cron cannot feed stale turns to the model. This is the only place where retention affects model behaviour.
6. **Sibling routes worth doing in the same batch (cheap, already promised in `05_API_SPEC.md` §8):**
   `GET /v1/memory` (list, `ORDER BY created_at DESC`, limit 100) and `DELETE /v1/memory/:id` (204/404, ownership-scoped
   like the prayer routes). Without these, a Pro user has no way to see or remove extracted facts.
7. **Spec-only work (no code):** in `docs/05_API_SPEC.md`, add `GET /v1/conversations`, `GET /v1/conversations/:id/messages`
   (`limit`/`offset`/`before`), `DELETE /v1/conversations/:id`, and `DELETE /v1/chat/history`, marked
   **"specified, not implemented"**, so a later read-back batch cannot drift.

**Tests — `backend/test/routes.test.mjs` (+ optional new `retention.test.mjs`)**

- `DELETE /v1/chat/history` → 204, alice's `conversations` and `messages` = 0, bob's unchanged, repeat call 204.
- After `DELETE /v1/chat/history`, the next chat starts a fresh conversation with no recalled context (message insert count
  resets; no orphan rows).
- Sweep unit test: insert rows with back-dated `created_at` (draw from a fixed clock; the SQL uses `datetime('now')`, so
  insert literal timestamps like `'2020-01-01 00:00:00'`) → `scheduled()` invocation leaves only fresh rows, and a
  second invocation is a no-op with zero deletes.
- Sweep failure path: a throwing DB stub → `scheduled()` resolves without throwing.
- Memory routes: list returns only own rows; `DELETE /v1/memory/:id` as another user → 404; cross-user list is empty.

**Flutter steps**

1. `worker_api.dart`: `Future<void> clearChatHistory() => _dio.delete<void>('/v1/chat/history');` and, if the memory
   routes land, `Future<List<Json>> memories()` / `Future<void> deleteMemory(String id)`.
2. `profile_screen.dart`: "Delete conversation history" tile with a short consequence dialog ("Your saved conversations on
   our servers will be deleted. Your Prayer Journal stays."). On success, invalidate chat state.
3. `companion_screen.dart`: after a successful clear, reset `_conversationId` and the `_messages` provider so the UI cannot
   show turns that no longer exist. Add one honest line under the composer in live mode: *"Conversations are saved on our
   servers for 30 days."* — wording must match whatever retention the lead approves.
4. `mobile/test/worker_api_test.dart`: assert the new DELETE path and method.
5. If the lead later chooses Option A, the same tile becomes a thread list; nothing in this batch should block that.

### 2.2 LEAD DECISIONS (console / deployment)

| # | Lead must |
| --- | --- |
| L2.1 | Approve the retention numbers (30 / 90 / indefinite / 90) — they become public policy text in item 3 |
| L2.2 | Choose Option A, B or C. Recommend C; if A, schedule the read-back UI in the same batch as the policy update |
| L2.3 | Decide whether the client may *say* "temporary conversations" while the server retains 30 days (any wording that implies "not stored" is now false) |
| L2.4 | Deploy the cron trigger and confirm the first scheduled run (`wrangler tail` / dashboard cron history) |
| L2.5 | Decide whether to stop persisting `detected_emotion` (derived, sensitive) — a schema-compatible code change, but it changes what the policy claims |
| L2.6 | Confirm D1 plan headroom: the sweep's deleted rows count as writes against the daily limit |

### 2.3 RISKS / DEPENDENCIES / ORDERING

- **Default-export refactor touches everything.** 13 tests import the Hono app directly. Do that change alone, keep the
  import path stable, and only then add `scheduled`.
- **Cron is UTC and best-effort.** Cron Triggers can be delayed; the lazy age predicate in the context query and the
  explicit "delete" routes are what make the promise true. Never describe retention as "exactly 30 days".
- **Empty conversation shells.** Deleting old `messages` leaves `conversations` rows; the sweep handles both. Do not add
  `deleted_at` soft-delete — it would defeat the purpose and complicate the cascade story for item 1.
- **Crisis turns are already excluded** from persistence. Keep that invariant; a retention sweep must not tempt anyone to
  start logging crisis text "for safety".
- **Dependency:** item 2's policy numbers are an input to item 3. Do 2's decision before writing 3's copy.
- **Ordering:** 0002 migration → `scheduled` refactor → sweep → delete route → memory routes → client tile → deploy → policy.
- **Optional read-back (A)** must not ship before the retention statement exists in-app, or the app will expose 30-day-old
  sensitive history with no disclosure.

### 2.4 Definition of done — item 2

- [ ] `DELETE /v1/chat/history` implemented, idempotent, ownership-scoped, covered by tests; bob unaffected.
- [ ] `scheduled` handler exported and unit-tested (fresh-only survivors, second run no-op, error swallowed).
- [ ] `triggers.crons` present in `wrangler.jsonc`; sweep statements bounded and count-logged with no PII.
- [ ] `idx_messages_created` in `0002`, `0001` untouched.
- [ ] Model context query age-filtered; verified by a test with back-dated turns.
- [ ] `GET /v1/memory` + `DELETE /v1/memory/:id` implemented, or explicitly deferred with a written reason.
- [ ] `05_API_SPEC.md` marks read-back routes as specified-not-implemented, and documents `/v1/chat/history`.
- [ ] Profile screen offers history deletion; chat state resets; the retention sentence matches the approved numbers.
- [ ] (Lead) cron deployed and observed; retention numbers approved and handed to item 3.

---

## 3. Privacy disclosures

### 3.1 LOCAL IMPLEMENTATION

**Data inventory (verified against code, not the marketing docs)**

| Data | Where it goes | Persisted? |
| --- | --- | --- |
| Firebase UID | D1 `users.id`; every child row | Yes |
| Optional display name | D1 `users.display_name` (`PUT /v1/profile`) | Yes |
| Language, denomination, translation | D1 `users` | Yes |
| Chat message text (typed) | Gemini via AI Gateway; D1 `messages.content` | Yes, both roles |
| Companion reply, suggested prayer, detected emotion, citation JSON | D1 `messages` | Yes |
| Voice transcript (derived text) | Gemini; D1 `messages` (modality `voice`) | Yes — as text |
| Voice audio bytes | Gemini inline (`inlineData`) | **No** (temp local folder deleted after upload) |
| Bible-photo image bytes | Gemini inline | **No** |
| OCR text from the photo | Gemini (`photoText`) | **No** — only the optional `prompt` is stored |
| Prayer journal title/body/note | D1 `prayer_journal` | Yes, until user deletes |
| Memory facts (Pro only, unused in free beta) | D1 `memories` | Yes |
| Daily usage counters | D1 `daily_usage` | Yes (aggregate counts, no content) |
| Crisis-disclosure turns | Not stored (early return) | **No** |
| TTS audio, avatar `.glb`, RevenueCat, analytics | Feature absent | n/a |

**Processors**

| Processor | Role | Data touched |
| --- | --- | --- |
| Google Firebase Authentication | Identity, ID-token issuance | UID, provider identity (Google/Apple) |
| Google AI Studio (@ Google) via Cloudflare AI Gateway | Reply generation, transcription, OCR, embeddings (RAG off) | Chat text, transcripts, image bytes, OCR text, prayers/citations prompt context |
| Cloudflare | Workers compute, D1 storage, AI Gateway transport, Vectorize (disabled) | All persisted rows; request bodies in flight |

Gateway logging/caching is already disabled at the request level (`cf-aig-collect-log: false`, `cf-aig-skip-cache: true`);
Worker logging is `console.error(JSON.stringify({event}))` labels only. Both are verified in `gemini.ts` / `index.ts` and
must stay that way — they are the factual basis for "we do not log your messages".

**Open question — Gemini key billing tier (must be resolved, not guessed).**
The key currently used is a Google AI Studio key. Whether the project is on a **free** or **paid** tier changes what Google
may do with submitted content under its published terms. This document does not assert either behaviour. The lead must:
open the AI Studio/GCP billing state for the key's project, record "free" or "paid" plus the date and the terms URL in
`MEMORY.md`, and — if free — decide between upgrading the project, or disclosing the free-tier data-use possibility.
Until that is recorded, no policy sentence about provider data use may ship.

**Draft disclosure content (DRAFT — requires legal/policy review before publication)**

> **What we collect.** Your Google or Apple sign-in identifier (an account ID number — we do not ask for your email
> address), any display name you choose, and your language, Christian tradition and Bible translation preferences.
> The messages you type, the text of voice notes you record, and the text read from Bible-page photos you submit, together
> with the companion's replies. Prayer Journal entries you write. Daily counters of how many messages you have sent.
>
> **What we do not keep.** Your voice recordings and photos are sent for processing and then discarded; we do not store the
> audio, the image, or the text we read from the image. We do not store messages that indicate you may be in danger.
>
> **Who processes it.** Google Firebase signs you in. Google's Gemini models — reached through Cloudflare's AI Gateway —
> generate replies, transcribe voice notes and read page photos. Cloudflare hosts the service and stores the saved data.
> We do not include third-party advertising or analytics SDKs at this time.
>
> **How long.** Saved conversations are deleted within about 30 days of their last activity. Prayer Journal entries stay
> until you delete them. You can delete a conversation history, all your saved data, or your whole account from Profile.
>
> **What this is not.** This app is an AI study and encouragement companion. It is not God, Jesus, a pastor, a priest, a
> doctor or a therapist, and it does not hear confessions or give medical advice. If you are in immediate danger, contact
> your local emergency services.
>
> **Deletion.** Profile → Privacy & data → Delete my account removes your saved data and your sign-in record. You can also
> request deletion at <PUBLIC_DELETION_URL>.

*(No hotline numbers are included. If the lead wants specific numbers, they must be verified per region and reviewed —
`gemini.ts`'s existing crisis text intentionally avoids numbers and should stay consistent with whatever is decided.)*

**Where the disclosure appears — four surfaces, one source of truth**

1. **First-use notice.** No onboarding gate exists today (`app.dart` renders the tab shell immediately). Add a
   `_NoticeGate` between `AuthGate` and `CompanionApp`: title, 3–4 short paragraphs from the draft above, "Not a pastor or
   doctor" line, and a single *I understand* button. Persist acceptance **server-side** (`users.consent_accepted_at`, added
   in `0002`) via a small `POST /v1/consent` route and surface it in `GET /v1/profile`; this is auditable for review and
   avoids adding a preferences dependency. Until `consentAcceptedAt != null`, `CompanionApp` is not reachable.
2. **Profile → Privacy & data.** Link to the policy URL, the same three-paragraph summary, and the delete actions from
   items 1–2. This is where a reviewer looks for both the policy link and in-app deletion.
3. **Store forms.** Play *Data safety* and App Store *App privacy* answers derived from the inventory table above. Treat
   "voice recordings" and "photos" as **collected/transmitted** even though not stored — both stores define collection as
   data leaving the device. Answers are listed as a mapping table for the lead to transcribe, not filled in here.
4. **Public policy page** at a stable URL (`PRIVACY_POLICY_URL`), reached from Profile and from both store listings. This
   page is a lead deliverable (see L3.2); the copy above is its seed, not its final text.

**Local files touched**

- `mobile/lib/core/notice_gate.dart` (new) + one line in `auth_gate.dart` to wrap `CompanionApp`.
- `mobile/lib/features/profile_screen.dart` (privacy section, `url_launcher` needed — a **new dependency**, currently absent
  from `pubspec.yaml`; alternative: render the policy in an in-app `showLicensePage`-style screen to avoid the dependency).
  Decide once: recommended `url_launcher` (standard, tiny) so the store-mandated policy link is a real external URL.
- `mobile/lib/core/worker_api.dart`: `acceptConsent()`, and `consentAcceptedAt` surfaced by the existing `profile()` map.
- `backend/src/index.ts`: `POST /v1/consent` (idempotent, `UPDATE users SET consent_accepted_at=COALESCE(consent_accepted_at,datetime('now'))`,
  `ensureUser` first) and `consentAcceptedAt` in `GET /v1/profile`.
- Tests: consent route idempotency + cross-user isolation; widget test that the gate blocks the shell until accepted and
  that acceptance calls the API exactly once.

**Do not** put policy text in the binary only. The store forms require a URL, and a copy that only exists in a Flutter
string cannot be updated without an app release.

### 3.2 LEAD DECISIONS (console / signing / deployment)

| # | Lead must |
| --- | --- |
| L3.1 | Resolve and record the **Gemini key billing tier** and the current Google terms URL; decide the free-tier stance if applicable |
| L3.2 | Author/host the public privacy policy and deletion pages at stable HTTPS URLs; give the app one `PRIVACY_POLICY_URL` and one `DELETION_URL` |
| L3.3 | Get the draft copy reviewed (pastoral + legal/policy) before publication; the doc marks it DRAFT |
| L3.4 | Fill Play *Data safety* and App Store *App privacy* forms from the mapping table; answer the "health/mental-health" and "sensitive data" questions explicitly |
| L3.5 | Decide on `url_launcher` as an approved dependency |
| L3.6 | Decide whether to keep any request logging at all (Workers Logs retention, AI Gateway logging stays off) and record it so the policy sentence stays true |
| L3.7 | Confirm support contact/email used in the policy and in both consoles |
| L3.8 | Decide the consent model: server-side timestamp (recommended, auditable) vs local-only flag |

### 3.3 RISKS / DEPENDENCIES / ORDERING

- **Biggest risk: a false sentence.** "We do not store your messages" is false today. Every claim must be traceable to the
  inventory table; re-verify after item 2 changes retention.
- **Store-form drift.** Play/Apple forms are versioned against a release; if the retention numbers change after submission,
  refile rather than shipping a mismatch.
- **Mental-health framing.** Chat about anxiety/grief is ordinary user content, but both stores ask health-adjacent
  questions. Do not declare or deny health-data use without the lead's explicit read of the current form wording.
- **Dependency order:** 2's retention decision → 3's copy → 1's deletion UI → store forms → submission. The policy page can
  be drafted in parallel with 1 and 2, but must not be published before their numbers are final.
- **Sensitive-to-user language.** Avoid implying confidentiality like a pastor or a confessional. The existing guardrail
  docs already forbid impersonation; the disclosure copy must match that tone.
- **Crisis declaration path.** Google Play may require a declaration for apps discussing self-harm/suicide. Flag for the
  lead; no conclusion asserted here.

### 3.4 Definition of done — item 3

- [ ] Data inventory and processor list in this document re-verified against `index.ts`/`gemini.ts` after items 1–2 land.
- [ ] Gemini billing tier recorded with date and terms URL; no policy sentence contradicts it.
- [ ] `POST /v1/consent` + `consentAcceptedAt` in profile; idempotent and isolated by tests.
- [ ] Notice gate blocks the shell until accepted; "not a pastor/doctor" text present; no invented hotline numbers.
- [ ] Profile shows policy link, summary, and both delete actions.
- [ ] Store-form mapping table produced for both consoles (lead fills the consoles).
- [ ] Policy + deletion pages live at stable URLs; `PRIVACY_POLICY_URL` wired.
- [ ] Draft copy explicitly marked DRAFT everywhere it is stored; review recorded.
- [ ] Zero analytics/advertising SDKs added in this batch (or the disclosure updated if one is).

---

## 4. iOS device sign-in

### 4.1 LOCAL IMPLEMENTATION

**Provider decision (recommendation).** Apple sign-in must exist before App Store submission while Google is offered:
Apple's guideline 4.8 requires an equivalent privacy-preserving login option when other third-party social logins are
present. TestFlight beta review is lighter, but the capability, the Firebase provider and the Service ID are prerequisites
either way. Recommendation: **keep the existing `signInWithProvider(AppleAuthProvider())` web flow** for the beta (zero new
dependencies, already behind `ENABLE_APPLE_SIGN_IN`) and record "native `sign_in_with_apple` + `OAuthProvider('apple.com')`"
as a post-beta UX improvement. Confirm the current 4.8 wording at submission — this is a policy requirement, not a legal
opinion.

**What can be prepared locally (no console, no signing):**

1. **Config plumbing audit** — `mobile/tool/configure_firebase_beta.py` already writes
   `ios/Flutter/FirebaseBeta.xcconfig` with `GOOGLE_REVERSED_CLIENT_ID`, and `Debug.xcconfig`/`Release.xcconfig` already
   `#include?` it. Verify (already true in the snapshot) that this chain still resolves when `--ios` is passed, and add a
   comment documenting that `Info.plist` consumes `$(GOOGLE_REVERSED_CLIENT_ID)` as a URL scheme. No functional change needed.
2. **Add `GIDClientID`** to `Info.plist` (`<key>GIDClientID</key><string>$(GOOGLE_IOS_CLIENT_ID)</string>`) plus the
   matching xcconfig variable, so the Google SDK has a plist-level client id as a fallback to the Dart `clientId:` argument
   already passed in `auth_gate.dart`. Add `$(GOOGLE_IOS_CLIENT_ID) = ` to the generated xcconfig writer.
3. **Apple flow hardening in `auth_gate.dart`**: `signInWithProvider(AppleAuthProvider())` can throw
   `FirebaseAuthException` codes `web-context-canceled`, `account-exists-with-different-credential` and
   `operation-not-allowed`. Map them to the existing `_error` string instead of the generic catch, so a misconfigured
   Service ID does not look like a network failure. Also show the Apple button when `ENABLE_APPLE_SIGN_IN` is set even if
   the platform check changes — keep the `Platform.isIOS` guard as-is for the beta.
4. **ATS**: no change required for production (`https://christian-companion-api.habitpause.workers.dev`) or for the Firebase
   auth handler domain. Only if a device is pointed at a local `http://` Worker during testing, add
   `NSAllowsLocalNetworking` (**not** `NSAllowsArbitraryLoads`) to a debug-only configuration. Do not add a blanket ATS
   exception; it is a review flag.
5. **Signing prep that does not require a team**: keep `CODE_SIGN_STYLE = Automatic`; add a documented placeholder
   `DEVELOPMENT_TEAM` note in `mobile/README.md` (do not hard-code a team id into `project.pbxproj`). Confirm the
   deployment target and that SPM plugin registration (`ios/Flutter/ephemeral/.../FlutterGeneratedPluginSwiftPackage`) is
   intact; there is no Podfile in use.
6. **Docs**: extend `mobile/README.md` iOS section into a numbered device path (bundle id → Firebase iOS app → plist →
   `configure_firebase_beta.py --ios --apple` → Xcode team → capability → device trust → `flutter run`), and add the
   TestFlight path as a separate short section that is explicitly **not** part of this batch.
7. **Local verification possible without consoles**: `flutter analyze`, `flutter test`, `plutil -lint ios/Runner/Info.plist`,
   `python3 tool/configure_firebase_beta.py --ios <synthetic plist>` (the helper is already exercised with synthetic inputs
   in `HANDOFF.md`), and a `xcodebuild -showBuildSettings` read to prove the xcconfig chain and bundle id. A simulator
   build can be attempted but proves nothing about Google/Apple sign-in (no provider session).

**Handler/capability facts to encode in the README** (accurate as of the snapshot; re-verify in the console):

- Sign in with Apple capability must be enabled on the **App ID** in the Apple Developer portal and on the **Runner
  target** in Xcode (Signing & Capabilities). Automatic signing regenerates the profile; this needs a paid team.
- The Firebase **Apple provider** needs: Service ID (`com.niyatway.biblecompanion.services` style),
  Apple Team ID, Key ID, and the `.p8` private key, plus the Service ID's return URL
  `https://<firebase-project>.firebaseapp.com/__/auth/handler` and its allowed domain — this is what makes
  `AppleAuthProvider`'s web flow work.
- Firebase iOS app registration must use the **same** bundle id as `PRODUCT_BUNDLE_IDENTIFIER`
  (`com.niyatway.biblecompanion`), and the generated plist (`mobile/ios/Runner/GoogleService-Info.plist`) must be fed through the config helper, never
  added to the target directly (the helper's docstring and README already say this).
- Google on iOS: the plist's `CLIENT_ID` / `REVERSED_CLIENT_ID` become `GOOGLE_IOS_CLIENT_ID` / the URL scheme.
  `serverClientId` stays the **web** client id (`GOOGLE_WEB_CLIENT_ID`) because the Firebase ID token comes from the
  Web/Firebase client. Both are already passed in `auth_gate.dart`.
- Do not register the Apple provider or a TestFlight record against temporary development identifiers; use `com.niyatway.biblecompanion`.

### 4.2 LEAD DECISIONS (console / signing — out of local scope)

| # | Lead must |
| --- | --- |
| L4.1 | Apple Developer Program membership (paid) + Team ID; add `DEVELOPMENT_TEAM` via Xcode signing UI |
| L4.2 | Final bundle id / application id for both platforms, then re-register Firebase apps and regenerate both client configs |
| L4.3 | Enable **Sign in with Apple** on the App ID and the Runner capability |
| L4.4 | Create the Apple **Service ID** + `.p8` key, enable the Apple provider in Firebase with Team ID/Key ID/Service ID/return URL |
| L4.5 | Register the iOS app in Firebase, enable Google, download `GoogleService-Info.plist`, run the helper with `--ios --apple` |
| L4.6 | Physical iOS device or TestFlight group; device trust and (if needed) a provisioning profile for the capability |
| L4.7 | TestFlight path: App Store Connect app record, export compliance (HTTPS-only), privacy policy URL, beta review, tester groups |
| L4.8 | Decide Apple-only vs Google+Apple for the first iOS beta, given 4.8 |
| L4.9 | Confirm whether the App Store *privacy* answers must also cover the Apple relay-email/name case (we store only an optional display name) |

### 4.3 RISKS / DEPENDENCIES / ORDERING

- **iOS has never been built on a device.** The snapshot shows no Podfile (SPM path), no `DEVELOPMENT_TEAM`, and only
  `plutil` syntax verification. Treat "iOS debug build succeeds" as an unknown, not a given; the first device build is a
  gate of its own.
- **Apple web flow depends on the Firebase auth handler domain** and on the Service ID return URL matching exactly. A
  mismatch fails as `operation-not-allowed` / `web-context-canceled`, which looks like a network bug.
- **Temporary ids are a hard blocker.** Apple capability, Service ID, TestFlight and store records all key off the bundle id;
  do them once, after L4.2.
- **Bundle-id change invalidates Google iOS client, URL scheme, and any installed build's keychain state.** Sequence:
  final ids first, then all provider registration, then device test.
- **Firebase UID stability.** `MEMORY.md` already warns that D1 is keyed by Firebase UID; switching projects/bundle ids
  creates new UIDs and therefore new empty data. Decide whether the iOS beta starts clean or needs a mapping.
- **Ordering:** final ids (L4.2) → Firebase iOS app + Google enablement (L4.5) → Apple membership/capability/Service ID
  (L4.1/L4.3/L4.4) → local config + `flutter build ios` (local) → device sign-in → TestFlight (lead).
- **Dependency on item 3:** the privacy policy URL is required for both TestFlight/App Store submission; do not start iOS
  submission before the policy page exists.

### 4.4 Definition of done — item 4

- [ ] `Info.plist` consumes `GIDClientID` from xcconfig; `configure_firebase_beta.py --ios --apple` writes both
      `GOOGLE_REVERSED_CLIENT_ID` and `GOOGLE_IOS_CLIENT_ID` without printing values.
- [ ] `plutil -lint` clean, `flutter analyze` and `flutter test` clean after the `auth_gate.dart` error-mapping change.
- [ ] `xcodebuild -showBuildSettings` shows the expected bundle id and the FirebaseBeta xcconfig in the chain.
- [ ] No blanket ATS exception; no Podfile introduced; SPM plugin registration intact.
- [ ] README documents the device path and the (separate, later) TestFlight path with the exact console steps and the
      return-URL requirement.
- [ ] (Lead) Apple capability + Service ID + Firebase Apple provider verified with a real device sign-in.
- [ ] (Lead) Google iOS device sign-in verified; a verified ID token reaches `GET /v1/profile` from the device.
- [ ] (Lead) TestFlight build installable by at least one external tester with privacy policy URL present.

---

## 5. Sequencing

| Step | Work | Local now? | Gated by | Blocks |
| --- | --- | --- | --- | --- |
| S1 | `0002` migration (indexes + `consent_accepted_at`) | ✅ | — | S2, S4, S6 |
| S2 | `DELETE /v1/account` + cascade tests | ✅ | Parallel hardening handout merged | S9 store forms |
| S3 | `DELETE /v1/chat/history` + memory routes | ✅ | S1, S2 (same files) | S9 |
| S4 | `scheduled` refactor + retention sweep + cron config | ✅ | S1, S3 (module shape) | S5 copy |
| S5 | Retention decision (30/90/indefinite) | ❌ | L2.1 | S6, S7 |
| S6 | `POST /v1/consent` + notice gate + Profile privacy section | ✅ | S5, `url_launcher` approval (L3.5) | S8 |
| S7 | Draft policy copy → reviewed text | 🟡 draft locally | S5, L3.1 billing tier, L3.3 review | S8, S10 |
| S8 | Publish policy + deletion pages | ❌ | S7, L3.2 | S10, S11 |
| S9 | Store data-safety / privacy forms | ❌ | S2, S5, S7 | Submission |
| S10 | iOS local prep (`GIDClientID`, error mapping, README) | ✅ (parallel with S1–S4) | — | Device test |
| S11 | Final bundle ids + Firebase iOS/Apple registration | ❌ | L4.2, L4.1, L4.3, L4.4 | Device test, TestFlight |
| S12 | iOS device sign-in, then TestFlight | ❌ | S8, S11 | Beta iOS |

Parallel tracks: **(A)** backend items 1–2 (same files, one author at a time) · **(B)** privacy copy drafting from S5 onward ·
**(C)** iOS local prep immediately. Deploy is a single gate after (A) so the lead validates one Worker version.

---

## 6. Do not start until

1. **Parallel hardening handout reviewed and deployed as needed** — it landed locally and owns `backend/src/index.ts`, `gemini.ts` and both route/gemini test files. Re-baseline before editing those files.
2. **Firebase apps registered** for `com.niyatway.biblecompanion` (Android + iOS); otherwise Firebase registrations, Apple
   Service IDs, URL schemes and store records all get done twice.
3. **Apple Developer Program membership + Team ID** available (paid account required for Sign in with Apple capability and
   TestFlight).
4. **Gemini key billing tier recorded** (free vs paid) with date and terms URL — no provider-data-use sentence may ship first.
5. **Retention numbers approved** — the policy, the in-app sentence and the cron must agree.
6. **Privacy policy + account-deletion URLs live** (needed for both consoles, TestFlight and App Store Connect).
7. **Deletion copy reviewed** (pastoral + policy reviewer) and the crisis-language decision recorded — no invented numbers.
8. **A signed-in device test session available** with a disposable account; live deletion and retention deletion cannot be
   proven from unit tests alone.
9. **R2 decision unchanged**: R2 stays inactive, so account deletion must not claim to remove stored media objects. If R2 is
   activated first, revisit item 1 before shipping.

---

## 7. Decisions made in this draft (override freely)

1. `DELETE /v1/account` returns **204 always**, no body, no 404 — idempotency chosen over diagnostics.
2. Client deletion order is **reauth-if-stale → server delete → Firebase delete**, accepting the "Firebase sign-in record
   may remain if the user abandons reauth" edge in exchange for never orphaning stored data.
3. Item 2 recommendation is **Option C**: retention + delete-all now, read-back spec'd and UI deferred out of the free beta.
4. Retention defaults proposed: **chat 30 days / memories 90 days / prayers indefinite / usage 90 days**, cron at 03:00 UTC.
5. Consent is stored **server-side** (`users.consent_accepted_at`) via `POST /v1/consent` rather than a local flag.
6. Privacy link uses **`url_launcher`** (small new dependency) so the store-mandated link is a real external URL.
7. Apple sign-in keeps the existing **Firebase web flow** for the beta; native `sign_in_with_apple` is deferred.
8. No hotline numbers are introduced anywhere; crisis text keeps the existing "local emergency services" phrasing.
9. Memory list/delete routes are treated as a small **sibling deliverable** of item 2 rather than a separate batch.
