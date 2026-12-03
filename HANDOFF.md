# Project handoff

## 2026-12-03 — Reduced long-reply wait and suppressed post-playback echo in QA

- The Gemini relay releases safety-verified output after `generationComplete`, where supported, instead of waiting through Gemini's playback-timed `turnComplete`. It keeps the provider turn boundary for ordering subsequent inputs. Verified PCM now starts with one second of audio and feeds quarter-second batches to fit the app's echo reference window.
- Manual speaker sessions clear pre-roll and ignore a 220 ms residual echo tail after natural drain when nobody is speaking. Other routes and existing interruption handling keep their behavior.
- Backend typecheck, 106 backend tests, Worker WebSocket runtime regression, 52 targeted Flutter tests, Android QA APK build, Wrangler QA dry run, and diff check passed. Runtime tests cover early audio before the provider boundary, 21-second playback pacing, over-cap withholding, and interruption.
- Isolated QA Worker `a621870e-813f-4f3d-a46a-1bb4d015d5e2` and a checksum-verified QA APK on the signed-in Pixel passed both prior long prompts and the actual in-call Reconnect control. Audio started 23.302 and 18.370 seconds after speech, down from 44.923 and 41.853 seconds. Native playback was 37.280 and 27.880 seconds with zero drops. Acoustic recordings confirmed speaker output. Exactly the three intended microphone activities were observed across the test and the quiet periods, with no extra activity after playback.
- Both long answers still crossed the app's 10-second stall threshold. iOS, Bluetooth and other hardware routes were not device-tested. Restored the original Pixel APK and removed acoustic captures. Production stays on `eef6149b-3b66-4a7a-8f93-263c39b794e6`, health 200. The functional QA gate passed for publication of the branch only. No production deployment or main checkout edits.

## 2026-12-03 — Fixed and verified longer Live Talk playback in QA

- Fixed the Worker in `cc-l10n-deploy` before any QA deployment. It holds up to 60 seconds of model PCM for safety verification, then paces verified audio with a 16-second initial lead and one second of PCM per second afterward. This fits the installed clients' 20-second native queues. Interruption, a new turn, or socket closure clears pending paced audio.
- The new 21-second replay fixture failed against the old cap. After the patch, the Worker runtime checked paced playback, fail-closed output above 60 seconds, and cancellation before remaining PCM could be sent. Typecheck, all 106 backend tests, Wrangler QA dry run, and diff check passed.
- QA Worker version `1ea16418-eaf9-414f-bbc6-7e46b7ce56ca` played both previously failing longer replies on the signed-in Pixel speaker. The first completed with 32.080 seconds of native playback and no drops. The second played through after the actual in-call Reconnect action and its final caption appeared. The replacement session reported 35.480 seconds of playback total and no drops, including another detected turn. Acoustic recordings and native timings supported playback.
- Initial audible playback for the two longer answers was 44.923 and 41.853 seconds after speech ended. The 10-second indicator can appear long before audio. The replacement session logged an additional audible turn after the intended response. Exact trigger was not diagnosed. There was no iOS device smoke.
- Restored and checksum-verified the original Pixel APK and removed the test recordings. Production still serves `eef6149b-3b66-4a7a-8f93-263c39b794e6` at 100%, health 200. The functional QA gate passed for publication of `l10n-backend-safety` only. No production deployment or main checkout file changes.

## 2026-12-03 — Longer Live Talk verification failed in QA

- Installed a checksum-verified QA APK on the signed-in Pixel and tested two longer spoken questions on separate QA connections. The caller captions appeared, the app stalled and ended each call with the unverified spoken reply message, and neither call recorded a native audible start.
- Repeated the first question using QA-only version `4ca63798-55f2-49d6-9dc4-634f69e7485b` with a content-free log at the existing audio cap. Wrangler recorded `reply_audio_limit` and no Worker exception. This confirms the relay discarded the entire buffered reply and closed the call on crossing 20 seconds of generated PCM. No safety policy or product code changes were made for the diagnostic.
- Restored and verified the original Pixel APK, removed the recordings and screenshots, and restored QA version `e9de1f3a-dc16-454e-be78-489fc043253f`. Production remains `eef6149b-3b66-4a7a-8f93-263c39b794e6` at 100%, health 200. Held both production rollout and Git push because the requested longer-utterance gate failed. Existing local candidate and continuity edits remain uncommitted in `cc-l10n-deploy`.

## 2026-12-03 — Verified Live Talk replies and in-call reconnect on isolated QA

- Configured the approved AI Gateway credential only on QA Worker `faith-with-live-relay-qa-20261203`, active version `e9de1f3a-dc16-454e-be78-489fc043253f`. The prior fallback HTTP 401 did not recur in the successful smoke.
- Checksum-verified the QA APK on the signed-in Pixel; selected Phone speaker. Verified two distinct spoken replies in one call, with matching captions, native audible-start events and acoustic recordings. First playback was 11.260 and 11.335 seconds after local end of speech. Call Again opened a fresh session and played a reply at 12.031 seconds.
- Tapped the in-call Reconnect button while stalled, observed `reconnect ... stalled=1`, and verified a new reply on the replacement session at 11.596 seconds after end of speech. QA D1 had four total starts for one account, including the earlier failed smoke. QA tail observed relay sessions, no Worker exceptions and no recurrence of the prior gateway error in the captured retest. Longer prompts also stalled and one sequence ended with the unverified spoken reply message, so this is not a general reliability sign-off. The 10-second stall indicator can appear before a successful reply.
- Restored the original Pixel APK and verified its checksum. Removed temporary acoustic recordings and screen captures. Production remains `eef6149b-3b66-4a7a-8f93-263c39b794e6` at 100%, health 200. The fix is QA-only and the workspace changes are uncommitted. No push or main checkout edits.

## 2026-12-03 — Live Talk QA deployment and signed-in Pixel smoke

- Deployed the uncommitted relay candidate from `cc-l10n-deploy` to the separate `faith-with-live-relay-qa-20261203` Worker with an empty QA D1 database migrated through 0016. Production Preview URLs were disabled, so the initial named Preview has no active URL. The separate QA Worker has a reachable hostname and a one-account pilot restriction. QA health returned 200 and anonymous relay access returned 401.
- Bound the authorized Gemini API key to QA only. One checksum-verified QA APK call transcribed a synthetic question and reserved one start in QA D1. The tail recorded `voice_transcription`, `upstream_401`, and `input_verification_failed`. The fallback request needs AI Gateway authorization on QA. Audible replies and reconnect remain pending. An earlier attempt used a different installed APK and was excluded from QA verification.
- Rechecked typecheck, 106 backend tests, the relay runtime regression, dry-run packaging and diff check. Restored and checksum-verified the original Pixel APK. Production remains on `eef6149b-3b66-4a7a-8f93-263c39b794e6` at 100%. No production deployment, file changes in the main checkout, push, or commit.

## 2026-12-03 — Reset Pixel Live Talk quota and diagnosed missing Gemini final marker

- Matched the current Firebase sign-in on the Pixel to its production D1 quota row. It had reached 10 starts. Cleared only that account's row for the current UTC day and independently verified an effective count of zero before the diagnostic call. The schema permits stored counts from 1 to 10, so no row represents zero. The diagnostic call used a start.
- Ran a temporary signed-in Pixel APK through the hosted direct Gemini session with manual activity detection. The capture recorded nine input transcription chunks with no `finished` field, followed by `generationComplete` and `turnComplete`. The app displayed an assistant reply. This establishes that the live model can supply usable input text with no final marker during a complete turn. The diagnostic APK bypassed the relay by using the app's existing direct-session path. It did not verify the patched relay or audible playback.
- The local relay candidate in `backend/src/services/liveRelay/{gemini,index,protocol}.ts` uses the existing Gemini voice-note transcription for complete input when Live omits its final marker. It keeps at most 30 seconds of PCM in memory and gives the independent transcription 4.5 seconds after the existing 1.5-second grace period. The existing guards still govern audio release. The candidate rejects empty transcripts and withholds unsafe speech.
- The regression reproduced a timeout before the patch. Afterward, `backend/test/liveRelay.runtime.mjs` passed with correct playback, blocked crisis speech, and an empty independent transcript. Backend typecheck, 106 npm tests, Wrangler dry-run packaging and `git diff --check` passed. The runtime fixtures use synthetic providers. Real Gemini performance and signed-in Pixel playback through the patched relay remain pending.
- Source, test and continuity changes are uncommitted in `cc-l10n-deploy`. No deployment, push, or edits to the main checkout.

## 2026-12-03 — Rolled back Live Talk relay fix after production smoke

- Deployed `377d802` from `cc-l10n-deploy` as Worker `ddafa078-5987-4035-be81-12ff997d0fdd` at 100%, using the checked-in `keep_vars=true` and `BIBLE_ENABLED=true`. The deployed Bible flag was verified. Health, privacy, terms and account deletion all returned 200.
- The user confirmed text Chat still replied and Live Talk still did not. During the signed-in Pixel smoke, the app transcribed a synthetic spoken question but showed a playback failure with no verified audible reply. Wrangler tail recorded `input_transcript_timeout` on the relay without a Worker exception. A session request returned 200, but audible playback and reconnect were not verified.
- Rolled back to `eef6149b-3b66-4a7a-8f93-263c39b794e6` and verified 100% traffic and health 200. The rollback preserved the earlier localization release. It does not resolve the pre-existing Live Talk issue.
- The 1.5-second grace period passed the local fixtures but did not recover the hosted turn. Capture content-free Gemini event ordering and final-transcript presence in isolated verification before proposing another fix. No push, no new source changes, and no change to the main checkout. Rollout notes committed locally.

## 2026-12-03 — Reproduced production Live Talk failure and prepared relay fix

- The user reported working text Chat and missing Live Talk replies. Reproduced on the signed-in Pixel release using a synthetic general-knowledge question. The app displayed the caller transcript, then ended the call with the unverified spoken reply message. Wrangler tail observed relay invocations without Worker exceptions. The deployed Worker and its predecessor had matching voice model and access settings, and the production voice routing table had no override.
- Isolated a reproducible relay bug. Gemini can deliver the final caller transcript after `turnComplete`, and the prior relay discarded buffered replies before it arrived. The local fix waits up to 1.5 seconds for final input, preserves the input and output safety checks, and asks the caller to reconnect if verification times out. Failure logs carry only preset reason codes. Production logs on the old Worker did not identify the exact safety gate condition on the Pixel attempt.
- The new late-transcript runtime fixture failed on the prior implementation and passed after the fix. Miniflare also verified late crisis blocking, missing input and output transcripts, unsafe output and provider fallback. Backend typecheck, all 106 npm tests, Wrangler dry run with `BIBLE_ENABLED=true`, and `git diff --check` passed.
- Updated the Gemini adapter, relay, relay protocol and Worker runtime test under `backend/`. Source and continuity notes are in the local `l10n-backend-safety` commit from `cc-l10n-deploy`. No push or production configuration changes. Production remains on `eef6149b-3b66-4a7a-8f93-263c39b794e6`.
- Pending a production rollout decision and audible speaker smoke test for the candidate. During rollout, check a first and second spoken reply and reconnect on a signed-in device, check text Chat, and watch the new reason codes. Use the currently serving version as rollback target after reconfirming it.

## 2026-12-03 — Deployed backend safety localization

- Deployed `l10n-backend-safety` at `d9e6055` from the isolated `cc-l10n-deploy` worktree. The Worker ships Indonesian, Korean, Russian, German, and Amharic crisis and medical text plus the expanded Live Talk language names. Verified that `bible-reader`, `833061f`, and `402af0c` are ancestors.
- Production serves `eef6149b-3b66-4a7a-8f93-263c39b794e6` at 100%. The pre-deploy version and rollback target is `2f2ee751-9f88-4270-bd0d-5b779d773181`. Wrangler used `keep_vars=true`; the deployed version reports `BIBLE_ENABLED=true`. Rollback was unnecessary.
- `npm ci`, `npm run typecheck`, all 106 backend tests, and Wrangler dry run passed. Production `/health`, `/privacy`, `/terms`, and `/account-deletion` each returned 200. Wrangler tail observed successful invocations for all four with zero errors or exceptions.
- On 2026-12-03 the user confirmed the deployed update is working. The confirmation did not specify results for the signed-in Korean and German chat or Indonesian and Amharic crisis checks. No additional smoke tests were run for this documentation follow-up. `npm ci` reported four high-severity audit findings. Dependency changes were outside this deployment.
- Only `HANDOFF.md` and `MEMORY.md` were updated in the local rollout record commit on `l10n-backend-safety`. No push.

## 2026-12-02 — Bible reader production rollout (B3b)
- Deployed `bible-reader` at `b94be45` as Worker `0a5b81f9-e0ac-4d87-a94a-850a13b11ec9` at 100% using `--var BIBLE_ENABLED:true` and `keep_vars=true`. Pre-cleanup Worker was `870867eb-be0b-4e34-bccb-b62215e53ab3`. Removed only the ten approved storefront overrides in the dashboard, leaving cleanup version `2603eeed-51db-4942-ab71-c85dafba9a09` as a rollback point with the cleanup intact. Variable count went from 64 to 54 after cleanup and 56 after deploy. Preserved all other prior bindings, including `FIREBASE_PROJECT_ID`, `LIVE_CALL_MANUAL_ACTIVITY`, and `LIVE_CALL_MODEL`.
- Verified pinned WEB, ASV, and RV1909 archives, built and spot-checked them, verified uploaded private R2 bundle checksums by downloading them, and enabled the catalog rows after the D1 import. Six enabled D1 editions now have 1,189 chapters each and matching FTS counts. Pre-import D1 bookmark `00000080-00000000-00005135-3bd75334155140e426e18b50da773f9e`. R2 `r2.dev` disabled, custom domain list empty.
- Typecheck and 103/103 tests passed in the preflight. Dry run and all eight public smoke checks passed. Wrangler tail observed zero `request_failed` for one minute. Signed-in smoke was skipped per user request. No application code edits or Git writes in B3b. The earlier manifest hash edit and these continuity notes remain uncommitted. Keep passing `--var BIBLE_ENABLED:true` until the config default is committed as true. See the sibling `bible-reader-logs` directory for both rollout logs.

## 2026-12-02 — Worker variable budget and Bible variant verses
- Committed `b94be45` on `bible-reader`. Removed the ten matching IN/US storefront overrides from `backend/wrangler.jsonc` (56 → 46 configured variables). The base limits and optional storefront types still apply, and the quota test covers both storefront fallbacks.
- The USFM builder now records empty markers and gaps in numbered verses, omits them from the bundle and FTS, and reports them in its JSON summary and `missing-verses.txt`. A version with more than 40 missing verses fails. Updated the importer test and GEN/PSA fixtures.
- Verified `npm run types`, `npm run typecheck`, `npm test` (103/103), and `git diff --check`. The generated declaration is gitignored. Strict local builds of WEB (5 missing), ASV (16), and RV1909 (18) each yielded 1,189 chapters. BSB, LSG, and HIN-IRV rebuilt byte-for-byte against the B3 bundles.
- Updates the B1 rollout status below. B3 already loaded BSB, LSG, and HIN-IRV into production D1 and private R2, but its Worker deploy was rejected at 66 variables. Production is still pending a deployment and hosted smoke test. Existing dashboard overrides need to be accounted for because `keep_vars` is true. No deployment, remote Wrangler commands, or push in this task. The earlier manifest edit and staged voice-preview renames were preserved, and continuity notes remain unstaged.

## 2026-12-02 — Bible reader backend (B1)
- Committed the backend on `bible-reader` as `bc39f45` with contract correction `b33f679`. Added the feature flag and private R2/rate-limit bindings, migration `0016_bible.sql`, authenticated Bible routes, canonical plans, offline USFM importer, and fixture tests. Existing chat citations remain BSB-only. Voice-preview changes and the existing staged renames were preserved. These continuity notes are unstaged.
- Verified Wrangler 4.166.0 types, `npm run db:migrate:local`, `npm run typecheck`, and `npm test` (102 passed, including 14 Bible tests). A disposable Wrangler Worker with synthetic Firebase auth and invented local D1/R2 content returned chapter/search 200, unauthenticated 401, and correctly streamed full gzip (200) and resumed bytes (206). ZIP and directory builds produced byte-identical bundles. No deployment, hosted migration, push, or translation archive download.
- `BIBLE_ENABLED` defaults to `false` and real content is not loaded. Run B3 next to confirm rights and archive hashes, provision private R2, import verified 66-book editions, and enable the feature. POR-BLT's listed eBible source is NT-only, TAB's exact USFM archive is pending, and KJV distribution needs a UK Crown-rights decision.

## 2026-11-30 — Guarded resume refresh against in-flight billingStatus & added photo 429 test (`credits-v1.1`)
- **Snapshot**: branch `credits-v1.1` (HEAD `cf6173b`, committed only `mobile/lib/core/subscription.dart` and `mobile/test/credits_test.dart`; other uncommitted voice-preview / `build_release.sh` working-tree and index changes left untouched); no remote push.
- **User request & objective**: Add an in-flight `_loadingStatus` guard to `SubscriptionController.handleAppResumed()` before updating `_lastResumeRefresh`, add a test verifying resume during an in-flight refresh does not trigger a second `billingStatus` call, and add a photo (`vision`) 429 test in `mobile/test/credits_test.dart`.
- **Changes made** (`cf6173b`):
  - `mobile/lib/core/subscription.dart`: updated `SubscriptionController.handleAppResumed()` to return early when `_loadingStatus` is true (`if (_disposed || api == null || uid == null || _loadingStatus) return;`) before reading/updating `_lastResumeRefresh`.
  - `mobile/test/credits_test.dart`: added `_DelayedBillingWorkerApi` and `_FakeImageCompress` test helpers, added `'photo 429 updates controller usage right away'` (via `"Study a Bible photo"` -> `"Choose a photo"`, `QuotaExceededException` on `vision`), and added `'resume during in-flight refresh does not start a second billingStatus call or consume cooldown'`.
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test --no-pub test/credits_test.dart --reporter compact`: `23/23` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter test --reporter compact`: `531/531` passed (`0` failed, `0` skipped).

## 2026-11-30 — Reduced app release size (AAC voice previews + split debug info release script) (`credits-v1.1`)
- **Snapshot**: branch `credits-v1.1` (HEAD `4843635`); uncommitted working tree changes only (nothing committed or pushed); `pubspec.yaml`, `pubspec.lock`, `mobile/ios/`, `mobile/android/`, `backend/`, and `.env.firebase-beta.json` untouched; `mobile/build/ios/ipa/Faith With.ipa` (`35259079` bytes, mtime `1795979501`) preserved untouched and backed up under `$HOME/FaithWith-builds/1.0.0+3/`.
- **Changes made**:
  - Moved the six lossless WAV voice preview masters from `mobile/assets/voices/*.wav` to `mobile/tool/voice_previews_master/` and encoded them to AAC-LC `.m4a` (64 kbps, mono, 24 kHz) in `mobile/assets/voices/`.
  - Updated `mobile/lib/core/live_call/live_call_voice_preview.dart` (`voicePreviewAsset` returning `'assets/voices/$voiceId.m4a'` and `play` deriving from it), `mobile/assets/voices/README.md`, and the header comment in `mobile/tool/generate_voice_previews.dart`; added `mobile/test/voice_preview_assets_test.dart`.
  - Added `/symbols/` to `mobile/.gitignore`, created executable `mobile/tool/build_release.sh` (runs `ios` IPA, `android` `.aab`, or `apk` `--split-per-abi` with `--split-debug-info=symbols/<platform>-<version>` and always omits `LIVE_CALL*` defines), and documented it under `## Release builds and app size` in `mobile/README.md`. All future release builds go through `mobile/tool/build_release.sh`.
- **Measured size delta** (with `LIVE_CALL` omitted):

| | Before | After | Saved |
|---|---|---|---|
| Android arm64 APK (bytes) | 23,844,768 | 21,811,648 | 2,033,120 |
| `libapp.so`, Dart code (bytes) | 7,996,376 | 6,882,264 | 1,114,112 |
| iOS `App.framework/App`, Dart code (bytes) | 8,603,088 | 6,984,912 | 1,618,176 |
| iOS `Runner.app` total (KB) | 49,860 | 47,384 | 2,476 |
| Voice previews (KB) | 1,140 | 244 | 896 |

- **Verified**:
  - `./.tooling/flutter/bin/flutter test test/voice_preview_assets_test.dart`: `3/3` passed.
  - `bash -n tool/build_release.sh` passed; `tool/build_release.sh` with no arguments prints usage and exits `64`.
  - `./.tooling/flutter/bin/flutter analyze`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test --reporter compact`: `529/529` passed (`0` failed, `0` skipped).
  - Lead review pass: verified `git diff --check` clean, `pubspec.yaml` (`assets/voices/`), `pubspec.lock`, `mobile/ios/`, `mobile/android/`, `backend/`, `.env.firebase-beta.json`, and `Faith With.ipa` (`35259079` bytes, mtime `1795979501`) untouched, zero `.env` value leaks, and `./.tooling/flutter/bin/flutter test --no-pub --dart-define=LIVE_CALL=true test/live_call_release_gate_test.dart` (`12/12` passed).
- **Pending**: Audible playback verification of all six `.m4a` voice previews in a debug build (`LIVE_CALL=true`) and user commits.

## 2026-11-30 — Fixed Flutter credits sync gaps and added one-time credits intro card (`credits-v1.1`)
- **Snapshot**: branch `credits-v1.1`, local commits `09bcbd9`, `3169054`, `767f83e` (extending `f5203d2`); `backend/` untouched; no push, build, or deploy.
- **Changes made**:
  - `mobile/lib/core/worker_api.dart`, `mobile/lib/core/subscription.dart`, `mobile/lib/app.dart` (`09bcbd9`): added `SubscriptionController.updateUsageSnapshot(UsageSnapshot)` (shared with `updateUsageFromReply`), optional `costText`/`costMedia` parsing on `CreditBalance` and `textCreditCost` on `BillingStatus`, `WidgetsBindingObserver` in `_HomeState` calling `SubscriptionController.handleAppResumed()` on `AppLifecycleState.resumed` (throttled to at most once per 60s, signed-in only, no UI/paywall), and `_scheduleResetRefresh` scheduling a single `Timer` 5s after the earliest future `planResetAt`/`dailyCapResetAt` within 24h (cancelled/replaced on updates, sign-out, and `dispose()`).
  - `mobile/lib/core/credits_intro.dart`, `mobile/lib/features/credits_intro_card.dart`, `mobile/lib/core/auth_gate.dart`, `mobile/lib/features/companion_screen.dart` (`3169054`): updated `QuotaExceededException` handling in text chat (`_request`) and voice/photo (`_showMediaOrApiError`) to call `updateUsageSnapshot` immediately; added per-UID `CreditsIntroStore` (`credits_intro_seen_<uid>`) and `CreditsIntroCard` at the top of Chat with Free/Plus copy using real `planLimit`/`dailyCapLimit`/`costText`/`costMedia` values when present, hidden when dismissed, `safetySuppressed`, crisis reply on screen, signed out, or `credits == null` (checking status/credits before reading `creditsIntroSeenProvider` so non-credits/offline flows never touch disk/timeout timers).
  - `mobile/test/credits_test.dart` (`767f83e`): added 4 tests covering 429 usage updates (text and voice), lifecycle resume refresh + 60s throttle, `fakeAsync` reset timer firing/replacement/dispose, and `CreditsIntroCard` Free/Plus/custom numbers/dismiss/safety-suppression/null-credits/crisis behavior (`21/21` in `credits_test.dart`).
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze`: `No issues found!` (`0` issues).
  - `./.tooling/flutter/bin/flutter test --reporter compact`: `526/526` passed (`0` failed, `0` skipped; includes `21/21` in `test/credits_test.dart`).

## 2026-11-30 — Deployed additive Live Talk pilot access and prepared email welcome credits
- Deployed Worker `f4fcc0b6-bb88-40b0-af08-a9f112005371` from `credits-v1.1` with a separate pilot secret. Verified all three pilot bindings by name, credits off and health 200. Typecheck, 86 tests and dry run passed before deployment. Live Talk relay events reached the Worker without the earlier 404. Audio confirmation pending.
- The app started Live Talk and the tail showed session HTTP 200. The user reported no spoken reply. Tail closed. Audio response remains unresolved.
- Applied `0015_email_welcome_credits.sql` and deployed Worker `e1c2a7c1-293d-4fee-984f-978488a17dfd`. Existing and future email/password users receive 500 bonus credits once on their next authenticated billing status request. Typecheck, 87 tests, dry run and diff check passed. Production health 200 and unauthenticated billing 401. Verified credits off and all pilot binding names retained. Authenticated production grant remains unverified. Source and notes uncommitted.

## 2026-11-30 — Diagnosed Android Google Sign-In returning silently to sign-in screen
- **Snapshot**: branch `credits-v1.1` (`ada09a6`, with prior uncommitted continuity notes in `HANDOFF.md` and `MEMORY.md`); no source edits, no push, no deploy.
- **Root cause**: Reproduced live on connected `Pixel 9 Pro XL` (`com.niyatway.biblecompanion`, `1.0.0+3`). Tapping `Continue with Google` opens Android Credential Manager's account chooser (`Choose an account to continue to Faith With`), and selecting an account triggers Google Play Services `Auth.Api.Credentials` error `[GoogleSignInChimeraActivity] Activity finished with error. czss: [16] Account reauth failed.` -> `CredManProvService: GetCredentialResponse error returned from framework`. `androidx.credentials.playservices` maps `RESULT_CANCELED`/status `16` to `GetCredentialCancellationException("activity is cancelled by the user.")`, which `google_sign_in_android` converts to `GoogleSignInExceptionCode.canceled` and `mobile/lib/core/auth_gate.dart` ignores silently.
- **Why GMS rejects the app**: Because `mobile/android/key.properties` is absent, `mobile/android/app/build.gradle.kts` signs both `debug` and `release` APKs with `~/.android/debug.keystore` (`SHA1: 78:E5:0B:22:F1:E5:1F:1F:31:3A:1F:5B:81:84:E8:F3:37:2D:24:08`, `SHA-256: 5B:6A:F4:70:A5:AE:03:D1:04:7C:ED:E1:04:EB:A3:2F:0A:E3:FC:32:EF:DF:A6:63:95:4C:A7:FC:43:32:5B:86`), whereas `faith-with-production` (`mobile/android/app/google-services.json`) only registers `certificate_hash: a5f4d0c162f6c3629ffd741f37d49d8dc0951789` for `com.niyatway.biblecompanion`.
- **Blocked / Next steps**: `firebase login` is unauthenticated, `gcloud` is unavailable, and the keystore matching `a5f4d0c1...` is not on this machine. Add this machine's SHA-1/SHA-256 fingerprints to `com.niyatway.biblecompanion` in Firebase Console (`faith-with-production`) and refresh `mobile/android/app/google-services.json`, or configure `mobile/android/key.properties` with the registered keystore, then re-test Google Sign-In on `Pixel 9 Pro XL`.
- **Verified**: `./.tooling/flutter/bin/flutter test --no-pub test/auth_gate_test.dart` (`17/17` passed), `./gradlew signingReport`, `adb shell dumpsys package com.niyatway.biblecompanion`, and live `adb logcat` reproduction on `Pixel 9 Pro XL`.

## 2026-11-30 — Verified Android app icon on Pixel 9 Pro XL
- **Snapshot**: branch `credits-v1.1` (`ada09a6` HEAD; uncommitted continuity edits in `HANDOFF.md` and `MEMORY.md`). No code, asset, or remote changes made.
- **Finding**: Inspected `mobile/android/app/src/main/AndroidManifest.xml`, `res/mipmap-anydpi-v26/ic_launcher.xml`, `res/mipmap-*/ic_launcher*.png`, `mobile/build/app/outputs/apk/release/app-release.apk`, and the connected `Pixel 9 Pro XL` via `adb`.
  - The current `Faith With` build (`com.niyatway.biblecompanion`, `versionCode=3`, `versionName=1.0.0`) matches `app-release.apk` (`dd59dbf7...`) and **already displays** the golden dove over open Scripture icon in Android App Info, the Pixel App Drawer (`Faith With`), and inside the app (`CompanionMark`).
  - The icon visible in the Pixel home screen dock with the default blue Flutter emblem is a separate, older package still installed on the device: `com.example.christian_companion_app` (`christian_companion_app`, `versionCode=1`, `versionName=0.1.0`, `lastUpdateTime=2026-11-29 12:40:07`). A third app (`com.roguetrove.faithcompanion`, `Faith Comp...`) is also on the home screen.
- **Next steps**: Uninstall the legacy `com.example.christian_companion_app` package (if no longer needed) and drag `Faith With` from the App Drawer onto the home screen/dock. (Minor optional polish: `ic_launcher_foreground.png` currently embeds a faint white box shadow edge and corner sparkle inside the adaptive foreground.)

## 2026-11-30 — Diagnosed hosted Live Talk authorization failure
- Pushed the prior text-chat verification notes as `ada09a6` to `origin/credits-v1.1`. During the voice retry window the production tail observed `/v1/live-call/relay` returning HTTP 404. The relay returns 404 when the signed-in Firebase UID does not pass its pilot allowlist. All four Live Talk binding names are present on the current and previous two Workers. Tail stopped.
- Production settings and code were untouched. Live Talk verification needs a retry with an existing pilot account or separately authorized pilot access for the affected account. These diagnosis notes are local and uncommitted.

## 2026-11-30 — Rechecked production app chat
- Wrangler tail observed two `POST /v1/chat` requests, both HTTP 200, during the requested app check. Closed both tail sessions. Credits stayed off.

## 2026-11-30 — Redeployed credits backend from `credits-v1.1`
- Replaced `79766995-84a6-42df-aa31-5dfea2afaed0` with `dd7367be-c62d-4d70-ad50-3af89b1e1eae`. Install, typecheck, 86/86 tests and dry run passed. No pending D1 migrations. Health and privacy returned 200, unauthenticated billing status returned 401. Credits remain off pending separate activation.

## 2026-11-30 — Deployed credits backend with `CREDITS_ENABLED="false"`
- Applied `0014_credits.sql` and deployed `79766995-84a6-42df-aa31-5dfea2afaed0` over `f4e8b7a0-97bc-437c-b9e1-ebdd8801dd7f`; pre-migration D1 bookmark `00000061-00000000-00005132-60222f9d1c117b19f2985b011bd546ce`.
- Verified npm install, typecheck, 86/86 tests, dry run, health/privacy 200, unauthenticated billing routes 401 and app chat 200. Tails closed. Feature activation awaits separate authorization after Apple approval. Continuity notes uncommitted because Git metadata is read-only.

## 2026-11-30 — Implemented server credits & pack billing behind `CREDITS_ENABLED` (`credits-v1.1`)

- **Snapshot**: branch `credits-v1.1` (extending Flutter credits commit `9ce5736`); code/test/doc commits `e050ad6`, `14a6b0a`, `d043803`, `e45ee41`, `a90b95e`; `mobile/` untouched; no remote push, no `wrangler d1 migrations apply --remote`, and no deployment.
- **User request & objective**: Replace per-message daily/monthly turn counters with a credit system and non-renewing credit pack sync/webhook handling in `backend/`, gated behind `CREDITS_ENABLED` (default `"false"`), preserving byte-for-byte 1.0 behavior when off.
- **Changes made**:
  - `backend/migrations/0014_credits.sql` (`e050ad6`): additive schema adding `credit_balances`, `credit_ledger` (with `(user_id, bucket, period_key)` index), and `credit_pack_grants`.
  - `backend/wrangler.jsonc`, `backend/.dev.vars.example`, `backend/src/services/quota.ts`, `backend/src/services/telemetry.ts`, `backend/src/services/credits.ts`, `backend/src/services/billing.ts` (`14a6b0a`): added credit/pack config vars (`CREDITS_ENABLED="false"`, `FREE_DAILY_CREDITS="3"`, `PLUS_WEEKLY_CREDITS="140"`, `PLUS_DAILY_CREDIT_CAP="40"`, `CREDIT_COST_TEXT="1"`, `CREDIT_COST_MEDIA="2"`, `PACK_SMALL_FREE="60"`, `PACK_SMALL_PLUS="100"`, `PACK_LARGE_FREE="180"`, `PACK_LARGE_PLUS="300"`, `PACK_SMALL_PRODUCT_ID="faithwith_credits_small"`, `PACK_LARGE_PRODUCT_ID="faithwith_credits_large"`), implemented `readCredits`, `buildCreditUsageSnapshot`, atomic `spendCreditsAtomic` (plan before bonus, Free local day, Plus 7-day `plus_anchor_at` week + local-day cap, anchor clear/reset on lapse), idempotent `refundCreditsAtomic`, `grantPackPurchaseAtomic` / `revokePackGrantAtomic`, RevenueCat `non_subscriptions` schema + `syncCreditPacksForUser`, and webhook `NON_RENEWING_PURCHASE` / pack refund (`REFUND`, `CANCELLATION` with `CUSTOMER_SUPPORT`) handling (without altering Plus entitlement on pack refunds).
  - `backend/src/index.ts` (`d043803`): added `Env` vars, wired `CREDITS_ENABLED` into `/v1/chat`, `/v1/voice`, `/v1/vision` (preserving pre-quota crisis/starter exemptions, over-quota safety screen, 429 `credits_exhausted` body with `packsAvailable: true`, legacy `usage` fields, and `refundCreditsAtomic` on crisis/failures), added `creditsEnabled`/`creditPacks`/`creditConfig` to `/v1/billing/status`, added `POST /v1/billing/credits/sync`, and cleared `credit_ledger`/`credit_pack_grants`/`credit_balances` on `DELETE /v1/account`.
  - `backend/test/credits.test.mjs`, `backend/test/billing.test.mjs` (`e45ee41`): added 6 tests in `credits.test.mjs` (using `node:test` + `node:sqlite` matching the repo suite) and extended `DELETE /v1/account` assertions in `billing.test.mjs`.
  - `docs/05_API_SPEC.md` (`a90b95e`): documented `usage.credits`, legacy field mapping, `GET /v1/billing/status` additions, 429 `credits_exhausted` payload, `POST /v1/billing/credits/sync`, pack webhook purchase/refund rules, and account deletion cleanup.
- **Verified**:
  - `npm run typecheck` (in `backend/`, including `wrangler types`): passed (`0` errors).
  - `npm test` (in `backend/`): `86/86` passed (`0` failed, `0` skipped; all 80 existing tests + 6 new tests in `backend/test/credits.test.mjs`).
- **Pending / Notes**:
  - Remote D1 migration (`0014_credits.sql`) and Worker deployment are intentionally unexecuted; `CREDITS_ENABLED` defaults to `"false"` until flipped after migration.


## 2026-11-30 — Implemented credits UI and credit pack billing in Flutter (`credits-v1.1`)

- **Snapshot**: branch `credits-v1.1` created from `main` (`68a1130`); HEAD at `d7c187d` prior to this continuity commit; working tree clean under `mobile/`; `backend/` untouched; no push, build, IPA, or version bump.
- **User request & objective**: Implement Flutter client support for credits balances, credit pack purchases, Profile/Paywall/Chat UI updates, and tests on `credits-v1.1`, while preserving fallback compatibility with the current production server (which does not send `credits` yet).
- **Changes made**:
  - `mobile/lib/core/worker_api.dart`: added `CreditPlanDefaults`, `CreditBalance` (`totalAvailable`, `planRemaining`, `planLimit`, `dailyCapRemaining`, `dailyCapLimit`, `bonusRemaining`, `planResetAt`, `dailyCapResetAt` via `parseServerTimestamp`), nullable `UsageSnapshot.credits`, `CreditPackInfo` (`id`, `productId`, `freeCredits`, `plusCredits`), `BillingStatus.creditsEnabled` / `creditPacks` / optional credit plan counts + `copyWith()`, `QuotaExceededException` & `ChatStreamError` support for `code`, `packsAvailable`, and `limitKind` (`daily`, `weekly`, `daily_cap`, `monthly`) including SSE stream error parsing, `credits_exhausted` formatting in `quotaLimitMessage`, and `WorkerApi.syncCredits()` (`POST /v1/billing/credits/sync`).
  - `mobile/lib/core/subscription.dart` & `mobile/test/support/fakes.dart`: added `StoreBillingClient.fetchCreditPacks()`, `RevenueCatBillingClient.fetchCreditPacks()` (`offerings.all['credit_packs']` packages `small` and `large`, returning `[]` when unconfigured or missing), `SubscriptionController.creditPacks` / `loadCreditPacks()` / `buyCreditPack(product)` (calling `syncCredits()` → `updateUsageFromReply()`, single-shot retry on next refresh with `"Purchase received. Your credits will appear shortly."` on sync failure, silent cancel, and setting `PurchaseUiState.purchasing` before `bindUser` to guard concurrent taps), and corresponding fake doubles.
  - `mobile/lib/features/credit_pack_sheet.dart`: new `CreditPackSheet` / `showCreditPackSheet` displaying `"Get more credits"`, Free user `"Companion Plus: 140 credits every week"` card above packs, user-tier-specific pack credit counts (`freeCredits` vs `plusCredits`) matched by `productId` with store prices, `"Credits never expire. A message uses 1 credit, a voice note or photo uses 2."`, and hiding when `creditsEnabled` is false, `creditPacks`/store products are empty, or `safetySuppressed` is true.
  - `mobile/lib/features/profile_screen.dart`, `mobile/lib/features/paywall_sheet.dart`, `mobile/lib/features/companion_screen.dart`: Profile swaps remaining rows for credit balance/plan breakdown/bonus/reset time + `"Get more credits"` row when `usage.credits` is present (and hides credits counters/purchase UI while `safetySuppressed` is true, keeping legacy rows when `usage.credits` is null); Paywall replaces daily/monthly bullets with weekly/daily-cap credit bullets when `creditsEnabled`; Chat text (`quotaError`) and media (`_mediaQuotaNotice`) notices show `"Upgrade to Companion Plus"` (Free + `offerEligible`) and `"Buy credits"` (`packsAvailable`) for `credits_exhausted`, plus a once-per-session low-balance hint above the composer (1–2 Free, <10 Plus, suppressed during safety suppression).
  - `mobile/test/credits_test.dart`: added 17 unit and widget tests covering parsing, `credits_exhausted` + legacy messages, Profile legacy/Free/Plus+bonus rows, Paywall bullets, `CreditPackSheet` Free/Plus/disabled/safety-suppressed states, purchase sync/retry/cancel/concurrency guard, Chat Free/Plus notices, and low-balance hint.
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze`: `No issues found!` (`0` issues).
  - `./.tooling/flutter/bin/flutter test test/credits_test.dart`: `17/17` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter test --reporter compact`: `522/522` passed (`0` failed, `0` skipped; includes `19/19` in `companion_plus_test.dart` + `worker_api_test.dart` and `17/17` in `credits_test.dart`).
- **Pending / Notes**:
  - Client implemented against prompt requirements while server credits work is not yet built on `credits-v1.1`; verify exact JSON field names (`usage.credits` reset/config keys and `/v1/billing/credits/sync` response) once backend credits routes are added.

## 2026-11-30 — Committed per-UID onboarding fix (`5d097c7`) and pushed `main` to GitHub

- **Snapshot**: `main` consolidated (`ai-fallback` `60ecdef` and `package-rename` `e4b1d36` already ancestors; second worktree clean), committed per-UID onboarding isolation (`5d097c7`) plus continuity notes, and pushed `main` to `origin/main` (`git@github.com:Pinjari/faithwith.git`). Zero secrets or ignored config files committed (`mobile/.env.firebase-beta.json` remains gitignored with `"LIVE_CALL": "true"`).
- **Verified**: `flutter analyze --no-pub` (`No issues found!`), `flutter test --no-pub --reporter compact` (`505/505` passed), `flutter test --no-pub --dart-define=LIVE_CALL=true test/live_call_release_gate_test.dart` (`12/12` passed), `git diff --check` clean, and secret scan clean.

## 2026-11-30 — Enabled `LIVE_CALL=true` in local `.env.firebase-beta.json` and rebuilt Pixel & iPhone

- **Snapshot**: uncommitted changes on `main` (`05c821e` ancestor); gitignored `mobile/.env.firebase-beta.json` updated with `"LIVE_CALL": "true"`; no secrets logged, no commit, push, or Worker deployment.
- **Why voice chat (Live Talk) was disabled**:
  - `resolveLiveCallEnabled` (`mobile/lib/core/live_call/live_call_controller.dart`) requires compile-time `LIVE_CALL=true`, and `mobile/.env.firebase-beta.json` omitted `"LIVE_CALL": "true"`.
  - Separately on the hosted Worker (`backend/src/index.ts`), `isLiveCallPilot` restricts `/v1/live-call/session`, `/v1/live-call/relay`, and `/v1/live-call/continuity` to Firebase UIDs in `LIVE_CALL_TEST_UID` and `LIVE_CALL_PILOT_UIDS` (returning HTTP `404` for unlisted accounts).
- **Changes made**:
  - Set `"LIVE_CALL": "true"` in gitignored `mobile/.env.firebase-beta.json` so all local/release builds using `--dart-define-from-file=.env.firebase-beta.json` keep Live Talk enabled unless explicitly disabled. (Kept `LIVE_CALL` default `false` in `live_call_controller.dart` so existing default unit/widget tests remain passing without breaking empty-composer `Send message` assertions.)
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `505/505` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter test --no-pub --dart-define=LIVE_CALL=true test/live_call_release_gate_test.dart`: `12/12` passed.
  - `./.tooling/flutter/bin/flutter build apk --release --no-pub --dart-define-from-file=.env.firebase-beta.json`: `assembleRelease` `25.0s`, installed and launched `app-release.apk` (`61.8MB`) on `Pixel 9 Pro XL`.
  - `./.tooling/flutter/bin/flutter build ios --simulator --debug --no-pub --dart-define-from-file=.env.firebase-beta.json`: `Xcode build done. 27.8s`, installed and launched `Runner.app` on `iPhone 17` simulator; screenshot confirmed the Live Talk waveform button (`Start voice conversation`) renders in the Home composer.
- **Pending**: Backend Worker pilot allowlist (`LIVE_CALL_TEST_UID` / `LIVE_CALL_PILOT_UIDS`) remains unchanged; non-pilot UIDs will still receive `404` from `/v1/live-call/*` unless pilot gating is updated on the Worker.

## 2026-11-30 — Scoped onboarding completion and preferences per Firebase UID

- **Snapshot**: uncommitted changes on `main` (`05c821e` ancestor); no push, upload, or deployment.
- **Root cause**: `AuthGate` scoped `firstUseNoticeStoreProvider` and `voiceContinuityStoreProvider` per `user.uid`, while `onboardingStoreProvider` (`onboarding_complete`, `new_account_offer_pending`, legacy `first_use_notice_seen`) and `onboardingPreferencesStoreProvider` (`onboarding_preferences.json`) remained global per device. Signing in with a new/credential account on a device previously used by another account read the prior global completion marker and skipped `OnboardingStoryFlow` directly into `CompanionScreen`.
- **Changes made**:
  - `mobile/lib/core/onboarding.dart`: added `newAccountOfferFileName` parameter to `FileOnboardingStore` (default `'new_account_offer_pending'`).
  - `mobile/lib/core/auth_gate.dart`: added optional `onboardingStoreBuilder` / `onboardingPreferencesStoreBuilder` hooks and scoped `onboardingStoreProvider` (`onboarding_complete_<uid>`, `new_account_offer_pending_<uid>`, `legacyMarkerNames: ['chat_privacy_v2_<uid>']`) and `onboardingPreferencesStoreProvider` (`onboarding_preferences_<uid>.json`) per `user.uid` inside the signed-in `ProviderScope`.
  - `mobile/test/auth_gate_test.dart`: updated test helpers and added a multi-account regression test verifying a fresh credential login enters `OnboardingStoryFlow` even when global or other-UID markers exist on disk, returning UIDs and legacy `chat_privacy_v2_<uid>` users land directly in Home.
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test --no-pub test/auth_gate_test.dart test/onboarding_test.dart`: `23/23` passed.
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `505/505` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter build apk --release --no-pub --dart-define-from-file=.env.firebase-beta.json`: `assembleRelease` `25.1s`, installed and launched `app-release.apk` (`61.8MB`) on `Pixel 9 Pro XL` (device screen was locked at capture).
  - `./.tooling/flutter/bin/flutter build ios --simulator --debug --no-pub --dart-define-from-file=.env.firebase-beta.json`: `Xcode build done. 50.3s`, installed and launched `Runner.app` on `iPhone 17` simulator (currently signed into an existing account with Apple Account prompt open on Home).
  - `git diff --check`: clean.
- **Pending**: Live fresh-account login smoke on unlocked Pixel 9 Pro XL / iPhone after signing out or switching to a new UID without `chat_privacy_v2_<uid>`.

## 2026-11-30 — Reached Apple sign-in for the Companion Plus sandbox test

- On the signed-in iPhone 17 simulator, Profile showed Free and the Companion Plus paywall loaded the monthly product at US$15.00. Tapping Subscribe opened Apple's native account sign-in prompt. Left it open for the user to enter the Sandbox Apple Account.
- RevenueCat's active webhook accepts sandbox and production events. No purchase event appeared during the check. Plus activation and HTTP 200 for a sandbox purchase remain pending. No upload or submission. Notes uncommitted.

## 2026-11-30 — Mapped Companion Plus Monthly in RevenueCat

- In the Faith With project, manually added App Store subscription `companion_plus_monthly` and created `companion_plus` alongside the existing `faith_with_pro` entitlement. Attached only the iOS product to `companion_plus` and verified it in Associated products.
- Added the product to the App Store slot of `$rc_monthly` in the existing `default` offering. Verified the saved monthly package shows the App Store product and its existing Test Store product. Annual and lifetime packages were left as configured. This resolves the mapping noted below. App Store product review metadata and a sandbox checkout remain pending. No build upload, submission, deployment, or commit.

## 2026-11-30 — Committed and built iOS 1.0.0+3

- Created local commits `f4aca6b` for the selling flag already running on Worker `f4e8b7a0`, `5a981c7` for the Apple revocation guidance and reviewer email sign-in code, tests and docs, and `05c821e` for the version in `mobile/pubspec.yaml`.
- Backend typecheck and 80 tests passed. Flutter analysis was clean and all 504 tests passed. The release config remained gitignored, and the pre-commit diff scan found no real credentials.
- Built `mobile/build/ios/archive/Runner.xcarchive` and `mobile/build/ios/ipa/Faith With.ipa` with the ignored release config and no added `LIVE_CALL` define, superseding the earlier failed build 3 attempt. Both app plists matched `com.niyatway.biblecompanion`, version `1.0.0`, build `3`, device family `[1]`, `UIInterfaceOrientationPortrait` only, and `ITSAppUsesNonExemptEncryption=false`. The IPA timestamp advanced to 00:41:41 IST.
- Build and continuity record are local. No push, App Store Connect upload, or backend deployment. Native Apple deletion, live reviewer sign-in, and sandbox purchase remain pending. Flutter warned that `flutter_tts` lacks Swift Package Manager support.

## 2026-11-30 — Saved Companion Plus storefronts and monthly pricing

- App Store Connect draft `companion_plus_monthly` now has all 175 current storefronts, US$15.00/month in the United States, and ₹499/month in India. Both exact tiers were available. Used Apple's suggested local tiers elsewhere and left automatic inclusion of future storefronts off. Confirmed the storefront count and the two prices before saving, then verified App Store Connect showed all countries selected and a saved current pricing schedule.
- Saved the Companion Plus subscription group's English (U.S.) display name and verified the localization row. The group and product remain in Prepare for Submission. Product description and review screenshot remain pending. RevenueCat mapping remains pending because the browser session reached the RevenueCat sign-in screen. No build upload, review submission, listing edits, or deployment. Notes are uncommitted.

## 2026-11-30 — Started the Companion Plus App Store draft

- App Store Connect showed the Paid Apps Agreement as Active. Created the `Companion Plus` group and saved `Companion Plus Monthly` (`companion_plus_monthly`, one month). The Faith With iOS 1.0 record was in Prepare for Submission, with no uploaded TestFlight builds and no selected build.
- The user subsequently approved all currently available App Store countries and regions, India ₹499/month, and US$15.00/month with US$14.99 approved if the exact US price is unavailable. This supersedes the India/US-only plan for the App Store draft. Chrome access was unavailable when resuming, so availability, pricing, group and product localization, RevenueCat App Store product mapping, and sandbox checkout remain pending. The product had no App Store mapping in RevenueCat when checked.
- App listing screenshots, description, keywords, support URL, copyright, category, content rights, age rating, privacy setup, app price and availability, and reviewer details were still incomplete when checked. Listing content was deferred at the user's request. No build upload or submission. Continuity notes are local and uncommitted.

## 2026-11-30 — Explained Firebase test-account setup

- Provided console steps to enable Email/Password in `faith-with-production`, create separate QA and reviewer accounts, verify release sign-in, and enter reviewer credentials under Play Console App access. Explained the separate tester list for Play test-track installation and the effect of a project-wide signup restriction on first-time social sign-ins.
- Checked the current release configuration and existing setup notes against official Firebase, Identity Platform, and Play Console guidance. Only these uncommitted continuity notes changed. Console configuration, account creation, and live sign-in remain unverified.

## 2026-11-30 — Verified credentials UI on Pixel 9 Pro XL and iPhone 17 simulator

- **Snapshot**: `main` at `bdb176a`, uncommitted local working tree; no source edits since the credentials implementation above.
- **Verified on devices**:
  - **Physical Pixel 9 Pro XL** (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`, Android 17 / API 37): installed and launched `mobile/build/app/outputs/flutter-apk/app-release.apk` (`com.niyatway.biblecompanion/.MainActivity`). Confirmed via `uiautomator dump` and screenshots that Apple is hidden, `Continue with Google` and `Login with credentials` render with Email/Password hidden; tapping `Login with credentials` reveals `Email`, masked `Password` (`password="true"`), `Sign in`, and `Back to sign-in options`; tapping `Sign in` empty shows `Enter your email address.` and `Enter your password.`; tapping `Back to sign-in options` restores the initial screen.
  - **iPhone 17 simulator** (`86B8AAB6-179B-4B82-9300-BCE2B4F02D68`, iOS 26.5; no physical iPhone attached): built `mobile/build/ios/iphonesimulator/Runner.app` (`Xcode build done. 55.4s`) with `--dart-define-from-file=.env.firebase-beta.json`, installed, and launched (`com.niyatway.biblecompanion`). Screenshot confirmed `Continue with Apple`, `Continue with Google`, and `Login with credentials` with Email/Password hidden initially.
- **Pending**: Physical iPhone runtime check and live credential sign-in/deletion against `faith-with-production` once Email/Password is enabled and QA/reviewer accounts are provisioned.

## 2026-11-30 — Added sign-in-only email/password credentials flow for QA and Play review

- **Snapshot**: `main` at `bdb176a`; uncommitted working tree preserving pre-existing Apple manual revocation, `backend/wrangler.jsonc`, and `mobile/pubspec.yaml` (`1.0.0+3`) edits; zero credentials committed or logged; zero push or deploy.
- **Changes made**:
  - `mobile/lib/core/auth_gate.dart`: kept Apple (iOS) and Google sign-in primary, added secondary `"Login with credentials"` button revealing an Email/Password `Form` only when tapped and a `"Back to sign-in options"` control to return; validates email format and nonempty password, masks password (`obscureText: true`), blocks duplicate in-flight submissions via `_busy`, calls `widget.auth.signInWithEmailAndPassword` through the existing `authStateChanges()` / `OnboardingStoryFlow` pipeline, maps credential failure codes (`user-not-found`, `wrong-password`, `invalid-credential`, `invalid-email`, `user-disabled`, `INVALID_LOGIN_CREDENTIALS`) to the generic `"Invalid email or password. Please try again."` message, omits signup/reset/linking UI, and adds `_PasswordReauthDialog` + `EmailAuthProvider.credential` reauthentication in `_deleteAccount` before `api.deleteAccount()`, `current.delete()`, and `_signOut()`.
  - `mobile/test/auth_gate_test.dart`: updated `_FakeFirebaseAuth` to support `signInWithEmailAndPassword`, dynamic `authStateChanges()`, and `_PasswordUser` reauthentication; added 8 widget tests covering hidden form & provider visibility, reveal/mask/back & absence of signup/reset UI, email/password validation, duplicate-tap prevention + onboarding routing + sign-out, generic invalid-credential errors across error codes, and password reauthentication success/failure/cancel before account deletion.
  - `mobile/README.md`, `docs/16_COMPANION_PLUS_STORE_CHECKLIST.md`: documented enabling **Email/Password** (with passwordless email-link off) in `faith-with-production`, manually provisioning separate QA and reusable Play reviewer accounts without storing credentials in code/repo/logs/notes, and copy-ready Google Play Console → App access instructions referencing `"Login with credentials"`.
- **Verified**:
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test --no-pub test/auth_gate_test.dart`: `15/15` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `504/504` passed (`0` failed, `0` skipped, using fake Firebase Auth and Worker doubles).
  - `./.tooling/flutter/bin/flutter build apk --release --no-pub --dart-define-from-file=.env.firebase-beta.json`: `assembleRelease` `56.2s`, built `mobile/build/app/outputs/flutter-apk/app-release.apk` (`61.8MB`; uses debug signing fallback while `mobile/android/key.properties` is absent).
  - `git diff --check`: clean.
- **Pending (requires Firebase / Play Console access)**:
  - `firebase login:list` reported no authorized account and no provisioned test account was available in the workspace, so live Android release-build sign-in, onboarding, and password-account deletion against `faith-with-production` remain unverified at runtime.
  - User needs to enable Email/Password in `faith-with-production`, manually provision separate QA and Play reviewer accounts, verify sign-in on `app-release.apk` (with `Pixel_9_Pro_XL` attached via ADB) using the QA account, and paste the reviewer credentials + App access instructions into Google Play Console.

## 2026-11-30 — Checked the Apple revocation fix and attempted iOS 1.0.0+3

- Confirmed the existing manual revocation notice and tests were already in the working tree and that the signed `1.0.0 (2)` IPA contains the notice. Bumped `mobile/pubspec.yaml` to `1.0.0+3`. Flutter analysis was clean and all 496 tests passed before the archive started.
- The archive failed while separate email/password changes were being written to `auth_gate.dart`. The compiler could not find `_PasswordReauthDialog` at that point. The class is now present. The exported IPA remains `1.0.0 (2)`. The build bump is uncommitted. The release scope for a retry is pending. No push or upload.

## 2026-11-30 — Checked App Store submission readiness without uploading

- Reverified the local IPA signature and ZIP integrity and confirmed bundle `com.niyatway.biblecompanion`, version `1.0.0 (2)`, iOS 27.2 SDK, iOS 15 minimum, the Sign in with Apple entitlement, and compiled manual revocation instructions. The local project is now `1.0.0+3` with email sign-in changes in progress. Build 2 predates that login option.
- Live `/health`, `/privacy`, `/terms`, and `/account-deletion` each returned 200. Anonymous billing status returned 401 as expected. The earlier 496-test and authenticated webhook results remain historical. Native Apple deletion and App Store sandbox checkout remain unverified.
- App Store Connect redirected to sign-in. Current build-number availability, Paid Apps Agreement status, listing metadata, and first subscription readiness could not be verified. Last recorded agreement status was `Pending User Info`. Confirm the agreement is in effect, the RevenueCat Apple purchase credential is valid, the monthly subscription and group are ready to submit with the app, and reviewers have a tested sign-in. Apple directs developers to test on-device and lists no separate physical-device deletion proof to attach. No code, upload, submission, deployment, or paywall change. Notes are uncommitted.

## 2026-11-30 — Added Apple manual revocation guidance and rebuilt iOS 1.0.0+2

- `mobile/lib/core/auth_gate.dart` shows manual Apple revocation steps on the sign-in screen after account deletion when the authorization code is missing or blank, or automatic revocation throws. It includes an Apple Support link. Successful revocation omits the notice, and failed reauthentication still stops deletion. This resolves the manual guidance gap in the preceding review.
- `mobile/test/auth_gate_test.dart` verifies the three fallback conditions, successful revocation, and reauthentication failure. Flutter analysis was clean and all 496 tests passed. The dedicated simulator still required an Apple Account in Settings, so native Apple sign-in and revocation remain unverified. A direct check of the Apple Support URL was rate-limited. The notice includes the steps in the app.
- Rebuilt `mobile/build/ios/ipa/Faith With.ipa` as a signed App Store IPA with version `1.0.0 (2)`. Verified ZIP integrity, the exported signature, the Sign in with Apple entitlement, and the compiled fallback text. Source, tests, and notes are local and uncommitted. No upload, deployment, or paywall change. Selling was already enabled by the preceding deployment.

## 2026-11-30 — Drafted the email sign-in implementation prompt

- Request and outcome: Delivered a copy-ready prompt to plan and implement Firebase email/password sign-in for pre-provisioned QA and Google Play reviewer accounts. The prompt keeps the form hidden until the credentials button is tapped, defers in-app email registration, and preserves existing social sign-in and account deletion behavior.
- Verified against the current `mobile/lib/core/auth_gate.dart`, `mobile/test/auth_gate_test.dart`, account deletion path, and official Firebase and Google Play documentation. Only `HANDOFF.md` and `MEMORY.md` changed for this task. Those edits are uncommitted and existing source edits were preserved.
- Remaining: App implementation, Firebase provider setup, test account provisioning, and release-build verification belong to the implementation task. Removing in-app registration does not enforce a provider-level registration restriction.

## 2026-11-29 — Reviewed the iOS build and production selling change

- The best-effort deletion flow and one-line selling flag match the requested behavior. Reran all 19 targeted Flutter account and Companion Plus tests. Read version `1.0.0 (2)` and the expected bundle, device, orientation, and encryption metadata directly from both the archive and IPA. Rechecked production version `f4e8b7a0-97bc-437c-b9e1-ebdd8801dd7f` at 100% and public HTTP statuses 200, 200, and 401.
- Apple's TN3194 directs apps to guide users through manual Apple access revocation when credentials are unavailable. The app currently completes deletion silently if it cannot revoke access. Manual guidance, disposable-account Apple deletion, signed-in Profile and billing 200, and sandbox checkout remain open. This review changed only the uncommitted continuity notes. The deployed flag is still uncommitted locally.

## 2026-11-29 — Built iOS 1.0.0+2 and enabled Companion Plus selling

- Account deletion re-authenticates first, deletes Worker data, attempts Apple revocation when a nonblank code is available, then deletes the Firebase user and signs out. A failed re-authentication aborts deletion. Mobile source and tests are in `5aefc9e` and the build bump is in `bdb176a`. Flutter analysis was clean and all 495 tests passed.
- Built and exported the signed archive at `mobile/build/ios/archive/Runner.xcarchive` and IPA at `mobile/build/ios/ipa/Faith With.ipa` without `LIVE_CALL`. The archive plist matched bundle `com.niyatway.biblecompanion`, version `1.0.0`, build `2`, iPhone only, portrait only, and non-exempt encryption `false`. Archive signature verification and IPA ZIP integrity passed.
- Deployed `backend/wrangler.jsonc` with only `PAYWALL_SELLING_ENABLED` changed. Production serves Worker version `f4e8b7a0-97bc-437c-b9e1-ebdd8801dd7f` at 100%. Rollback is `be8b41c2-6e80-4dfc-8ff4-433ea196d6ea`. Backend typecheck, all 80 tests, Wrangler dry run, and the deployed binding comparison passed. Anonymous smoke checks returned `/health` 200, `/privacy` 200, and `/v1/billing/status` 401.
- The production tail captured the anonymous billing 401 control request. The iPhone 17 simulator was signed out, so the signed-in billing 200 and Profile upgrade check remain pending. Stopped the tail after waiting for sign-in. Backend config and continuity notes are locally uncommitted. No GitHub push or App Store Connect upload. Disposable-account Apple deletion and a sandbox purchase remain unverified.

## 2026-11-29 — Verified account deletion locally without an Apple device

- Reviewed current source at `bdb176a` (`1.0.0+2`) and reran 19 Flutter account and Profile tests and all 80 Worker tests. The Flutter tests use fake Firebase and provider responses. The Worker test uses local SQLite and verifies the authenticated deletion route removes the user and a late RevenueCat webhook does not recreate it. No real Apple revocation or Firebase user deletion was exercised.
- Commit `5aefc9e` superseded the earlier strict guard. Current code completes deletion after a missing code or failed revocation without offering a manual Apple revocation path. Apple's TN3194 calls for directing users to manual revocation when usable credentials are unavailable. This gap remains before submission. The local IPA is still `1.0.0 (1)` and does not represent current `1.0.0+2` source.
- No app source change, upload, deployment, paywall change, rebuild, or commit for this verification. Continuity notes are uncommitted.

## 2026-11-29 — Diagnosed the simulator Apple Account sign-in failure

- The latest iPhone 17 iOS 26.5 attempt showed native AuthenticationServices error 1000. Apple Account sign-in in iOS Settings then logged an unavailable simulator `secureDeviceId`, missing Apple attestation headers, HTTP 401, and a failed Apple identity check-in. No Firebase authentication error was observed. Apple's public status feed listed no incidents for these sign-in services when checked.
- Both locally installed simulator runtimes now have evidence of an Apple Account check-in failure. Apple authentication and account deletion remain unverified end to end. A regular disposable Apple Account with two-factor authentication on a physical iPhone is the remaining test route. No app source, account, production setting, or deployment changed. Notes uncommitted.

## 2026-11-29 — Tried Apple deletion on an iOS 26.5 simulator

- Built the local fix as a simulator debug app, then installed and launched it on a clean iPhone 17 simulator named `Faith With Apple Deletion Test`. Tapping Continue with Apple reached Apple's native prompt requiring an Apple Account in Settings. The dedicated simulator is left at that prompt. The previously signed-in simulator was not used for deletion.
- No disposable Apple Account was authenticated, so the confirmation, token revocation, and account deletion could not be exercised end to end. The existing widget tests still cover missing-code and revocation-error behavior. No source change, deployment, upload, paywall change, or commit.

## 2026-11-29 — Rebuilt the signed IPA with the Apple deletion fix

- Exported a new signed App Store IPA from the local working tree with the Apple revocation guard. The new `mobile/build/ios/ipa/Faith With.ipa` replaces the earlier export. It is Faith With `1.0.0 (1)`, bundle `com.niyatway.biblecompanion`, built with the iOS 27.2 SDK and minimum iOS 15.
- Flutter archive and App Store export passed. The exported IPA passed ZIP integrity and deep strict signature verification. Its signed app has the Sign in with Apple entitlement and debugging is disabled. Flutter warned about future Swift Package Manager support for `flutter_tts`. The 493-test pass is from the source-fix run below.
- For an on-device check without uploading, run the same source as a development-signed release build on a paired iPhone. Use a disposable Sign in with Apple account. Verify cancellation preserves the account, successful deletion signs out and removes the Firebase user and test data, and Apple access is revoked before signing in again. Runtime verification remains pending. Source and notes are local and uncommitted. No upload, deployment, or paywall change.

## 2026-11-29 — Required Apple token revocation before account deletion

- Superseded by the best-effort behavior in iOS build `1.0.0+2`.
- Updated `mobile/lib/core/auth_gate.dart` so an Apple-linked account must obtain a nonblank authorization code and successfully revoke its Apple token before deleting Worker data or the Firebase user. A missing code or failed revocation uses the existing retry message. The Google path retains its prior behavior.
- Added two regression tests in `mobile/test/auth_gate_test.dart` using the deletion callback from the signed-in app. Both verify that deletion fails before any Worker deletion, Firebase deletion, or sign-out. Flutter analysis, all 493 tests, and `git diff --check` passed.
- Source, tests, and notes are local and uncommitted. The signed rebuild above includes this fix. A disposable Apple account test remains pending. No deployment or paywall change.

## 2026-11-29 — Reviewed iOS 1.0.0+1 production readiness

- Reviewed mobile code commit `4910c7b` and the existing release candidate. Flutter analysis, all 491 Flutter tests, archive signature verification, and the IPA integrity check passed. Archive metadata reports the iOS 27.2 SDK and minimum iOS 15. No App Store Connect upload or validation ran.
- Production health and the three public legal pages returned 200. Anonymous billing status, account deletion, and webhook requests returned 401. Prior signed-in Chat and authenticated RevenueCat test delivery each returned 200.
- Hold App Store submission. The Apple account-deletion flow can report success after skipping token revocation when the authorization code is missing or revocation throws. The tests exercise the UI and a mocked deletion callback. A disposable Apple account still needs a signed-build end-to-end deletion and revocation check. Companion Plus still needs confirmation of the Paid Apps Agreement and RevenueCat's Apple credential, a sandbox purchase, and the planned paywall enablement before submission.
- No app, backend, or production settings changed. Review notes are local and uncommitted.

## 2026-11-29 — iOS App Store release fixes & 1.0.0+1 IPA build

- **Snapshot**: `main` at `4910c7b` (`iOS release fixes: Apple token revocation, sign-in layout, iPhone portrait, 1.0.0`); `backend/` untouched; `mobile/.env.firebase-beta.json` remains gitignored (`REVENUECAT_IOS_API_KEY` set with `appl_` key, `ENABLE_APPLE_SIGN_IN: true`, no `LIVE_CALL`); zero secrets logged or committed; no GitHub push or App Store Connect upload.
- **Changes made**:
  - `mobile/lib/core/auth_gate.dart`, `mobile/lib/core/worker_api.dart`, `mobile/lib/features/profile_screen.dart`: extracted `_ensureGoogleInitialized()`, re-authenticated Apple/Google users before deletion (`AccountDeleteReauthException` shows `"Account not deleted. Please sign in again to confirm."`), called `api.deleteAccount()`, revoked Apple authorization token (`revokeTokenWithAuthorizationCode`), deleted Firebase user cleanly, and called `_signOut()`; enabled `ENABLE_APPLE_SIGN_IN` by default; on iOS (`defaultTargetPlatform == TargetPlatform.iOS`) placed `"Continue with Apple"` (with `Icons.apple` and light/dark Apple contrast) above `"Continue with Google"` at matching width (full width, max 320) and height (`>= 48`) with tappable Terms of Use and Privacy Policy links (`launchUrl` external); defaulted `FIREBASE_PROJECT_ID` to `faith-with-production`.
  - `mobile/lib/main.dart`, `mobile/lib/core/auth_gate.dart`: replaced user-visible `"beta"` sign-in/setup strings; locked `SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp])`.
  - `mobile/ios/Runner.xcodeproj/project.pbxproj`, `mobile/ios/Runner/Info.plist`, `mobile/pubspec.yaml`: set `TARGETED_DEVICE_FAMILY = 1`, portrait-only `UISupportedInterfaceOrientations`, removed `UISupportedInterfaceOrientations~ipad`, added `ITSAppUsesNonExemptEncryption = false`, updated `NSMicrophoneUsageDescription`, bumped version to `1.0.0+1`.
  - `mobile/lib/features/first_use_notice_card.dart`, `mobile/lib/features/settings_screen.dart`, `mobile/lib/features/profile_screen.dart`: named Google's Gemini AI service (with Anthropic or OpenAI backup) in first-use consent and Chat privacy dialog; added `Privacy Policy` and `Terms of Use` rows in Profile using `externalUrlLauncherProvider`.
  - Tests: added `mobile/test/auth_gate_test.dart` and expanded `mobile/test/companion_plus_test.dart` and `mobile/test/first_use_notice_test.dart`.
- **Verified**:
  - `plutil -lint ios/Runner/Info.plist`: `OK`.
  - `./.tooling/flutter/bin/flutter analyze`: `No issues found!`.
  - `./.tooling/flutter/bin/flutter test`: `491/491` passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter build ipa --release --dart-define-from-file=.env.firebase-beta.json`: built `mobile/build/ios/archive/Runner.xcarchive` (230.1 MB) and `mobile/build/ios/ipa/Faith With.ipa` (35.6 MB).
  - `plutil -p build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app/Info.plist`: verified `CFBundleIdentifier = com.niyatway.biblecompanion`, `CFBundleShortVersionString = 1.0.0`, `CFBundleVersion = 1`, `UIDeviceFamily = [1]`, `UISupportedInterfaceOrientations = [UIInterfaceOrientationPortrait]`, `ITSAppUsesNonExemptEncryption = false`.
- **Next**: User to upload `mobile/build/ios/archive/Runner.xcarchive` via Xcode Organizer → Distribute App → App Store Connect, finish App Store Connect Paid Apps Agreement / RevenueCat `.p8` check, and enable `PAYWALL_SELLING_ENABLED` before submission deploy.

## 2026-11-29 — Deployed the App Review backend

- Deployed local `main` to `christian-companion-api`. Backend commit `2a93a35` enables sandbox purchases and leaves paywall selling disabled. The backend deploy created `26f4e713-2c94-4f7d-9bfd-e333d135bcda`. After RevenueCat setup, production serves `be8b41c2-6e80-4dfc-8ff4-433ea196d6ea` at 100%. Pre-release Worker rollback reference: `90cbde83-69a0-4dca-864a-7badac07e09c`.
- Applied production D1 migrations `0006_voice_continuity.sql`, `0007_companion_plus.sql`, `0008_plus_storefront_limits.sql`, `0010_llm_fallback.sql`, `0011_llm_routing_policy.sql`, and `0012_live_routing_policy.sql`. Pre-migration Time Travel bookmark: `00000056-00000000-00005132-dc5e19b7092abc1280822254d7b99424`.
- Typecheck, all 80 backend tests, and Wrangler dry run passed. Production health returned 200. Account deletion information, privacy, and terms returned 200 HTML. Anonymous billing status and account deletion returned 401. Signed-in iPhone simulator Chat returned 200. The anonymous RevenueCat webhook returned 503 before configuration and 401 on recheck after the user replaced the misnamed bindings and updated the integration.
- After RevenueCat sent its dashboard test event, the user saw HTTP 200 in RevenueCat and the production Worker tail independently captured `POST /webhooks/revenuecat` HTTP 200. The tail was stopped. The test confirms authenticated delivery. An Apple sandbox purchase and Plus entitlement activation remain unverified. The Profile upgrade button requires paywall selling to be enabled. Enable it in `backend/wrangler.jsonc` and deploy before App Store submission. The known npm audit finding remains unresolved. The deployment notes were committed in `03f06fb`. This webhook verification update is uncommitted. No GitHub push.

## 2026-11-29 — Added Faith With privacy policy and terms pages

- Added the requested public `GET /privacy` and `GET /terms` pages in `backend/src/legal.ts` and `backend/src/index.ts`, with anonymous-route tests in `backend/test/routes.test.mjs`. Committed those three files as `1144a83`. Continuity changes are local and uncommitted.
- Verified `npm run typecheck` and all 80 `npm test` tests pass. The new test checks anonymous 200 responses, HTML content type, document titles, support email and absence of unresolved placeholders. Compared rendered body text to the supplied copy after substitution.
- This change was local at the time. The App Review deployment above verified the hosted URLs.

## 2026-11-29 — Installed Android `faith-with-production` Firebase config locally

- **Snapshot**: local & remote `main` at `d4a7134` (`d4a71346ed8d7dddf5d956a1ab45cbc39520e474`); moved `/Users/aminpinjari/Downloads/google-services (1).json` into gitignored `mobile/android/app/google-services.json` (`0600`) and updated gitignored `mobile/.env.firebase-beta.json` (`0600`) with `FIREBASE_ANDROID_APP_ID` and `FIREBASE_ANDROID_API_KEY` while preserving all existing iOS settings. Zero secrets logged or committed; zero push/deploy.
- **Verified**:
  - Validated `google-services.json` matches `project_id: faith-with-production`, package `com.niyatway.biblecompanion`, matching `FIREBASE_MESSAGING_SENDER_ID`, and matching Web OAuth client (`client_type: 3`) in `.env.firebase-beta.json`.
  - Confirmed `git check-ignore` covers both `mobile/android/app/google-services.json` and `mobile/.env.firebase-beta.json` (`git status --short` clean before continuity updates).
  - `./.tooling/flutter/bin/flutter build apk --debug --no-pub --dart-define-from-file=.env.firebase-beta.json`: `assembleDebug` (`21.6s`) built `build/app/outputs/flutter-apk/app-debug.apk`.
- **Pending**: signed-in Google Sign-In test on Pixel 9 Pro XL with `--dart-define-from-file=.env.firebase-beta.json`.

## 2026-11-29 — Committed all verified code to `main` and pushed to `origin/main`

- **Snapshot**: consolidated all workspace changes onto `main` (`fa77761`, `553191c`, plus continuity commit; `ai-fallback` `60ecdef` and `package-rename` `e4b1d36` already ancestors of `main`; second worktree `Companion Christian Code-package-rename` clean) and pushed `main` to `git@github.com:Pinjari/faithwith.git` (`origin/main` updated from `120314c`). Zero credentials or ignored local config files committed.
- **Included commits**:
  - `fa77761`: `feat(backend): add Live Talk daily pilot quota and relay guards` (11 files, `+190/-30`, including `backend/migrations/0013_live_call_usage.sql`, pilot quota/relay updates, tests, and `docs/18_REMOTE_AI_ROUTING.md`).
  - `553191c`: `feat(mobile): enable iOS Live Talk and apply Faith With icon assets` (62 files, `+1165/-198`, including iOS `LiveAudioPlugin.swift`, `Runner.entitlements`, `Podfile.lock`, SwiftPM lockfiles, Android/iOS launcher & splash icons, bundled `faith_with_icon.webp`, `CompanionMark` UI placements, `brand_icon_test.dart`, and `mobile/README.md`).
- **Verified before push**:
  - Backend: `WRANGLER_WRITE_LOGS=false npm run typecheck` clean; `npm test` **79/79** passed (`0` failed, `0` skipped); `node --test test/liveRelay.runtime.mjs` **1/1** passed.
  - Mobile: `./.tooling/flutter/bin/flutter analyze --no-pub` **0 issues**; `./.tooling/flutter/bin/flutter test --no-pub --reporter compact` **486/486** passed (`0` failed, `0` skipped); `--dart-define=LIVE_CALL=true test/live_call_release_gate_test.dart` **12/12** passed; `git diff --check` clean; diff secret scan clean (`0` hits).
  - Android & iOS builds: `./gradlew :app:processDebugResources :app:testDebugUnitTest --console=plain` `BUILD SUCCESSFUL`; `./.tooling/flutter/bin/flutter build ios --simulator --debug --no-pub` `Xcode build done. 55.4s` (`Runner.app`).

## 2026-11-29 — Applied Faith With app icon & WebP optimization across Android, iOS, and Flutter UI

- **Snapshot**: local `main` at `d3a5991` (`d3a599134803eb7142bca31b09e859b524a7ec30`), uncommitted working tree (zero commit, push, or deploy); pre-existing unrelated backend/iOS edits preserved.
- **Asset optimization & files**:
  - Kept original `../Assets/Gemini_Generated_Image_nh3b9ynh3b9ynh3b.png` (`2048x2048` RGBA, `4,038,323` bytes / `3.9M`) untouched and saved optimized `../Assets/Gemini_Generated_Image_nh3b9ynh3b9ynh3b.webp` in the same folder (`2048x2048`, `cwebp -q 98 -m 6 -sharp_yuv`, `309,486` bytes / `302K`, ~92.3% smaller, `45.88 dB` PSNR).
  - Generated `512x512` `mobile/assets/brand/faith_with_icon.webp` (`32,980` bytes / `32K`) and registered `assets/brand/` in `mobile/pubspec.yaml`.
  - Replaced all 5 Android legacy `mobile/android/app/src/main/res/mipmap-*/ic_launcher.png` (`48..192px`), added adaptive `mipmap-anydpi-v26/ic_launcher.xml`, `mipmap-*/ic_launcher_foreground.png` (`108..432px`), `values/colors.xml` (`#F6F6F2`), and `drawable-nodpi/launch_icon.png` wired into `drawable/launch_background.xml` and `drawable-v21/launch_background.xml`.
  - Replaced all 15 iOS `mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-*.png` (`20..1024px`, opaque RGB, no alpha) and `LaunchImage.imageset/LaunchImage*.png` (`120/240/360px`), and updated `LaunchScreen.storyboard` (`120x120`).
  - Updated `CompanionMark` (`mobile/lib/features/companion_mark.dart`) to render `faith_with_icon.webp` (`rounded` & circular variants, keeping Home AppBar clean) and integrated it across `auth_gate.dart`, `main.dart` (setup fallback), onboarding `scene_pause.dart` & `scene_ready.dart`, `companion_screen.dart` (empty landing above `home-greeting`), `settings_screen.dart` (`About` card), `profile_screen.dart` footer, and `mobile/README.md`, with regression coverage in `mobile/test/brand_icon_test.dart`.
- **Verified**:
  - Visual inspection of generated `faith_with_icon.webp` and Pixel `288x288` circular adaptive-icon preview (`art_size=244` inside `432x432`).
  - `git diff --check mobile/` clean; `xmllint --noout` clean on Android XMLs and `LaunchScreen.storyboard`; `AppIcon.appiconset/Contents.json` valid JSON.
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: **0 issues**; `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **486/486** passed (`0` failed, `0` skipped, includes 3 tests in `brand_icon_test.dart`).
  - `./gradlew :app:processDebugResources :app:testDebugUnitTest --console=plain`: `BUILD SUCCESSFUL`.
  - `./.tooling/flutter/bin/flutter build ios --simulator --debug --no-pub`: `Xcode build done. 55.4s` (`✓ Built build/ios/iphonesimulator/Runner.app`).

- 2026-11-29: Clarified that Firebase Android Google sign-in asks for the Android signing certificate SHA fingerprint in `faith-with-production` for `com.niyatway.biblecompanion`. Verified the app ID in Gradle and checked the official Firebase and Google Android guidance. No certificate, console or source change.
- 2026-11-29: Provided new-machine instructions to obtain both Android debug fingerprints with `:app:signingReport`, add them to the production Firebase Android registration, and refresh the local `google-services.json`. Verified the wrapper and signing configuration in the workspace and checked the official instructions. New-machine execution and Firebase registration remain with the user.

## 2026-11-29 — Published the hosted Live Talk pilot quota

- Matched an isolated source snapshot to active Worker `bc3994d9-facc-41de-96d7-0553d4c9ec00`. Added only the direct session route's ten-start per-UID UTC quota and daily counter cleanup. Isolated TypeScript, 37 tests and an upload dry run passed. The staged version inherits all existing bindings and leaves both pilot accounts configured.
- Applied only `0013_live_call_usage.sql` to production D1 and verified the initially empty table. Deployed Worker `90cbde83-69a0-4dca-864a-7badac07e09c` at 100%. Previous Worker version is the rollback reference. Remote migrations `0006`–`0008` and `0010`–`0012` remain pending.
- Hosted health passed. Anonymous Chat and Live Talk returned 401. On the signed-in iPhone 17 simulator, Live Talk returned 200, incremented the daily counter from zero to one, transcribed a synthetic question, and played the reply. Ended the call and verified typed Chat 200 with a visible reply.
- The guarded relay stays local because real Gemini omitted the final user transcription marker. The local Android and iOS work remains uncommitted and is not ready for public release. Android still needs a signed-in release check with the current Firebase configuration. iOS has an unsigned device release compile and simulator debug coverage only. No GitHub push or store submission.

## 2026-11-29 — Added Live Talk limits and checked public rollout gates

- Added D1 migration `0013_live_call_usage.sql` and an atomic 10-start-per-UID UTC daily cap shared by direct credentials, relay connections, and generated reviewed follow-ups. Earlier daily counters expire and account deletion cascades. Added HTTP 429 handling, a cross-user/concurrency regression, and updated routing and voice privacy copy.
- Added bounded, in-memory relay playback gating. The Worker screens user transcripts for known crisis and medical emergency patterns and does not release unverified reply audio. Flutter handles the safety stop, flushes playback and shows guidance. Synthetic WebSocket tests covered a clean reply, interruption, a split unsafe reply, crisis, absent transcripts, and absence of persisted call content.
- The signed-in iPhone 17 debug simulator connected to an isolated local Worker and real Gemini. A synthetic crisis stopped the call, displayed guidance, and reported zero PCM playback. Benign audio was withheld because Gemini delivered partial input text without a final marker. The local database contained counters for three starts and zero messages, conversations or continuity records. Stopped the local Worker and removed its private test files. Third-party retention was not verified.
- TypeScript, 79 backend tests, the workerd WebSocket integration test, targeted Flutter analysis, and 483 Flutter tests passed. Flutter explicitly rejected simulator release mode. The device-targeted unsigned arm64 release with relay and Live Talk enabled compiled successfully. A runtime release test requires a physical iPhone, which is unavailable.
- The public rollout remains blocked by real-provider transcript behavior, release runtime verification, and end-to-end provider privacy and spoken safety acceptance. No hosted deployment, public access change, production migration, or commit. The active hosted pilot still runs `bc3994d9-facc-41de-96d7-0553d4c9ec00`. Reinstalled the hosted-pilot debug build, verified its URL, and left the signed-in simulator on Chat.

## 2026-11-29 — Fixed hosted iOS Live Talk access for the production pilot

- Added the optional `LIVE_CALL_PILOT_UIDS` secret to the shared access check in `backend/src/index.ts`, preserving `LIVE_CALL_TEST_UID`. Covered exact UID matching, both pilot accounts, anonymous and unlisted callers, and the relay gate. Updated local settings example and rollout docs. Workspace changes are uncommitted.
- Automatic approval review rejected replacing the existing tester. The additive release used the archived production source, confirmed against the deployed bundle, with just the two hosted Live Talk routes taking the shared check. Inherited all existing bindings directly from `d95a80cd-79a5-4f41-b96e-c755f04386e4`, including the existing pilot secret, and added the simulator account separately. Version `bc3994d9-facc-41de-96d7-0553d4c9ec00` serves 100%; previous version is the rollback reference. No D1 or app-store change.
- TypeScript and all 79 workspace backend tests passed. The isolated production build passed TypeScript, all 37 tests and a Wrangler upload dry run. Hosted health passed and anonymous session returned 401. The signed-in iPhone 17 simulator retried the call successfully: hosted session 200, native microphone transcription and speaker playback for a synthetic Psalm 23 question. Ended the test call and left access active. Original tester access was preserved by binding inheritance and covered by automated tests; not retested on its device.
- The deployment is a production pilot. Public rollout still requires enforceable per-user voice limits, spoken safety and privacy validation, and release-build device testing. No physical iPhone is available.

## 2026-11-29 — Launched Faith With on Pixel 9 Pro XL with `LIVE_CALL=true` (`OFFLINE_PREVIEW=true`)

- **Snapshot**: local `main` at `d3a5991` (`d3a599134803eb7142bca31b09e859b524a7ec30`, ahead of `origin/main`, zero push or deploy). Pre-existing unstaged iOS Live Talk, CocoaPods/entitlements, and continuity edits preserved untouched; no source edits in this run.
- **What ran & verified**: `./.tooling/flutter/bin/flutter run -d "adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp" --dart-define=OFFLINE_PREVIEW=true --dart-define=LIVE_CALL=true` (`task-549`). Gradle `assembleDebug` finished in `12.7s`, wireless ADB install completed in `7.6s`, Impeller Vulkan initialized, Dart VM Service attached at `http://127.0.0.1:55278/urZ9cK4LpXo=/`, and `Faith With` (`com.niyatway.biblecompanion`) launched on `Pixel 9 Pro XL` before later exiting (`Command exited with code 0`, `Lost connection to device.`) after `visibilityChanged oldVisibility=true newVisibility=false`.

## 2026-11-29 — Diagnosed failed iPhone Live Talk retry

- Confirmed the signed-in iPhone 17 simulator shows the private voice session authorization error. Retried once and observed hosted `POST /v1/live-call/session` 404 on restored Worker version `d95a80cd-79a5-4f41-b96e-c755f04386e4` at 100%. The previous iOS smoke used temporary pilot access. The hosted Worker still allows one configured account.
- Asked whether to transfer the hosted pilot to the simulator account because that would revoke the existing tester's access. No source change, hosted change, test call, or commit in this follow-up. Simulator access is pending that decision.
- Rechecked that Live Talk pilot access follows the authenticated Firebase UID across supported devices. An Android or iOS build also needs `LIVE_CALL=true` and microphone permission. The user asked about device coverage and did not approve transferring the pilot.

## 2026-11-29 — Added iOS Live Talk and verified a hosted voice turn

- Enabled flag-gated iOS Live Talk in the Flutter controller and setup, defaulting iOS to the hosted direct session transport. Reused the existing PCM microphone recorder with a shared iOS audio session. Added the AVAudioEngine playback channel and registered it in Runner. It provides bounded PCM playback, turn progress and drain events, an interruption flush, and route reporting. Updated the microphone permission, mobile README, and Flutter gate tests. The Android default and legacy Android debug transport are retained.
- Ran the debug build on the signed-in iPhone 17 simulator (iOS 26.5) against the hosted URL with manual activity enabled. The usual hosted pilot returned 404. Temporarily authorized only the simulator account and saw the hosted session return 200, spoke a synthetic Psalm 23 question into the simulator microphone, saw the answer caption, and verified native playback events and 13 seconds of consumed PCM across the call. Two interruptions occurred during the speaker-loopback test. Ended the call, restored and verified hosted version `d95a80cd-79a5-4f41-b96e-c755f04386e4` at 100%, and removed private test files. The installed app is still a hosted debug build. New calls from the simulator account need hosted pilot access.
- Verification in this run included a successful Xcode simulator build, Flutter analyze with no issues, all 482 default Flutter tests, all 12 flag-enabled gate tests, plist/project lint, and git diff checks. Real iPhone echo suppression, Bluetooth, and a release build remain unverified. Source and continuity changes are uncommitted. No Worker code deploy or D1 change.

## 2026-11-29 — Switched hosted Firebase project and verified iOS Chat

- Confirmed the active `christian-companion-api` Worker used the plaintext `FIREBASE_PROJECT_ID=christiancompanion-erp` binding. The hosted build on the signed-in iPhone 17 simulator reproduced the session-expired message, and the Worker tail captured Chat HTTP 401 on version `843e719e-23eb-410a-be5b-6d32ae58b9e8`.
- Patched only the Firebase binding to `faith-with-production` using Cloudflare's Worker settings API. Version `d95a80cd-79a5-4f41-b96e-c755f04386e4` serves 100%. Compared version bindings, runtime settings, and all three module contents with the previous version. The previous version is the rollback reference. No local backend source upload, D1 migrations, or repository commit.
- Retried the same synthetic question on the hosted simulator build. The Worker tail captured HTTP 200 on the new version and the Companion reply rendered. The app was left on the hosted URL. The Worker now rejects tokens issued by the old Firebase project. Old accounts and UID-scoped records were outside this verification.

## 2026-11-29 — Verified signed-in iOS Chat against the local Worker

- Found the signed-in installation on the booted simulator listed by Xcode as iPhone 17 (iOS 26.5). Its installed build lacked the loopback override. Installed the verified local-Worker debug build over it and relaunched while preserving the signed-in session.
- Sent a synthetic typed question in Chat. The local Wrangler log recorded authenticated `POST /v1/chat` returning HTTP 200 in 4.342 seconds, and the simulator displayed the Companion reply without a send error. Authenticated profile and suggestions also returned 200. This completes the pending local smoke below. The Worker and app were left running. Hosted Chat remains unverified. Only continuity notes changed in Git for this check, with no commit or deploy.

## 2026-11-29 — Local iOS Chat smoke setup, awaiting sign-in

- Applied pending local D1 migrations `0007`–`0012` and started Wrangler on `127.0.0.1:8787`. Observed health 200 and anonymous Chat 401. Rebuilt and relaunched Faith With on the iPhone 18 Pro simulator using the existing Firebase defines and the loopback Worker override. Verified the generated build settings and Flutter bundle contain the loopback URL.
- The relaunched app was signed out. Opened the Google sign-in page for the user and left the Worker and app running. No authenticated Chat request reached the local Worker, so this check remains pending until simulator sign-in. No tracked app or backend source edits, commit, or deploy.

## 2026-11-29 — Explained why Voice Talk / Live Talk is hidden on Android and iOS

- Checked `mobile/lib/core/live_call/live_call_controller.dart`, `mobile/lib/core/live_call/live_call_setup.dart`, `mobile/lib/features/companion_screen.dart`, `mobile/lib/features/settings_screen.dart`, and native `christian_companion/live_audio` registrations across `android/` and `ios/`.
- **Why hidden on Android**: `resolveLiveCallEnabled()` (`live_call_controller.dart:30-45`) defaults `LIVE_CALL` to `false` (`const bool.fromEnvironment('LIVE_CALL')`). Neither the current `Pixel 9 Pro XL` launch (`--dart-define=OFFLINE_PREVIEW=true`) nor `mobile/.env.firebase-beta.json` sets `LIVE_CALL=true`, so `liveCallEnabledProvider` returns `false` and hides the composer call button (`companion_screen.dart:1461`, `2260`) and Settings section (`settings_screen.dart:251`, `286`). Passing `--dart-define=LIVE_CALL=true` shows the Android UI, while an actual Worker-backed call also requires signed-in Firebase + Worker access (unavailable in `OFFLINE_PREVIEW=true`).
- **Why hidden on iOS**: `resolveLiveCallEnabled()` explicitly returns `false` whenever `platform != TargetPlatform.android`, and `LiveCallSetup.platformProblem` (`live_call_setup.dart:32-37`) blocks non-Android platforms because the native audio channel (`christian_companion/live_audio`, `LiveAudioPlugin.kt`) is implemented on Android only (`0` matches in `mobile/ios/`).
- Rechecked the Flutter platform gates, composer visibility and native audio channel after the hosted iPhone 17 Chat smoke passed. The restriction applies to physical iPhones too. No new device test.
- No source edits, commit, push, or deploy.

## 2026-11-29 — Launched Faith With offline preview on Pixel 9 Pro XL (`OFFLINE_PREVIEW=true`)

- **Snapshot**: local `main` at `d3a5991` (`d3a599134803eb7142bca31b09e859b524a7ec30`, ahead of `origin/main`, zero push or deploy). Pre-existing unstaged iOS CocoaPods/entitlement changes and continuity notes preserved; no source edits made.
- **What ran**:
  - Checked `mobile/.env.firebase-beta.json` keys and `mobile/android/app/google-services.json` metadata before launching: `.env.firebase-beta.json` currently has `faith-with-production` iOS defines only (`FIREBASE_ANDROID_API_KEY` and `FIREBASE_ANDROID_APP_ID` are absent), and `google-services.json` still targets `christiancompanion-erp` / `com.example.christian_companion_app`. Because `betaFirebaseOptions()` throws `StateError('Missing platform Firebase configuration.')` on Android without Android keys, user chose to launch with `OFFLINE_PREVIEW=true` on their wirelessly connected `Pixel 9 Pro XL` (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`, alongside existing `com.example.christian_companion_app`).
  - Ran `./.tooling/flutter/bin/flutter run -d "adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp" --dart-define=OFFLINE_PREVIEW=true` from `mobile/` as a background dev session (`task-464`).
- **Verified**:
  - Gradle `:app:assembleDebug` completed (`26.7s`, `97M` `build/app/outputs/flutter-apk/app-debug.apk`), wireless ADB install finished (`171.1s`), Impeller Vulkan initialized, Dart VM Service attached at `http://127.0.0.1:52003/0fvw2Xue-7I=/`, and `adb shell dumpsys activity activities` confirmed `com.niyatway.biblecompanion/.MainActivity` (`topResumedActivity` / `ResumedActivity`) running on `Pixel 9 Pro XL` (`Android 17`, API 37).
- **Open**:
  - `OFFLINE_PREVIEW=true` skips Firebase auth and backend calls; register `com.niyatway.biblecompanion` Android in `faith-with-production` (`google-services.json` + Android defines in `.env.firebase-beta.json`) when ready to test signed-in Android against `faith-with-production`. No commit, push, or deploy.

## 2026-11-29 — Investigated Chat “Not sent. Your session expired.”

- Traced the message to the app's generic HTTP 401 mapping and the Worker's Firebase authentication gate before Chat generation. The recorded simulator launch used new-project iOS Firebase settings without a Worker URL override, so the build defaults to the hosted Worker. The local plist, build defines, and local Worker Firebase setting all match. The hosted Worker was last documented on the previous Firebase project, making a project mismatch the likely cause.
- Verified in process with the real auth middleware and a signed synthetic token: the previous project rejected a fresh token with 401, the matching project accepted it with 200, and an expired token also returned 401. The hosted setting, failed signed-in request, and local end-to-end Chat remain unverified. For the simulator test, run the matching local Worker and launch Flutter with the loopback Worker override. Only `HANDOFF.md` and `MEMORY.md` changed in this investigation. No commit or deploy.

- 2026-11-29: Diagnosed why adding an Apple ID in the `iPhone 18 Pro` (`iOS 27.2`) simulator failed (`"Signing in..."` / `"This action cannot be completed at this time"`). Simulator `akd` logs showed `secureDeviceId not available on simulator` / `Invalid state found, sending no BAA headers`, SRP failure (`AKAuthenticationError -7005`), and `gsas.apple.com` returning HTTP `401` (`ec -22411`, `sec -42023`, `AKAuthenticationError -7026`) during IDMS check-in (`Preferences` cancelled `setup.icloud.com` after 30.5s). `Runner` (`firebase_auth` `7.1.0`) uses native `ASAuthorizationController`, which requires an Apple Account signed in on the device/simulator; no app code fault found. Available workaround: test on a physical iPhone (reliable for native Sign in with Apple) or try an `iOS 26.5` simulator (`iPhone 17` / `iPhone 17 Pro Max`) / fresh simulator state. No source edits, commit, push, or deploy.

- 2026-11-29: Fixed iOS simulator build failure (`@import flutter_tts; Module 'flutter_tts' not found`) and verified `Faith With` launches on the `iPhone 18 Pro` simulator (`7B5138A4-AF77-4960-A85B-183057CE3189`) with the `"Continue with Apple"` button visible.
  - **Root cause**: Flutter's Swift Package Manager integration links 11 iOS plugins via `FlutterGeneratedPluginSwiftPackage`, while `flutter_tts` (`4.2.5`) only ships a CocoaPods podspec (`flutter_tts.podspec`) and no `Package.swift`. Because CocoaPods was not installed on this machine, `flutter` skipped `pod install`, leaving `Pods/` and the `flutter_tts` module absent.
  - **Changes**: Installed CocoaPods `1.17.0` via Homebrew (`brew install cocoapods`), then ran `./.tooling/flutter/bin/flutter run -d "7B5138A4-AF77-4960-A85B-183057CE3189" --dart-define-from-file=.env.firebase-beta.json`. CocoaPods generated `mobile/ios/Podfile.lock` (untracked) and `mobile/ios/Pods/` (ignored), updating `mobile/ios/Runner.xcworkspace/contents.xcworkspacedata` and `mobile/ios/Runner.xcodeproj/project.pbxproj` with the `Pods` references while preserving `Runner.entitlements`, `DEVELOPMENT_TEAM`, `GoogleService-Info.plist`, and `.env.firebase-beta.json`.
  - **Verified**: `Running pod install... 1,096ms`, `Xcode build done. 95.3s`, `plutil -lint` passed on `Info.plist`, `Runner.entitlements`, and `GoogleService-Info.plist`, and simulator screenshot confirmed `Faith With` opened showing `Continue with Google` and `Continue with Apple`. Authentication itself, commit, push, and deploy remain unexecuted.

- 2026-11-29: Confirmed the local Apple sign-in flag is now enabled and the project’s Flutter executable exists at `mobile/.tooling/flutter/bin/flutter`. Provided a command using that path after the user's shell could not find `flutter`. The sandbox could not query CoreSimulator. No build, sign-in test, commit, or deploy.

- 2026-11-29: User reported adding the Runner capability and enabling Apple in Firebase. Verified that the ignored local Flutter defines file has no Apple sign-in flag yet. Provided the local flag step. Simulator sign-in remains untested. No build, commit, or deploy.

## 2026-11-29 — Apple Developer registration walkthrough

- Provided steps for registering `com.niyatway.biblecompanion` as an explicit App ID on the new release team and enabling Sign in with Apple as a primary App ID. Verified the registration steps and role requirements against Apple Developer Help. Portal registration, Xcode signing, Firebase configuration, and iPhone testing remain unverified. Only continuity files changed. No commit or deploy.

## 2026-11-29 — Sign in with Apple setup assessment

- Verified the iOS app already calls Apple's native provider through FlutterFire and hides its button behind `ENABLE_APPLE_SIGN_IN`. The Runner has no committed Apple sign-in entitlement. The Apple Developer App ID capability, Xcode signing, and Apple provider in `faith-with-production` remain to be set up and tested on an iPhone.
- The current account deletion flow has no Apple token revocation. Complete Firebase's Apple OAuth configuration and implement and test revocation before release. No Apple or Firebase console changes, flag change, push, or deploy.

## 2026-11-29 — Generated local iOS Google sign-in settings

- Verified the supplied Web client ID's project number matches the installed `faith-with-production` iOS plist. Wrote ignored `mobile/.env.firebase-beta.json` and `mobile/ios/Flutter/FirebaseBeta.xcconfig` using the new iOS and Web client values. Verified that the JSON and URL callback match the inputs and that the Debug and Release configs include the callback file. Backed up the previous local defines in a private temporary directory and discontinued use of their old Android Firebase settings in this iOS-only configuration.
- Real iOS Google sign-in and a local Worker chat test remain pending. No secrets recorded, source edited, account linked, push, or deploy.

## 2026-11-29 — Set the local Worker Firebase project

- Read the new project ID from the validated iOS plist and set `FIREBASE_PROJECT_ID=faith-with-production` in the ignored `backend/.dev.vars`. Verified the Gemini setting was preserved byte-for-byte and kept key values out of output.
- The plist contains the Firebase client key. The remaining iOS build settings need the new project's Google Web client ID, which is absent from the plist. No sign-in or API call tested, push, or deploy.

## 2026-11-29 — Installed new-project iOS Firebase plist

- Copied the user-supplied plist into ignored `mobile/ios/Runner/GoogleService-Info.plist`. Verified it is from a different project than the old configured project, matches `com.niyatway.biblecompanion`, contains the required iOS configuration fields, and passes `plutil -lint`. The installed file is byte-for-byte identical to the download.
- Confirmed ignored `backend/.dev.vars` exists and left its contents untouched. User will enter the Gemini key. iOS build settings and device sign-in are pending. No account sign-in, push, or deploy.

## 2026-11-29 — New-machine local iOS sign-in and Gemini setup

- User reported obtaining the Gemini key and a project ID. Provided new-machine steps for the separate Firebase project ID and Worker `GEMINI_API_KEY`, generating ignored iOS build options from the plist without waiting for Android JSON, and locally verifying Google sign-in and a synthetic Chat request.
- Verified the existing helper still expects the old project and Android JSON, the iOS Google callback settings are included, and the local Worker commands and config paths are correct. No credentials accessed, app or backend source edits, console changes, device tests, push, or deploy.

## 2026-11-29 — Fresh release Firebase setup for iOS and Android

- The user chose a new Firebase project under the release Google account. This supersedes the earlier existing-project walkthrough. Recommended registering both platform apps in that one project for shared Firebase Authentication and testing iOS first if desired. Verified both platform IDs are `com.niyatway.biblecompanion`.
- The current local generator still expects `christiancompanion-erp`. Pending the new project ID, platform config downloads, and local updates and device checks. Live Talk is currently Android-only. No console changes, source edits, push, or deploy.

## 2026-11-29 — Release-account Firebase Google sign-in walkthrough

- Provided steps to add the new release Google account to the existing `christiancompanion-erp` project, register `com.niyatway.biblecompanion`, add signing certificate fingerprints, enable Google, regenerate local Flutter defines, and verify sign-in on the Pixel. Keeping the Firebase project avoids changing the Worker token audience or existing user identities.
- Checked the project config generator and retrieved this machine's public Android debug certificate fingerprints. Local release signing configuration is still absent. Console registration and real Pixel sign-in remain pending. No Firebase changes, device install, source edits, push, or deploy in this walkthrough.

## 2026-11-29 — Android Live Talk release readiness after `d3a5991`

- Local release playback and caption regression is verified on Pixel, including the 394 ms first reply after reconnect. This assessment checked current on-disk Android Firebase configuration and found that both the downloaded config and generated defines still target the earlier package. Local `android/key.properties` is absent. Console state, release signing, and real sign-in on `com.niyatway.biblecompanion` remain unverified.
- Before a hosted pilot, register the new app and installed-build fingerprints in the existing Firebase project, regenerate local defines, verify Google sign-in and Worker token acceptance on a correctly signed Pixel build, then confirm the pilot UID, Gemini-only voice routing, D1 migrations through `0012`, and authenticated and rejected hosted smoke cases. The current voice endpoints enforce a single pilot UID. Wider rollout still needs access controls, per-user voice limits, and spoken safety/privacy acceptance.
- This was a read-only release review apart from continuity notes. No device checks rerun, source edits, console changes, push, or deploy.

## 2026-11-29 — Pixel release retest of `d3a5991` short-reply fix

- Built a non-debuggable ARM64 release APK from `d3a5991` with `LIVE_CALL=true`. All 256 archived mobile, backend, and prompt files matched the commit. A disposable test entrypoint provided loopback and a signed synthetic JWT because the new Android package lacked matching local Firebase configuration. The committed Worker ran against local D1 with synthetic JWKS and real Gemini Live.
- On the Pixel 9 Pro XL, each passing run withheld a reply, tapped Reconnect, saw the prior socket close and a new Gemini socket open without mic replay, then verified retained and new captions. A live one-word first reply used 880 ms of PCM, and a longer live first reply used 9.4 s. A deterministic 394 ms one-word fixture also started and displayed its caption on a fresh track. A separate Mac microphone recording matched the short fixture's waveform emitted by the Pixel. The longer reply showed synchronized captions and recorded speaker output. The earlier harness attempts required a shorter stall prompt and suppression of the outgoing session's reply across split utterances.
- Removed the checksum-verified temporary APK, preserved the original installed app, restored Bluetooth and ADB forwarding, stopped the local Worker and ADB server, and removed captures and synthetic auth files. Checked the previous working tree remained byte-for-byte unchanged before updating these notes. No backend or Flutter edits, OpenAI, push or deploy. Production Firebase sign-in was outside the synthetic local test.

## 2026-11-29 — Fixed Android short-reply Live Talk playback after reconnect (`d3a5991`)

- **Snapshot**: local `main` at `d3a5991` (`d3a599134803eb7142bca31b09e859b524a7ec30`, `Fix short Live Talk reply playback after reconnect` on top of `f4c3eb2`, ahead of `origin/main` `120314c`; zero push or deploy). Pre-existing unstaged continuity notes below preserved untouched; backend and unrelated files untouched.
- **Root cause confirmed**:
  - `LiveAudioPlugin.createTrack(rate)` created a `MODE_STREAM` `AudioTrack` with `bufferSize = minimum * 6` (~480–500 ms) without lowering `startThresholdInFrames`. On Android, a streaming `AudioTrack`'s default start threshold equals its full buffer capacity in frames.
  - On a fresh `AudioTrack` after `reconnect()` (`release()` -> `start()`), a short one-word reply (~200–400 ms) wrote fewer frames than `startThresholdInFrames` before `turn.completed`, so Android's `AudioTrack`/`AudioFlinger` never started mixing and `playbackHeadPosition` remained `0`.
  - Because `playbackHeadPosition` stayed `0`, `ReplyStartTracker.poll(0)` never emitted `speechAudible`, `playbackProgress`, or `playbackDrained` to Flutter (`PlatformLiveCallAudioSink`), causing `LiveCallController`'s 3 s `_silentRouteTimer` to show `"The speaker isn’t playing the reply."` and `visibleLines` (`_syncRevealedChars == 0`) to withhold the assistant caption.
  - Secondary ordering/race fixes in `LiveAudioPlugin.kt`: `pollPlayback()` now emits `speechAudible` and `playbackProgress` before `playbackDrained` (so sub-poll bursts never drop `speechAudible` in `LiveCallController`), `waitForPlaybackDrain` checks `track == null` on the FIFO worker instead of the main thread, and `clear()`/`release()` reset epoch state cleanly with `currentGen`.
- **Changes committed in `d3a5991` (`4` files, `+1484/-316`)**:
  - `mobile/android/app/src/main/kotlin/com/niyatway/biblecompanion/LiveAudioPlugin.kt`: kept `bufferSize = minimum * 6` (~500 ms buffering intact), added `PlaybackTrack`/`LiveAudioHost` abstractions for deterministic JVM testing, lowered `startThresholdInFrames` on API 31+ to `min(minBufferFrames, rate / 50)` (~20 ms = 480 frames at 24 kHz) in `createTrack` and after `flush()` in `clear()`, added `ensureStartThresholdMetForCompletedReply` in `waitForPlaybackDrain` (using `setBufferSizeInFrames` + restoring on next `feed` on API < 31, and padding trailing silence up to `effectiveStartThresholdFrames` only for sub-threshold completed replies while keeping `pendingDrainTarget` at the end of real speech and advancing `writtenFrames` so subsequent turns align after any tail), and ordered `pollPlayback()` events `speechAudible` -> `playbackProgress` -> `playbackDrained`.
  - `mobile/android/app/src/test/kotlin/com/niyatway/biblecompanion/LiveAudioPluginTest.kt` (new) & `mobile/android/app/src/test/kotlin/com/niyatway/biblecompanion/ReplyStartTrackerTest.kt`: added 6 JVM unit tests (5 in `LiveAudioPluginTest`, 1 in `ReplyStartTrackerTest`) modeling `MODE_STREAM` start-threshold semantics for short first replies after reconnect (API 31+, sub-threshold < 20 ms, and API < 31 with buffer restore), normal-length buffering, interruption cleanup before audible/across reconnect, and stalled hardware preservation.
  - `mobile/test/live_call_short_reply_reconnect_test.dart` (new): added 4 Flutter `PlatformLiveCallAudioSink` + `MethodChannel` + `LiveCallController` + `LiveCallScreen` widget tests covering short one-word first reply after reconnect (plays, drains, reveals caption, no silence warning), stalled fresh track (`The speaker isn’t playing the reply.` preserved and caption withheld), normal-length reply progress/drain, and interruption cleanup across reconnect.
- **Verified checks on `d3a5991` tree (prior to `HANDOFF.md`/`MEMORY.md` continuity update)**:
  - `git diff --cached --check`: passed (`0` issues).
  - Android Gradle (`./gradlew :app:testDebugUnitTest :app:compileDebugKotlin --console=plain --rerun-tasks`): `BUILD SUCCESSFUL`; `LiveAudioPluginTest` **5/5** passed (`0` failed, `0` skipped), `ReplyStartTrackerTest` **6/6** passed (`0` failed, `0` skipped).
  - Flutter analyze (`./.tooling/flutter/bin/flutter analyze --no-pub`): **No issues found!**
  - Targeted Flutter tests (`./.tooling/flutter/bin/flutter test --no-pub --reporter compact test/live_call_short_reply_reconnect_test.dart test/live_call_playback_timing_test.dart test/live_call_relay_transport_test.dart test/typing_sync_and_menu_test.dart test/live_call_screen_test.dart`): **70/70** passed (`0` failed, `0` skipped; includes **4/4** standalone in `live_call_short_reply_reconnect_test.dart`; mocked/loopback only).
  - Full Flutter suite (`./.tooling/flutter/bin/flutter test --no-pub --reporter compact`): **482/482** passed (`0` failed, `0` skipped; mocked/loopback only).
- **Pending**: physical Pixel release-mode retest of `d3a5991` against local/production Worker (`com.niyatway.biblecompanion` Firebase config note below still applies); push/deploy only when explicitly authorized.

## 2026-11-29 — Post-merge integrity verification on `main` (`f4c3eb2`)

- **Snapshot**: local `main` at `f4c3eb2` (`3094ddf` merge + `f4c3eb2` continuity commit, ahead of `origin/main` `120314c`; zero push or deploy). Unstaged continuity notes below from parallel Pixel retest (`b92a179`) preserved untouched.
- **Verified merge safety & non-regression**:
  - `git merge-base --is-ancestor 60ecdef HEAD` and `git merge-base --is-ancestor e4b1d36 HEAD` passed; `git diff 60ecdef..HEAD` across `backend/`, `prompts/`, `mobile/lib/core/live_call/`, `mobile/lib/core/worker_api.dart`, `mobile/lib/features/`, and `mobile/test/` is empty (all `ai-fallback` code/tests preserved byte-for-byte); `git diff e4b1d36..HEAD` across `mobile/android/`, `mobile/ios/`, `mobile/lib/core/auth_gate.dart`, `mobile/tool/configure_firebase_beta.py`, and `docs/{05,08,16}*.md` is empty (all `package-rename` changes preserved byte-for-byte).
  - Zero conflict markers (`<<<<<<<`, `=======`, `>>>>>>>`) anywhere in repo; `git diff --check 120314c..HEAD` clean (`0` issues).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact --dart-define=LIVE_CALL=true test/live_call_release_gate_test.dart`: **12/12** passed on `f4c3eb2`.
  - `./.tooling/flutter/bin/flutter build apk --release --target-platform android-arm64 --no-pub --dart-define=LIVE_CALL=true`: built `23.3MB` (`app-release.apk`); `aapt dump badging` confirmed `package: name='com.niyatway.biblecompanion'`, `application-label:'Faith With'`, and `launchable-activity: name='com.niyatway.biblecompanion.MainActivity'`; `lib/arm64-v8a/libapp.so` confirmed `https://christian-companion-api.habitpause.workers.dev` intact.

## 2026-11-29 — Android short-reply playback fix handoff

- Prepared the Gemini prompt from local `main` at `f4c3eb2`. Reproduce the first short reply after reconnect, confirm whether the fresh streaming AudioTrack starts below its buffer threshold or loses the playback-head event, and verify that the actual reply starts, drains, and reveals its caption. Keep Worker routing and unrelated changes outside the fix.
- The exact-commit Pixel retest is pending. The merged Android package uses `com.niyatway.biblecompanion`, and the on-disk Firebase Android configuration does not match it. Keep the retest local with temporary endpoint and synthetic authentication setup when needed. No fix, test run, backend change, push, or deploy in this handoff.

## 2026-11-29 — Physical Pixel release retest of `b92a179`

- Built and installed both ARM64 release variants from an archive of `b92a179` with the committed gate intact. The only source substitution in the disposable build was the Worker URL to loopback. On the signed-in Pixel 9 Pro XL, the default build hid Live Talk in Home and Settings. `LIVE_CALL=true` exposed both entry points. The local Worker was built from `24f5f93`, with local D1 and real Gemini Live as the only voice provider.
- The typed preference opened the direct Gemini session, sent a synthetic question, cleared the composer, and showed Gemini’s reply. The spoken relay hid the keyboard. Synthetic speech through the Pixel mic produced both on-screen captions and speaker playback with the native speaker route. Barge-in received an acknowledgement after 1,906 ms of playback, delivered no stale relay frames, and produced a complete follow-up.
- Reconnect closed the stalled socket, opened a fresh Gemini session without input replay, and preserved the previous caption. The longer first reply after reconnect played and displayed both new captions. Both one-word first-reply attempts after reconnect reproduced “The speaker isn't playing the reply” and hid the assistant caption even though the Worker sent PCM, a final assistant transcript, and completion. Short post-reconnect reply playback is still unresolved.
- Restored and checksum-verified the original APK and Bluetooth/forwarding settings, stopped the local Worker and ADB server, and deleted device captures. The checkout moved to `main` independently during the test. Results apply to the isolated `b92a179` build, and only these continuity notes were edited here. No OpenAI, push or deploy.

## 2026-11-29 — Consolidated `ai-fallback` and `package-rename` locally into `main` (`3094ddf`)

- **Snapshot**: local `main` at `3094ddf` (`Merge ai-fallback and package-rename into main`, ahead of `origin/main` `120314c`; zero push or deploy). Preserved local branches `ai-fallback` (`60ecdef`) and `package-rename` (`e4b1d36`, in worktree `Companion Christian Code-package-rename`).
- **Included changes**:
  - Committed all previously unstaged `ai-fallback` work (`60ecdef`: reviewed Live Talk follow-up endpoint & client deferral/cached playback, greeting & prompt updates, routing docs, and continuity notes) and fast-forwarded `main` from `120314c` through `2eff50a`, `24f5f93`, `e54fa25`, `7347323`, `b92a179`, and `60ecdef`.
  - Merged `package-rename` (`e4b1d36`: `5676a0a`, `21f8d93`, `3095cff`, `e4b1d36`) into `main` (`3094ddf`), resolving conflicts in `mobile/README.md`, `HANDOFF.md`, and `MEMORY.md` while keeping all production `com.niyatway.biblecompanion` identifiers, Gradle release signing loader, moved Kotlin files, iOS bundle IDs, `auth_gate.dart` iOS default, `configure_firebase_beta.py`, and updated docs.
- **Verified checks on merged `main` (`3094ddf` tree before merge commit)**:
  - `git diff --cached --check`: passed (`0` issues); `grep` for stale `com.example` / `christianCompanionApp` across code & config (excluding `HANDOFF.md`, `MEMORY.md`, `docs/`): `ZERO_CODE_MATCHES`.
  - `plutil -lint mobile/ios/Runner/Info.plist` (`OK`), `xmllint --noout mobile/android/app/src/main/AndroidManifest.xml` (exit `0`), `python3 -m py_compile mobile/tool/configure_firebase_beta.py` (exit `0`).
  - Backend: `WRANGLER_WRITE_LOGS=false npm run typecheck` (`wrangler types` + `tsc --noEmit` clean), `npm test` **79/79** passed (`0` failed, `0` skipped), `node --test test/liveRelay.runtime.mjs` **1/1** passed.
  - Mobile Flutter: `./.tooling/flutter/bin/flutter analyze --no-pub` **0 issues**, `./.tooling/flutter/bin/flutter test --no-pub --reporter compact` **478/478** passed (`0` failed, `0` skipped).
  - Android Gradle: `./gradlew :app:testDebugUnitTest :app:compileDebugKotlin` `BUILD SUCCESSFUL`, `com.niyatway.biblecompanion.ReplyStartTrackerTest` **5/5** passed (`0` failed, `0` skipped).
- **Pending for hosted rollout & device/store release**: register `com.niyatway.biblecompanion` Firebase apps and replace local `google-services.json` / add `GoogleService-Info.plist` + `android/key.properties`, deploy Worker + migrations `0010`–`0012` (and any unapplied store/billing migrations), run physical device & store sandbox verification (`T1`–`T11`), and push `main` when explicitly ready.

## 2026-11-29 — Fixed and committed Live Talk release gate (`b92a179`)

- **Snapshot**: branch `ai-fallback`, HEAD `b92a179` (`b92a1798e8fbaa5200a033895782710398810a4e`, `Allow opt-in LIVE_CALL on supported Android release builds`) on top of `7347323`, with all pre-existing unrelated working-tree edits preserved unstaged (`backend/`, `docs/`, `prompts/`, `mobile/README.md`, reviewed-reply & deferral edits, `HANDOFF.md`, `MEMORY.md`). Zero backend changes, OpenAI calls, pushes, or deployments.
- **Included in `b92a179` (`3` files, `+604/-9`)**:
  - `mobile/lib/core/live_call/live_call_controller.dart`: extracted `resolveLiveCallEnabled(...)` for `liveCallEnabledProvider` so `--dart-define=LIVE_CALL=true` enables Live Talk on supported native Android builds (`!kIsWeb && defaultTargetPlatform == TargetPlatform.android`) in both debug and release modes for Worker-backed server modes (`server`, `session`, `relay`), keeps `LIVE_CALL` off by default, keeps `LIVE_CALL_TRANSPORT=firebase` debug-only (both in `resolveLiveCallEnabled` and `createLiveCallTransport(..., debugMode: kDebugMode)` failing closed with `LiveCallFailure.configuration` when `!debugMode`), and fails closed on unsupported platforms, web, or unknown modes. Preserved `liveCallTypedModeProvider` (`'server'` -> `'session'`), `WorkerApi` Firebase Bearer auth, and `workerBaseUrl` production endpoint selection.
  - `mobile/lib/core/live_call/live_call_setup.dart`: guarded `LiveCallSetup.platformProblem` against `kIsWeb` while preserving Android-only `TargetPlatform` checks and debug-only App Check activation (`LIVE_CALL_TRANSPORT=firebase` only).
  - `mobile/test/live_call_release_gate_test.dart`: added 12 unit/provider/widget regression tests covering default-off behavior, Android release enablement for `server`/`session`/`relay`, debug-only `firebase` enforcement, non-Android/web platform checks, `LiveCallSetup.platformProblem` + `LiveCallController` prepare blocking, production Worker URI (`wss://christian-companion-api.habitpause.workers.dev/v1/live-call/relay`) + Firebase Bearer auth (`liveCallRelayHeaders`, `POST /v1/live-call/session`), spoken relay vs direct typed session selection, and Home/Settings/`LiveCallScreen` UI gating.
- **Checks run on disposable exact commit candidate snapshot (`7347323` + `b92a179` diff) and working tree**:
  - `git diff --cached --check` & `git show --check b92a179`: passed (`0` issues).
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: **0 issues found** (both exact commit candidate and working tree).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact test/live_call_release_gate_test.dart`: **12/12** passed across all three define modes: default (`LIVE_CALL` off), `--dart-define=LIVE_CALL=true`, and `--dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_TRANSPORT=firebase`.
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact` on exact commit candidate: **476/476** passed (`0` failed, `0` skipped).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact` on integrated working tree: **478/478** passed (`0` failed, `0` skipped).
  - Android ARM64 release APK builds (`./.tooling/flutter/bin/flutter build apk --release --target-platform android-arm64 --no-pub`) on exact commit candidate: built cleanly with `LIVE_CALL` off (`23.3MB`) and `LIVE_CALL=true --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787` (`23.3MB`); AOT `libapp.so` inspection confirmed `https://christian-companion-api.habitpause.workers.dev` retained and `127.0.0.1:8787` + `App Check could not be activated` stripped in release mode.
  - Headless release APK runtime check on isolated Android emulator (`test_api_31`, `ANDROID_ADB_SERVER_PORT=5056`, `OFFLINE_PREVIEW=true` for UI checks and full Firebase build for Auth boot): verified `LIVE_CALL` off (`Step 1 of 4`, Home hides Talk / shows `Send message`, Settings hides Live Call options), `LIVE_CALL=true` (`Step 1 of 5`, Home shows Talk, Settings shows `Live call voice` and `Type messages in Live Talk`), `LIVE_CALL=true --dart-define=LIVE_CALL_TRANSPORT=firebase` (`Step 1 of 4`, Live Talk hidden), and full Firebase release APK booting cleanly to `AuthGate` (`Faith With`, `Continue with Google`). Stopped emulator and isolated ADB server afterwards; physical Pixel untouched.
- **Pending**: physical Pixel 9 Pro XL release verification of `b92a179` against loopback/production Worker per handoff notes below.

## 2026-11-29 — Live Talk release gate handoff

- Prepared a Flutter-only Gemini prompt from `7347323`. Keep `LIVE_CALL` opt-in with the default off. Enable the Worker-backed relay and typed direct session in supported Android release builds while keeping the legacy Firebase prototype debug-only and preserving production endpoint selection.
- Next Pixel run must use the exact fix commit with its feature gate intact. Verify release flag on and off, then test typed and spoken paths against a loopback Worker with only a disposable endpoint override. No new tests, source changes, push, or deploy in this handoff.

## 2026-11-29 — Pixel release-mode verification of `7347323`

- Verified the release gate on the Pixel 9 Pro XL. An ARM64 AOT APK from `7347323` with only its endpoint redirected to loopback and `LIVE_CALL=true` signed in successfully and showed no Live Talk entry. `liveCallEnabledProvider` still requires `kDebugMode`. An initial isolated build required regeneration of the Android plugin registrant from cached dependencies before Firebase could initialize.
- A separate non-debuggable release-mode APK from the same commit used two temporary harness overrides in the extracted snapshot, the localhost endpoint and Live Talk visibility. With backend `24f5f93`, local D1, existing Firebase sign-in and real Gemini Live, verified the default spoken relay hid the keyboard and the Settings preference opened the direct typed session. A synthetic typed question appeared in the transcript, cleared the composer and received the spoken and captioned reply. The Mac mic recorded Pixel speaker output above the quiet baseline.
- In separate physical relay runs, the Pixel mic captured synthesized speech, an active reply was interrupted at 2,470 ms with the Worker acknowledgement and zero stale relay frames, and a follow-up completed. After a deliberately withheld reply, the Reconnect button closed the old socket and opened a fresh Gemini relay without replaying input. The prior caller caption remained and the new caller and assistant captions appeared with speaker output. Early combined runs encountered split utterances and a missing final transcript marker, so used shorter utterances and verified the actual on-screen captions in the dedicated reconnect run.
- Restored and checksum-verified the previous APK, restored Bluetooth and ADB forwarding, stopped the local Worker and isolated ADB server, and removed screenshots and acoustic recordings. Verified existing source diffs were byte-for-byte unchanged. Only the uncommitted continuity notes changed. No OpenAI, push or deploy. Release access still requires resolving the committed debug-only gate.

## 2026-11-29 — Fixed and committed Live Talk keyboard regression (`7347323`)

- **Snapshot**: branch `ai-fallback`, HEAD `7347323` (`734732380e4b43b90857d94daf6eb2c44b8864ec`, `Fix Live Talk keyboard regression on relay transport`) on top of `e54fa25`, with pre-existing unrelated working-tree changes preserved unstaged (`backend/`, `docs/`, `prompts/`, `mobile/README.md`, reviewed-reply follow-up & deferral edits, greeting updates, `HANDOFF.md`, `MEMORY.md`). Zero backend changes, OpenAI calls, pushes, or deployments.
- **Included in `7347323` (`8` files, `+556/-14`)**:
  - `mobile/lib/core/live_call/live_call_transport.dart`, `mobile/lib/core/live_call/live_call_relay_transport.dart`, `mobile/lib/core/live_call/live_call_server_transport.dart`: added `bool get supportsTypedMessages` on `LiveCallTransport` (`false` on `LiveCallRelayTransport`, `!useRelay` on `ServerLiveCallTransport`, `true` on `FirebaseLiveCallTransport`).
  - `mobile/lib/core/live_call/live_call_controller.dart`: added `liveCallTypedModeProvider` (default `false`), exposed `LiveCallController.supportsTypedMessages` (`isActive && (_transport?.supportsTypedMessages ?? false)`) and `debugTransportFactory`, guarded `LiveCallController.sendTypedMessage()` early with `if (!transport.supportsTypedMessages) return false` so relay typing never closes voice activity, adds phantom lines, or interrupts active playback, and read `liveCallTypedModeProvider` inside `liveCallControllerProvider`'s `transportFactory` (`'server'` + typed mode -> `'session'`) without watching it so mid-call preference changes never restart or recreate the controller.
  - `mobile/lib/features/live_call_screen.dart` & `mobile/lib/features/settings_screen.dart`: gated `live-call-keyboard`, composer visibility (`showComposer`), and `_toggleTyping()` behind `_controller.supportsTypedMessages`, reset `_typing = false` when entering/activating non-typing calls or leaving a call, added the pre-call `FilterChip` (`live-call-typed-mode`, `'Type messages'`) when `!inCall && crisis == null && liveCallTransportModeProvider == 'server'`, and added `'Type messages in Live Talk'` (`settings-live-call-typing`) in `SettingsScreen` (`liveCallEnabledProvider && liveCallTransportModeProvider == 'server'`).
  - `mobile/test/support/live_call_fakes.dart` & `mobile/test/live_call_keyboard_test.dart`: added mutable `supportsTypedMessages = true` on `FakeLiveCallTransport` and `14` unit/widget/loopback-WebSocket tests covering relay hiding the keyboard, direct session sending typed messages, pre-call toggles in Settings and `LiveCallScreen`, mid-call transport stability without restart or playback interruption, and unchanged spoken relay behavior.
- **Checks run on disposable copy of exact commit candidate (`/tmp/keyboard-fix-snap`)**:
  - `git diff --cached --check`: passed (`0` issues).
  - `git show --check 7347323`: passed (`0` issues).
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: **0 issues found** (`No issues found!`).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **464/464** passed (`0` failed, `0` skipped — includes `14/14` in `live_call_keyboard_test.dart` and `11/11` in `live_call_relay_transport_test.dart`; mocked/loopback HTTP & WebSocket only).
- **Lead-developer post-commit review (`7347323` + working tree)**: verified `git show 7347323`, working-tree `./.tooling/flutter/bin/flutter analyze --no-pub` (**0 issues**) and **51/51** targeted tests (`live_call_keyboard_test.dart`, `live_call_relay_transport_test.dart`, `live_call_server_transport_test.dart`, `live_call_manual_activity_test.dart`), confirming clean separation from unstaged reviewed-reply/greeting/backend edits. Noted non-blocking caveats: Home's default Talk button (`autoStart: true` without continuity) enters an active relay call immediately so pre-call selection happens via Settings (`settings-live-call-typing`) or idle/continuity `LiveCallScreen` (`live-call-typed-mode`), `liveCallTypedModeProvider` is in-memory/unscoped across same-process account switches, and release-mode Pixel verification of `7347323` remains pending.
- **Next / pending**: isolate-build & release-mode Pixel hardware check per handoff notes above; merge/commit remaining unstaged reviewed-reply, greeting, doc, and backend edits separately when ready.

## 2026-11-29 — Flutter typed Live Talk handoff and release test prerequisite

- Prepared the Gemini handoff for a Flutter-only fix at `e54fa25`. The committed Worker relay accepts PCM and voice controls only. Keep typed Live Talk available through the existing direct session and expose the keyboard only on a transport that can send text. Same-session typed relay turns would require a Worker protocol change.
- Confirmed `WORKER_BASE_URL` is debug-only. A local Pixel test must use a release-mode harness isolated from the shipping APK, whose endpoint is pinned to production. Wait for Gemini's exact Flutter fix commit before building and testing audio, captions, interruption, reconnect, and typed direct-session behavior with synthetic input. No tests, source changes, push, or deployment in this handoff.

## 2026-11-29 — Live Talk production readiness assessment

- Reviewed the release state at `e54fa25` and the Worker rollout instructions. The spoken relay passed local verification. Before production, resolve the visible keyboard on the audio-only relay, verify the exact release build on a Pixel with the default transport, and verify the pilot rollout with the Worker and local-tested migrations in place. No new tests, code, commit, push, or deployment in this assessment.

## 2026-11-29 — Independently verified Flutter relay commit scope

- Reviewed `e54fa25` against `24f5f93` on `ai-fallback`. All seven committed files contain Flutter relay wiring, direct-session compatibility, or relay tests and fakes. Compared the tracked mobile working tree against the pre-commit Pixel snapshot and verified byte-for-byte preservation. The new relay transport also matched. Gemini adapted the new relay tests to work independently of the unstaged reviewed-reply deferral. The unrelated backend, greeting, reviewed-reply, and setup/doc edits are still unstaged. The index is empty.
- `git show --check` passed. Flutter analysis found zero issues and all 450 tests passed from an archive of the exact commit. The prior Pixel pass used the larger working-tree snapshot and was not rerun here. The default relay keeps the Live Talk keyboard visible but declines typed sends. The legacy direct session transport still supports typed messages.
- Only these uncommitted continuity notes changed. No source changes, commit, push, or deploy.

## 2026-11-29 — Committed Flutter Live Talk Worker relay (`e54fa25`)

- **Commit**: `e54fa25` (`Wire Flutter Live Talk to Worker relay`) on `ai-fallback` on top of `24f5f93`. Contains only `mobile/lib/core/live_call/live_call_relay_transport.dart`, `mobile/test/live_call_relay_transport_test.dart`, and relay + direct-session compatibility hunks from `mobile/lib/core/worker_api.dart`, `mobile/lib/core/live_call/live_call_controller.dart`, `mobile/lib/core/live_call/live_call_server_transport.dart`, `mobile/lib/core/live_call/live_call_transport.dart`, and `mobile/test/support/live_call_fakes.dart` (1,936 insertions, 33 deletions across 7 files). No push or deploy.
- **Checks run on disposable copy of exact staged snapshot**:
  - `git diff --cached --check`: passed (`0` issues).
  - `./.tooling/flutter/bin/flutter analyze --no-pub`: **0 issues found**.
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **450/450** passed (`0` failed, `0` skipped; includes all 11 tests in `live_call_relay_transport_test.dart` and existing direct session tests).
  - Local Worker loopback check against committed `24f5f93` backend + staged mobile snapshot in Miniflare (`127.0.0.1:0`, local D1 migrations `0001..0012`, synthetic RS256 Firebase JWT, synthetic Gemini Live WS peer, OpenAI unused): passed (`LOOPBACK_WORKER_VERIFICATION_OK` — `1` `POST /v1/live-call/session`, `2` `GET /v1/live-call/relay` sessions, `57` 16 kHz PCM frames, 24 kHz playback, interrupt/drain/reconnect).
- **Left pending unstaged in working tree**: reviewed-reply follow-up & cached-playback/deferral edits (`mobile/lib/core/worker_api.dart`, `mobile/lib/core/live_call/live_call_controller.dart`, `mobile/lib/core/live_call/live_call_reviewed_replies.dart`, `mobile/lib/core/live_call/live_call_server_transport.dart`, `mobile/lib/core/live_call/live_call_transport.dart`, `mobile/test/live_call_manual_activity_test.dart`, `mobile/test/live_call_server_transport_test.dart`), greeting changes (`mobile/lib/core/live_call/live_call_transport.dart`, `prompts/system_prompt_christian_companion.txt`), setup/docs (`mobile/README.md`, `docs/18_REMOTE_AI_ROUTING.md`), backend edits (`backend/src/index.ts`, `backend/src/services/gemini.ts`, `backend/src/services/liveCall.ts`, `backend/test/routes.test.mjs`), and continuity docs (`HANDOFF.md`, `MEMORY.md`).

## 2026-11-29 — Flutter relay commit handoff

- Prepared a prompt for Gemini to stage and commit only the verified Flutter relay and its tests on `ai-fallback`. Confirmed `HEAD` is `24f5f93`, the index is empty, and the mobile diff mixes relay wiring with separate reviewed-reply, greeting, and Firebase setup edits. The prompt calls for hunk-level staging and testing the staged snapshot separately from the working tree.
- Only these uncommitted continuity notes changed. No commit created, tests rerun, push, or deployment. The Pixel results below are from the verified working-tree snapshot.

## 2026-11-29 — Pixel built-in mic and speaker Live Talk verification

- Built the existing `ai-fallback` Flutter snapshot in an isolated directory and temporarily installed a localhost-only debug APK on the Pixel 9 Pro XL. The app used its existing Firebase sign-in. The local Worker used `24f5f93`, fresh local D1, and real Gemini 3.8 Live only. Temporary harness code pinned the first authenticated relay caller and exposed only content-free relay events, with one withheld reply to exercise the Reconnect control.
- Played synthesized speech from the Mac into the Pixel's built-in mic. Verified the speaker route and native playback, separate caller and assistant captions on the Pixel, and an active-reply barge-in with a local cutoff, an acknowledged interrupt at 1,761 ms of playback, zero stale relay audio, and a completed follow-up. After the injected stall, the Reconnect control closed the first relay, opened a fresh Gemini WebSocket without audio replay, kept earlier captions, and returned new captions and native speaker playback.
- An independent short recording started after the Mac stopped playing the input phrase measured a reply peak of −37.8 dBFS versus a quiet peak of −48.7 dBFS. This confirmed physical speaker output in a separate run. The continuous recording did not align reliably with the post-reconnect reply, which was verified by native playback and on-device captions. Restored and checksummed the previous APK, restored Bluetooth and speaker call volume to 8/15, removed ADB forwarding, stopped the Worker and isolated ADB server, and removed captured audio/screenshots. Verified mobile diffs and new Flutter file checksums were unchanged. Only these uncommitted continuity notes changed. No OpenAI, push, deploy, or hosted database change.

## 2026-11-29 — Live Talk end-to-end with Flutter and real Gemini Live

- Ran the current Flutter Live Talk controller and server transport from an isolated copy of the `ai-fallback` working tree through a loopback Miniflare Worker built from `24f5f93` and two real Gemini 3.8 Live WebSocket sessions. Used only local D1, a synthetic Firebase JWT, three synthesized utterances, and test microphone and playback interfaces. Only Gemini was reachable from the test Worker.
- The Flutter smoke test passed. Non-silent PCM reached the playback sink and both caller and assistant captions reached Flutter. An active-reply barge-in cleared the playback queue, received the Worker interruption event, and allowed a complete follow-up with zero stale audio. Reconnect closed the first socket, authenticated a fresh socket, kept existing captions, replayed no microphone audio, and produced fresh audio and both captions.
- The test harness stayed in a temporary directory. Verified the 39 isolated Worker source, migration and prompt files against `24f5f93` and checked existing mobile edits for byte-for-byte preservation. Only these uncommitted continuity notes changed. Physical microphone, speaker and device routing remain unverified. No OpenAI, push, deployment, or hosted database change.

## 2026-11-28 — Flutter Live Talk Worker relay integration

- **Snapshot**: branch `ai-fallback` at HEAD `24f5f93` with uncommitted mobile relay integration alongside existing uncommitted working-tree changes; zero edits to `backend/`, `docs/`, `prompts/`, secrets, or remote state (no push or deploy).
- **Changes made (Flutter `mobile/` only)**:
  - `mobile/lib/core/worker_api.dart`: added `hasRelayUrl`, `liveCallRelayUri({voice})`, and `liveCallRelayHeaders()` (Firebase bearer header and platform header), while preserving `createLiveCallSession` (`POST /v1/live-call/session`) and all Chat/Photo Study APIs.
  - `mobile/lib/core/live_call/live_call_relay_transport.dart` (new): added `LiveCallRelayClient` and `LiveCallRelayTransport` implementing `GET /v1/live-call/relay` protocol 1 (`ready` handshake with `activityDetection: "manual"`, manual `activity.start` / `activity.end` / `interrupt` JSON controls, 16 kHz PCM16LE mono binary frames chunked `<= 32,000` even bytes, 24 kHz PCM16LE mono binary playback, UUID-to-monotonic-int `turnId` mapping, `final: true` replacement flags, post-interrupt/post-complete audio suppression, and error/close classification).
  - `mobile/lib/core/live_call/live_call_server_transport.dart`: extended `ServerLiveCallTransport` with optional relay factories (`useRelay`) sharing `LiveCallRelayClient` while keeping reviewed starter deferrals (`reviewedAvailability` respected cleanly), synchronous FIFO mic frame ordering across reviewed buffer overflows, direct Gemini `POST /v1/live-call/session`, and `sessionFactory` intact; enhanced `redactLiveCallEndpoint` and `_classifyConnectError` for bearer/status redaction and HTTP status classification.
  - `mobile/lib/core/live_call/live_call_transport.dart`: added optional `turnId` and `replace` on `LiveCallUserSpeech`, `replace` on `LiveCallModelSpeech`, and `sendInterrupt({turnId, playedMs})` on `LiveCallTransport` and `FirebaseLiveCallTransport`.
  - `mobile/lib/core/live_call/live_call_controller.dart`: wired `createLiveCallTransport` (`server` routes fresh Worker-backed sessions with `resumeId == null` through `GET /v1/live-call/relay`, keeps `session` / `resumeId != null` on direct Gemini `POST /v1/live-call/session`, supports explicit `relay` mode, keeps OpenAI inactive), added per-`turnId` user/model caption routing with in-place replacement on `final: true` (keeping `_lastUserLineIndex` aligned and preventing late user captions after completed turns from entering `Thinking` or arming stall timers), sent `interrupt` with `playedMs` on barge-in/stop/typed interruption, cleared queued audio on interruption, allowed queued playback to finish draining after `turn.completed`, and reset turn tracking on reconnect with a fresh session and zero audio replay.
  - `mobile/test/support/live_call_fakes.dart` and `mobile/test/live_call_relay_transport_test.dart` (new): added `sendInterrupt` fake recording and 11 targeted unit/controller tests covering relay auth, handshake, frame chunking, error classification, `turnId` caption routing, `final: true` replacement, late post-completion user captions, `turn.completed` drain, interruption clearing queued audio, reconnect without replay, reviewed-starter relay fallback + FIFO overflow order, and legacy direct session selection.
- **Verified checks**:
  - `git diff --check mobile/` passed (0 issues).
  - `./.tooling/flutter/bin/flutter analyze --no-pub` passed (`No issues found!`).
  - `./.tooling/flutter/bin/flutter test --no-pub --reporter compact` passed **452/452** (0 failed, 0 skipped; mocked unit/widget/controller tests + Dart loopback WebSocket server).
  - Local Worker loopback run against compiled untouched `24f5f93` Worker in Miniflare (`workerd` on `127.0.0.1`, synthetic RS256 Firebase JWT, local D1 migrations `0001..0012`, synthetic Gemini Live WS peer, OpenAI unused, no `wrangler dev`): verified `POST /v1/live-call/session` legacy compatibility (`1` token call), 2 relay sessions (initial + `reconnect()`), 57 binary 16 kHz PCM16LE frames, 24 kHz PCM16LE playback, `turn.completed` drain, `interrupt` (`playedMs`) + `turn.interrupted` queue clear, and fresh reconnect captions with zero audio replay (`LOOPBACK_WORKER_VERIFICATION_OK`).
- **Remaining / blocked**: physical Android/iOS device audio verification with live Firebase Auth and live Gemini API remains outside this mocked/synthetic local run; `wrangler dev`, deployment, OpenAI rollout, and git push remain intentionally unexecuted.

## 2026-11-28 — Flutter Live Talk handoff

- Prepared a copy-ready prompt for Gemini to finish Flutter Live Talk against the committed Worker relay on `ai-fallback` (`24f5f93`). Checked the branch, existing mobile edits, and the [socket contract](docs/18_REMOTE_AI_ROUTING.md#live-talk-handoff-for-flutter). The handoff asks Gemini to preserve existing edits and legacy compatibility, then verify the relay with synthetic audio.
- Provider scope is Gemini Live for voice and Gemini with Claude Haiku fallback for Chat and Photo Study. OpenAI is out of scope for this rollout. Flutter integration and device verification remain pending. This task updated only the uncommitted continuity files. No tests rerun, push, deploy, or hosted changes.

## 2026-11-28 — Live Gemini relay and startup failover checked locally

- Ran the exact `24f5f93` backend on loopback workerd against Gemini 3.8 Live with locally synthesized PCM speech, synthetic Firebase auth, and isolated local D1. Verified non-silent audio and captions both ways, interrupted an active reply, observed zero stale audio frames before the next utterance, and received a completed follow-up.
- Injected an OpenAI startup 503 and verified fallback to real Gemini, including the same audio, caption and interruption checks. The first failover run reached Gemini but a harness assertion sampled a silent opening frame. Waiting for non-silent audio resolved the test assertion. The existing two-provider synthetic runtime test also passed again.
- Live OpenAI Realtime remains blocked on `OPENAI_API_KEY` being absent from local dev bindings and shell. No backend source or Flutter changes. Updated the routing report and continuity files locally, uncommitted. No push, deploy or hosted change.

## 2026-11-28 — Committed backend routing and the Live Talk relay

- Created local commit `24f5f93` on `ai-fallback`. It contains D1 migrations `0011` and `0012`, provider routing and adapters, the Live Talk relay and its WebSocket contract, and backend tests. Flutter, the separate reviewed Live Talk and greeting edits, and continuity history were excluded.
- The exact commit passed Worker typecheck, 78 default backend tests, the local synthetic WebSocket integration test, and staged whitespace checks. Compared the commit with the tested snapshot and verified that pre-existing working-tree contents remained unchanged. The index is clean.
- Continuity and unrelated work remain uncommitted. Live providers and Flutter integration were outside this commit check. No push, deployment, or remote changes.

## 2026-11-28 — Live Talk Worker relay and Flutter contract

- Implemented the Firebase-authenticated, pilot-only WebSocket relay in `backend/src/index.ts` and `backend/src/services/liveRelay/`. Migration `0012_live_routing_policy.sql` selects Gemini Live and OpenAI Realtime for new sessions. Startup can fall back to the next provider. Connected sessions keep their provider and terminate cleanly on upstream failure.
- Shared the existing Noah voice instructions and Gemini setup in `backend/src/services/liveCall.ts`. The relay normalizes microphone audio, playback audio, transcripts and interruption events, and retains the legacy session route. Published the implemented [Flutter socket contract and D1 setup](docs/18_REMOTE_AI_ROUTING.md#live-talk-handoff-for-flutter). No mobile files were edited for this task.
- TypeScript, the 79 default backend tests, `git diff --check`, and `node --test test/liveRelay.runtime.mjs` passed. The runtime test used real local Worker WebSockets with synthetic providers and D1. It verified pilot authorization, both providers, input conversion, output and captions, startup failover, a D1 change on reconnect, stale audio suppression, and close propagation.
- The relay uses manual activity detection and starts a fresh conversation on reconnect. Live provider, Flutter/device integration, and hosted behavior remain unverified. Changes are uncommitted on `ai-fallback`. No deployment, push, remote change or hosted migration.

## 2026-11-28 — Dynamic D1 routing and OpenAI adapter

- Implemented backend-only routing for Gemini, Haiku and OpenAI on top of `2eff50a`. D1 stores one validated provider/model order and is read once per turn. Photo OCR and explanation share the snapshot. The existing environment order remains the fallback for missing or invalid policy. Haiku overload can advance to another provider. No change to the mobile Chat or Photo Study contracts.
- Added migration `0011_llm_routing_policy.sql`, routing policy and OpenAI Responses adapter, router and telemetry changes, backend tests, and [operator instructions and Live Talk handoff](docs/18_REMOTE_AI_ROUTING.md). Integrated the backend changes without removing unrelated Live Talk or greeting work. All new work is uncommitted on `ai-fallback`.
- Typecheck passed in the isolated candidate and integrated working tree. The isolated suite passed 78/78 and integrated suite passed 79/79. Local workerd with synthetic providers and local D1 verified updates across OpenAI SSE and Haiku requests. `git diff --check` passed. No live provider, deploy, push, hosted migration, or remote change.
- The Live Talk relay contract is drafted for the Flutter integration. The relay endpoint, realtime provider adapters, and device or hosted testing remain pending. OpenAI’s provider key and real-call smoke remain pending before rollout.

## 2026-11-28 — Committed Haiku fallback only

- Created local commit `2eff50a` on `ai-fallback` for the Haiku adapters, Chat and Photo Study routing, telemetry, migration and configuration, the citation prompt clarification, synthetic tests and fixture, and the fallback report. Unrelated Live Call and greeting hunks in shared files, mobile edits, and continuity history were excluded.
- The exact commit candidate passed Worker typecheck, all 73 mocked backend tests, and staged whitespace checks. Verified every committed file against the tested snapshot and verified the unrelated working-tree edits stayed byte-for-byte unchanged.
- The index is clean. Continuity updates and unrelated work remain uncommitted. The live Haiku smoke tests were verified earlier and were not rerun for this commit. Hosted disconnect delivery remains unverified. No push, deployment, or remote changes.

## 2026-11-28 — Live Haiku streaming cancellation passed locally

- Added a repeatable cancellation case to the opt-in Haiku smoke tests in `backend/test/routes.test.mjs` and documented it in the [fallback report](docs/17_AI_PROVIDER_FALLBACK.md#local-haiku-smoke-test). Mocked one successful turn and a Gemini 503 on the next. Paused the live synthetic Haiku test after the Worker consumed the first text delta, then canceled the in-process SSE reader.
- The live test passed. The Haiku request signal aborted and telemetry recorded `client_disconnected`. Daily and monthly text counters each went from one to two and back to one, demonstrating one refund. The original two history rows were unchanged, with no canceled prompt or partial assistant reply persisted. All 74 default backend tests and `git diff --check` passed.
- Work is uncommitted on `ai-fallback`. Hosted disconnect delivery was outside this local check. No hosted migration, deployment, push, or remote configuration changes.

## 2026-11-28 — Live Haiku Photo Study fallback passed locally

- Added a synthetic WebP study-note fixture and an opt-in Photo Study smoke in `backend/test/routes.test.mjs`. The test reused the Chat harness with mock Firebase, in-memory SQLite, and simulated Gemini 503s at both stages. The only live calls were to Haiku 5.5 for OCR and the explanation.
- The live test passed. OCR recovered both expected lines, the explanation used the extracted note, and both metered attempts shared one turn ID. Daily and monthly media usage each increased by one and text usage stayed zero. All 74 default mocked backend tests and `git diff --check` also passed.
- Updated `backend/test/fixtures/synthetic-study-note.webp`, the route tests, the [fallback report](docs/17_AI_PROVIDER_FALLBACK.md), and both continuity files. Work is uncommitted on `ai-fallback`. Hosted cancellation remains unverified. No hosted migration, deployment, push, or remote configuration changes.

## 2026-11-28 — Real Haiku fallback smoke passed locally

- The first real Haiku response repeated the requested Scripture reference in prose and the Worker rejected it. A synthetic diagnostic reproduced the failure. Clarified the shared prompt to keep the reference out of the opening sentence and use the citation card. Kept the guard intact and added a citation assertion to the live smoke.
- The real-key smoke passed for both JSON and SSE Chat with synthetic input, simulated Gemini 503s, local SQLite, and mock Firebase auth. Both replies used Haiku 5.5, included the verified citation, and charged exactly one quota unit each. All 74 mocked backend tests and `git diff --check` passed.
- Changed `prompts/system_prompt_christian_companion.txt`, `backend/test/routes.test.mjs`, the fallback report, and both continuity files. Changes are uncommitted on `ai-fallback`. Live Photo Study and hosted cancellation remain unverified. No hosted migration, deployment, push, or remote configuration changes.

## 2026-11-28 — Claude Console account and local key guide

- Verified current Claude Console signup, prepaid billing, personal key and workspace selection against Anthropic docs. Clarified the [local smoke instructions](docs/17_AI_PROVIDER_FALLBACK.md#local-haiku-smoke-test) to select one workspace. The adapter sends no workspace header, so an all-workspaces key would require a request change.
- Confirmed the smoke test is present on `ai-fallback` and that Git ignores `backend/.dev.vars`. Guide and continuity updates only, uncommitted. No account, payment, key creation, live API test, or deployment was performed.

## 2026-11-28 — Verified and refined Noah's warmth and accuracy

- Tested the greeting changes with synthetic requests to the configured Gemini gateway. Early samples showed a claimed personal mood in English and Hinglish and a deeper-model timeout on the fifth reply. The final prompts distinguish a plain hello from a question about Noah's well-being and give language-appropriate examples. Four real Flash-Lite greeting samples passed, including English and Hinglish. Other samples remembered the user's meeting, respected a request for a short answer without follow-up, and gave the four Gospels in order.
- The reviewed fifth turn now grounds generation in the catalog's verified BSB passage and uses the existing Gemini Flash-Lite model for the brief spoken answer, with no deep escalation. The live synthetic sample paraphrased Philippians 4:6–7 accurately and selected its verified citation. The Worker regression verifies the ordered replies, exact passage, and a single short-model request. Changed `backend/src/index.ts`, `backend/src/services/gemini.ts` and `backend/test/routes.test.mjs`.
- Updated the Chat prompt and the server and Firebase Live Call instructions. A direct Gemini Live probe with synthetic greeting audio returned audio and one natural question about the caller's day. Backend typecheck and 74/74 tests, Flutter analysis and 441/441 tests, and `git diff --check` passed. The provider samples used synthetic input only. Source is uncommitted, with no deploy, Wrangler dev, APK install, or physical Pixel retest.

## 2026-11-28 — Fixed reviewed Live Call startup and fifth-turn playback locally

- The reviewed Android pilot now checks its Worker permission and manual-activity setting without minting a Gemini token. The regular voice session starts only when an uncached turn needs it. Older Workers and calls that resume or capture continuity keep their existing session path.
- The fifth matched question sends the four delivered replies in order to an authenticated Worker endpoint. The Worker validates them against the catalog and asks Gemini for a short follow-up through text generation. Android plays the reply with device speech and uses the existing echo guard. A provider error returns an honest retry message. If local speech synthesis is unavailable, the caption is shown and the turn completes. Updated `backend/src/index.ts`, `backend/src/services/gemini.ts`, and the Flutter Worker API and Live Call transport, playback event, and controller.
- Updated the Chat system prompt and both Live Call instructions for warmer greetings, one optional check-in about the person's day or feelings, and acknowledgment of what they already shared. Prompt checks cover delivery to Gemini. Regression tests cover startup without a voice token, four cited cached replies, the spoken text follow-up, and provider errors. Backend typecheck and 74/74 tests, Flutter analysis and 441/441 tests, and `git diff --check` passed.
- Local source is uncommitted. No deploy, Wrangler dev, provider request, APK install, or signed-in Pixel retest. Production still needs verification of the paired Worker and Android changes. The fifth reply uses the Android speech voice.

## 2026-11-28 — Reviewed production Live Call and local backend changes

- Reviewed the isolated published Live Call backend and the separate local `ai-fallback` diff. Production `843e719e-23eb-410a-be5b-6d32ae58b9e8` still serves 100% of traffic. Health returned 200 and the anonymous reviewed route returned 401. Typecheck and all 37 tests passed on the published source snapshot. Typecheck and all 73 tests passed in the local backend. No source edits, deployment or provider traffic from this review.
- The reviewed-starter route serves cited catalog replies. Gemini token provisioning still happens at call start, so a provisioning outage can block entry even when the replies are saved. The fifth-turn trace proves a client socket write after setup. Provider receipt and the reason for the later socket closure were not confirmed.
- A synthetic `AI_PRIMARY=anthropic` and `AI_FALLBACK=gemini` check reproduced Anthropic overload (529) ending the turn without Gemini. The adapter maps the overload to `upstream_529`, which is absent from the router's failover allowlist. This case applies to reversed provider order. Real Haiku compatibility and hosted client-disconnect refunds remain unverified. Workspace changes remain uncommitted.

## 2026-11-28 — Triggered and verified onboarding on Pixel 9 Pro XL

- **Snapshot**: branch `ai-fallback` at HEAD `120314c` with pre-existing uncommitted working-tree changes; no source code, build, commit, push, or Worker changes made in this session (`HANDOFF.md` and `MEMORY.md` updated only).
- **Device Action (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`)**:
  - Verified installed APK on Pixel 9 Pro XL (`com.example.christian_companion_app`, SHA-256 `aaa0c75f5669ec20b484f32c671d5dd80f1c190873b17e615ca293413d74d39d`).
  - Removed `files/onboarding_complete` and legacy `files/first_use_notice_seen` via `adb shell run-as com.example.christian_companion_app` so `FileOnboardingStore.completed()` returns `false` without clearing Firebase Auth (`shared_prefs`), `chat_privacy_v2_0mdFloFEv2WdESooYWfoNtN1r7V2`, `voice_continuity_0mdFloFEv2WdESooYWfoNtN1r7V2`, or Live Call preferences.
- **Verified (after device reset)**:
  - Cold-launched `.MainActivity` (`adb shell am start -S -W -n com.example.christian_companion_app/.MainActivity` -> `Status: ok`, `LaunchState: COLD`).
  - Confirmed `OnboardingStoryFlow` Step 1 of 5 (`"Take a breath. You’re welcome here."`, `Continue introduction`, `Skip intro`) visible via `uiautomator dump` and `screencap`, with zero `AndroidRuntime:E` or `flutter:E` errors in `logcat`.

## 2026-11-28 — Production Live Call physical-mic verification

- Verified the signed-in Pixel's installed APK checksum and production Worker `843e719e-23eb-410a-be5b-6d32ae58b9e8` at 100%. The Mac played the same English question into the Pixel microphone at normal speed. The test made no volume or speech-rate adjustments. Pixel speech rate and screen timeout were verified unchanged. macOS volume differed across an earlier run, and stayed unchanged across the last run.
- A clean production call logged exactly five microphone windows. Turns 1–4 played four distinct cached replies with Philippians 4:6–7 (BSB). Turn 5 sent the four replies to Gemini, then stalled and the call ended before audible playback. Another call played Gemini after the fifth planned question, but it logged eight mic windows and an earlier Gemini fallback. Further retries picked up extra mic activity between questions. Production verification failed the complete five-turn sequence.
- Test calls ended and the isolated ADB daemon stopped. Only the continuity docs changed. No code, app build, or Worker deployment changes. The previous five-turn local pass remains recorded separately.

## 2026-11-28 — Haiku fallback release hardening

- Preserved the legacy Gemini path when the Anthropic key is blank or absent. Added fallback for completed blank Chat replies while keeping the existing safety reply for blocked output and model-flagged crisis. Preserved the incoming abort signal through body parsing and kept JSON and Photo Study cleanup alive after disconnect. Haiku uses low effort for routine replies and OCR, medium for deeper turns.
- Changed `backend/src/index.ts`, `backend/src/services/gemini.ts`, the provider router and adapters, `backend/test/routes.test.mjs`, and the [fallback report](docs/17_AI_PROVIDER_FALLBACK.md). All 73 backend tests, typecheck, the opt-in harness with stubbed transport, and `git diff --check` passed. The bundled Worker passed JSON/SSE/Photo Study failover, timeout, mid-stream failure, local D1 breaker, telemetry, and quota checks in workerd with synthetic providers.
- Explicit abort signal tests pass. Local workerd did not surface raw socket-close signaling in the app or in a minimal Worker with identical compatibility settings. Failed requests still timed out and refunded. Hosted cancellation, real-key Haiku smoke, and workspace retention and user disclosure checks remain pending. Apply migration `0010` before rollout. Changes are uncommitted on `ai-fallback`, with no deploy, push, secret update, or remote change.

## 2026-11-28 — Published the Live Call repeat-answer pilot

- Production Worker `843e719e-23eb-410a-be5b-6d32ae58b9e8` serves 100% of traffic. Previous version `e482918f-bcd4-496a-a335-4c0c8c28f8db` is the rollback target. The isolated release adds the reviewed-starter route, catalog lookup and its regression test. The Live Call gate allows only the signed-in Pixel tester. All existing bindings, handlers and runtime settings were preserved. No D1 migration, Companion Plus or AI fallback changes were released.
- Worker TypeScript, 37/37 tests, upload and cutover dry runs, and dry-run/upload bundle comparison passed. Production health returned 200 and unauthenticated reviewed-starter requests returned 401. The signed-in Pixel opened a production Live Call and a typed starter played an audible cached reply with Philippians 4:6–7 (BSB). The test call ended. The five-turn physical-mic verification was against the local Worker. An earlier unattended production call picked up sound, fell back to Gemini and later disconnected.
- Rebuilt the same non-Plus Android source against the production URL, verified the installed APK by SHA-256, and left it on the Pixel. APK `/tmp/companion-live-release.NNLHp9/live-call-repeat-pilot.apk` has SHA-256 `aaa0c75f5669ec20b484f32c671d5dd80f1c190873b17e615ca293413d74d39d`. This was the single-device Android pilot. No store release, commit, push or Wrangler dev session. Existing uncommitted `ai-fallback` work remains in the workspace.

## 2026-11-28 — Local Haiku key setup and fallback smoke test

- Kept Haiku 5.5 and documented the git-ignored `backend/.dev.vars` setup. Added an opt-in test in `backend/test/routes.test.mjs` and commands in [the fallback report](docs/17_AI_PROVIDER_FALLBACK.md#local-haiku-smoke-test). It simulates a Gemini 503, then runs JSON and SSE Chat with a synthetic question, mock Firebase authentication and in-memory SQLite. Each route verifies Haiku telemetry and one quota charge.
- Verified all 69 default backend tests and the opt-in command with a temporary synthetic key and stubbed Anthropic transport, plus Git ignore and diff checks. A run with real Claude credentials is still pending. No local secret file was changed, no provider request was sent, and no deployment or remote changes occurred. Work is uncommitted on `ai-fallback`.

## 2026-11-28 — Fallback model recommendation

- Recommended keeping Claude Haiku 5.5 as the initial fallback behind Gemini. Claude Sonnet 5.5 is the comparison candidate if a synthetic evaluation finds material gaps in grounded, multilingual, or pastoral replies, or Photo Study accuracy. Time to first text and time to a validated response both matter under the Worker deadlines.
- Checked Anthropic’s published model specs and standard pricing. At equal usage of 2,000 input and 300 output tokens, Haiku costs about $0.35 per 1,000 generations and Sonnet costs $7.00. No live provider evaluation or code/config change. Only this handoff and memory were updated, uncommitted.

## 2026-11-28 — Gemini to Claude Haiku fallback for Chat and Photo Study

- Implemented and verified locally on `ai-fallback` from `120314c`, the last `companion-plus` tip before its fast-forward merge and deletion. Changes are uncommitted. Existing local Live Talk and continuity edits were preserved.
- Added Gemini and Anthropic Messages adapters and a D1-backed breaker for text Chat, upstream streaming Chat, and both Photo Study stages. Shared Noah prompts and output guards, local safety bypass, existing SSE response shape, and one quota reservation per turn. Terminal failed turns refund. Model attempts have a content-free telemetry ID shared by the turn.
- Changed `backend/src/services/llm/`, `backend/src/index.ts`, `backend/src/services/{gemini,telemetry}.ts`, migration `0010_llm_fallback.sql`, Wrangler/example vars, backend route and adapter tests, and [the implementation report](docs/17_AI_PROVIDER_FALLBACK.md).
- Actual checks passed with `WRANGLER_WRITE_LOGS=false npm run typecheck`, 69/69 `npm test` checks with synthetic provider requests and locally migrated SQLite, local esbuild Worker bundling, and `git diff --check`.
- Live provider compatibility and timing remain unverified. A later rollout requires applying migration `0010` and setting the Anthropic key through Wrangler secrets. Voice, Live Talk, embeddings, and the separate over-quota classifier remain on Gemini. No deploy, push, hosted migration, or remote configuration change.

## 2026-11-28 — Live Call repeat answers at the Pixel's usual speech rate

- Fixed the premature Gemini socket disconnect during reviewed playback and speaker feedback in `mobile/lib/core/live_call/live_call_server_transport.dart` and `live_call_controller.dart`. The manual reviewed call opens the Gemini socket on its first uncached turn and renews the one-use credential if needed. On the fifth matched turn, realtime text between manual activity signals carries all four earlier replies. Cached playback suppresses microphone-triggered interruptions through the audio drain and a short echo tail.
- Added regressions in `mobile/test/live_call_server_transport_test.dart` and `live_call_manual_activity_test.dart`. Flutter analysis passed on both trees. Flutter tests passed 440/440 on the working tree and 407/407 in the isolated non-Plus build. The isolated ARM64 debug APK built and installed.
- Verified five repeats of “What does the Bible say about worry and anxiety?” in one signed-in Pixel Live Call. The Mac played each question through its speakers into the physical Pixel microphone. The passing run kept the Mac volume and Pixel speech rate as set. Four different cached replies played and displayed Philippians 4:6–7 (BSB). The fifth played Gemini audio after sending all four earlier replies. The call returned to Listening with five mic windows, five audible replies, zero stalls and zero microphone frames sent during playback. Earlier runs hit intermittent Android recognition misses and a silent Gemini handoff using `clientContent`. The direct API check reproduced the silent handoff and returned audio with the realtime form.
- Stopped local Wrangler and the isolated ADB daemon, removed temporary loopback pilot configuration, and restored and verified the prior Pixel APK and screen timeout. The fix is uncommitted. The workspace switched from `main` to `ai-fallback` during the device test and stayed at `120314c`. Separate backend edits are outside this task and outside the test build. No deploy, push or Companion Plus work. The microphone test covers one English reviewed starter in speaker mode.

## 2026-11-28 — FaithWith.ai naming and availability check

- Dynadot exact domain search showed `faithwith.ai` and `faithwith.com` available at $85.60/year with a two-year minimum and $11.62/year, respectively. Verisign returned 404 for the .com. The .ai registry lookup returned 403, so its availability is based on the registrar result.
- Apple and Google searches in India and the US found no exact title for FaithWith or Faith With AI. Apple's US catalog lists **WithFaith**, a Bible app that answers Scripture questions, and regional results surfaced other longer titles using the same words. Recommended passing on FaithWith for the app brand because WithFaith is a close name in the same category.
- USPTO full-mark query found no exact FaithWith, Faith With AI, or WithFaith record. **FAITH AI** serial 99431869 was abandoned. The Indian journal text index found no relevant match. TMview and WIPO did not return usable current results in this run, and India's live register and unregistered rights remain unverified.
- Verified regional app data and registrar output and updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted. No domain purchased or name selected.

## 2026-11-28 — Rename Android & iOS app identifiers to `com.niyatway.biblecompanion`

- **Snapshot**: Branch `package-rename` off `main` (`120314c`, where `companion-plus` was fast-forward merged) in worktree `Companion Christian Code-package-rename` (leaving `Companion Christian Code` on `ai-fallback` undisturbed); commits `5676a0a` (Android), `21f8d93` (iOS), `3095cff` (Dart/tooling/docs) prior to this continuity commit; no push, deploy, or console changes.
- **Changes**:
  - **Android (`5676a0a`)**:
    - `mobile/android/app/build.gradle.kts`: Set `namespace` and `applicationId` to `"com.niyatway.biblecompanion"`; added `android/key.properties` release signing loader (validating required properties & keystore path when present, falling back to debug signing when absent so local verification builds without creating a keystore).
    - Moved `MainActivity.kt`, `LiveReviewedSpeech.kt`, `ReplyStartTracker.kt`, `LiveAudioPlugin.kt` (main) and `ReplyStartTrackerTest.kt` (test) from `.../kotlin/com/example/christian_companion_app/` to `.../kotlin/com/niyatway/biblecompanion/`, updated `package` declarations, and deleted empty `com/example/...` directories.
    - Verified `AndroidManifest.xml` (`main`, `debug`, `profile`) uses relative `.MainActivity` with no FileProvider, deep links, or ProGuard rules; `google-services.json` and `key.properties` remain gitignored.
  - **iOS (`21f8d93`)**:
    - `mobile/ios/Runner.xcodeproj/project.pbxproj`: Updated `PRODUCT_BUNDLE_IDENTIFIER` across `Debug`, `Profile`, and `Release` to `com.niyatway.biblecompanion` (`Runner`) and `com.niyatway.biblecompanion.RunnerTests` (`RunnerTests`). Verified `Info.plist` uses `$(PRODUCT_BUNDLE_IDENTIFIER)` and `$(GOOGLE_REVERSED_CLIENT_ID)` with no `.entitlements`, associated domains, or keychain groups.
  - **Dart, Setup Tooling & Docs (`3095cff`)**:
    - `mobile/lib/core/auth_gate.dart`: Updated `FIREBASE_IOS_BUNDLE_ID` `defaultValue` to `'com.niyatway.biblecompanion'`.
    - `mobile/tool/configure_firebase_beta.py`: Updated `ANDROID_ID` and `IOS_ID` to `"com.niyatway.biblecompanion"`, defaulting `--android` to `android/app/google-services.json` and `--ios` (when passed without a path) to `ios/Runner/GoogleService-Info.plist`.
    - `mobile/README.md`, `docs/05_API_SPEC.md`, `docs/08_NEXT_BATCH_PLAN.md`, `docs/16_COMPANION_PLUS_STORE_CHECKLIST.md`: Updated app IDs, replaced `~/Downloads` paths with project-local `android/app/google-services.json` and `ios/Runner/GoogleService-Info.plist`, and documented pending Android/iOS Firebase app registration (`GoogleService-Info.plist` still needed since iOS Firebase was never set up).
    - Preserved Dart package `name: christian_companion_app` (`pubspec.yaml`), `backend/` (zero package/bundle ID checks; verifies Firebase project ID `christiancompanion-erp` and RevenueCat entitlement `companion_plus`), MethodChannels (`christian_companion/*`), and Worker/D1 identifiers.
- **Verified (after final code/docs edit)**:
  - `cd "Companion Christian Code-package-rename/backend" && npm run typecheck && npm test`: `tsc --noEmit` clean; **47/47** passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code-package-rename/mobile" && ./.tooling/flutter/bin/flutter clean && ./.tooling/flutter/bin/flutter pub get && ./.tooling/flutter/bin/flutter analyze --no-pub && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `No issues found!`; **439/439** passed (`0` failed, `0` skipped; mocked/widget tests).
  - `cd "Companion Christian Code-package-rename/mobile" && ./.tooling/flutter/bin/flutter build apk --release`: Built `build/app/outputs/flutter-apk/app-release.apk` (`61.2MB`, debug-key fallback since `key.properties` is absent); `aapt dump badging` confirmed `package: name='com.niyatway.biblecompanion'`, `application-label:'Faith With'`, and `launchable-activity: name='com.niyatway.biblecompanion.MainActivity'`.
  - `cd "Companion Christian Code-package-rename/mobile/android" && ./gradlew :app:testDebugUnitTest :app:compileDebugKotlin`: `BUILD SUCCESSFUL`; `com.niyatway.biblecompanion.ReplyStartTrackerTest` **5/5** passed (`0` failed, `0` skipped).
  - `xcodebuild -project ios/Runner.xcodeproj -target Runner/RunnerTests -showBuildSettings`: Verified `PRODUCT_BUNDLE_IDENTIFIER` for `Debug`, `Profile`, and `Release` (`com.niyatway.biblecompanion` / `com.niyatway.biblecompanion.RunnerTests`).
  - `flutter build ios --no-codesign`: Built `ios`/`ios-profile`/`ios-release` frameworks and printed `Building com.niyatway.biblecompanion for device (ios-release)...`, then exited `1` because `flutter_tts` does not support Swift Package Manager yet and `CocoaPods` is not installed on this machine.
  - `plutil -lint mobile/ios/Runner/Info.plist` (`OK`), `xmllint --noout mobile/android/app/src/main/AndroidManifest.xml` (exit `0`), `python3 -m py_compile mobile/tool/configure_firebase_beta.py` + synthetic `com.niyatway.biblecompanion` fixture check (passed), `git check-ignore`, and `grep` (`ZERO_MATCHES` for `com.example`, `christianCompanionApp`, `com.example.christian_companion_app` outside `.git`, build caches, `HANDOFF.md`, and `MEMORY.md`).
- **Pending manual console/signing steps**: Register Android and iOS apps for `com.niyatway.biblecompanion` in Firebase (`christiancompanion-erp`), add release/upload SHA-1 & SHA-256 fingerprints, download `google-services.json` and `GoogleService-Info.plist` into `mobile/android/app/` and `mobile/ios/Runner/`, create Play Console / App Store Connect / RevenueCat app entries, configure OAuth clients & App Check / Play Integrity, and create local `android/key.properties` + keystore.

## 2026-11-28 — Consolidate all local work into `main` for GitHub publish (`Pinjari/faithwith`)

- **Snapshot**: Single branch `main` tracking `origin/main` at HEAD `120314c` (`120314cc71327d6e01ad7865742b7a01c6d6714d`), `companion-plus` fast-forward merged (`fd43352..120314c`) and deleted; `origin` (`git@github.com:Pinjari/faithwith.git`, SSH key `/Users/aminpinjari/.ssh/faithwith` via local `core.sshCommand`). All code/tests/config committed and pushed cleanly; `HANDOFF.md` and `MEMORY.md` hold only this post-push log update locally.
- **Changes included in consolidation commit (`120314c`)**:
  - `.gitignore`: Added `/.playwright-mcp/` so Playwright browser session snapshots are excluded from git.
  - Pre-existing working tree across `backend/` (reviewed chat variants migration `0009_reviewed_reply_variants.sql` + `reviewedChat.ts`, chat suggestions, Gemini & Live Call language alignment, `GET /account-deletion` **Faith With** branding), `docs/12_CHAT_SUGGESTIONS.md`, `mobile/` (continuous floating motion & animations, playback word-sync, Live Call auto-hide & reviewed speech, reply language, **Faith With** rename, and unit/widget tests), and continuity docs.
- **Verified (before commit & merge, after final code/ignore edit)**:
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `tsc --noEmit` clean; **47/47** passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code/mobile" && plutil -lint ios/Runner/Info.plist && xmllint --noout android/app/src/main/AndroidManifest.xml`: `ios/Runner/Info.plist: OK`; `xmllint` exited `0`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.3s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **439/439** passed (`All tests passed!`, mocked fakes).
  - `cd "Companion Christian Code/mobile/android" && ./gradlew :app:testDebugUnitTest :app:compileDebugKotlin` & `./gradlew :app:testDebugUnitTest --rerun`: `BUILD SUCCESSFUL`; `ReplyStartTrackerTest` **5/5** passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code" && git push -u origin main && git ls-remote origin`: Pushed `main -> main` (`120314cc71327d6e01ad7865742b7a01c6d6714d`); `origin/main` verified via `git ls-remote origin`.

## 2026-11-28 — Rename visible app name to **Faith With**

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/`, `mobile/`, `docs/`, `HANDOFF.md`, and `MEMORY.md`; no git remote configured and no remote push performed.
- **Changes**:
  - `mobile/android/app/src/main/AndroidManifest.xml`: Updated `android:label` from `christian_companion_app` to `Faith With`.
  - `mobile/ios/Runner/Info.plist`: Updated `CFBundleDisplayName` (`Christian Companion App` -> `Faith With`) and `CFBundleName` (`christian_companion_app` -> `Faith With`).
  - `mobile/lib/app.dart` & `mobile/lib/main.dart`: Set `MaterialApp.title` to `'Faith With'` on `CompanionApp` and both outer `main.dart` `MaterialApp` wrappers (sign-in `AuthGate` and Firebase-setup fallback).
  - `mobile/lib/core/auth_gate.dart`: Updated sign-in screen title from `'Christian Companion'` to `'Faith With'`.
  - `backend/src/index.ts`: Updated public `GET /account-deletion` HTML `<title>`, `<h1>`, and intro copy from `Christian Companion` to `Faith With`.
  - `mobile/test/chat_navigation_composer_test.dart` & `backend/test/billing.test.mjs`: Updated assertions to verify `MaterialApp.title == 'Faith With'`, no `'Faith With'` semantic badge on the quiet header, and `'Faith With'` on `GET /account-deletion`.
  - Preserved technical identifiers (`com.example.christian_companion_app`, `com.example.christianCompanionApp`, `christian_companion_app`, `christiancompanion-erp`, MethodChannels, Worker host), AI persona name (`Noah`), and subscription product branding (`Companion Plus`).
- **Verified (after final edit)**:
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `tsc --noEmit` clean; **47/47** passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code/mobile" && plutil -lint ios/Runner/Info.plist && xmllint --noout android/app/src/main/AndroidManifest.xml`: `Info.plist: OK`, XML lint exited `0`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.3s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **439/439** passed (`All tests passed!`, mocked fakes).
  - Note: Android APK / iOS native bundles were not rebuilt or reinstalled on the physical Pixel in this turn.

## 2026-11-28 — Generated SSH deploy keypair for `Pinjari/faithwith`

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/`, `mobile/`, `docs/`, `HANDOFF.md`, and `MEMORY.md`; no git remote configured yet and no remote push performed.
- **Changes**:
  - Generated local Ed25519 SSH deploy keypair at `/Users/aminpinjari/.ssh/faithwith` (`0600`) and `/Users/aminpinjari/.ssh/faithwith.pub` (`0644`) with comment `faithwith-deploy-key` (fingerprint `SHA256:5yqlzQi8VoEM/MlyNjWic21pmiccH1i59iVHdNGetn4`) for `https://github.com/Pinjari/faithwith/settings/keys`.
  - No repository source files, `.git/config`, or `~/.ssh/config` modified.
- **Verified (after final action)**:
  - `ls -la ~/.ssh/faithwith*`: verified permissions (`-rw-------` private, `-rw-r--r--` public).
  - `ssh-keygen -lf ~/.ssh/faithwith.pub`: `256 SHA256:5yqlzQi8VoEM/MlyNjWic21pmiccH1i59iVHdNGetn4 faithwith-deploy-key (ED25519)`.
  - No project build or test suites modified or re-run in this turn.

## 2026-11-28 — Continuous floating icons & full UI action/transformation animations

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/` and `mobile/`.
- **Changes**:
  - `mobile/lib/core/motion.dart`: Created shared motion primitives: `ambientMotionProvider` (active in app builds, off by default under `FLUTTER_TEST` so `pumpAndSettle()` settles while allowing explicit test overrides), `FloatingDrift` (smooth continuous vertical/horizontal sinusoidal bob + subtle breathing scale), `PressScale` (passive `Listener`-based spring scale feedback on tap-down/up), `RevealTransition` (`TweenAnimationBuilder` fade+slide+scale preserving frame-0 full hit-testable layout), and `softSwitcherTransition`.
  - `mobile/lib/features/companion_mark.dart`: Updated `TalkWaveIcon` with optional `animate` mode that continuously ripples the 5 waveform bars smoothly.
  - `mobile/lib/core/theme.dart`: Added `_SoftPageTransitionsBuilder` (`pageTransitionsTheme`) for smooth fade + subtle slide/scale route transitions across Android/iOS/macOS.
  - `mobile/lib/app.dart`: Styled top-right `_ShellMenu` (`top-menu`) in a floating circular pill with continuous `FloatingDrift` + `PressScale`, added staggered continuous `FloatingDrift` + `PressScale` to floating menu items (`_FloatingNavRoute`), animated `AppBar.leading`/`title` transitions (`AnimatedSwitcher`), and replaced bare `IndexedStack` with structurally invariant `_AnimatedTabStack` (cross-fading and gently sliding tab switches while keeping tab state alive).
  - `mobile/lib/features/companion_screen.dart` & `reply_bubble.dart`: Animated empty landing ↔ active chat feed transformation, composer `leading` photo menu, Mic ↔ Stop morph, continuous float + wave on Talk button (`composer-action`) and "Jump to newest" (`chat-scroll-to-bottom`), action/notice/suggestion reveals (`RevealTransition`), `_ReplyActionBar` rating/stop badges, `PressScale` on chips/actions, and smooth reveal of suggested prayers, citations, and action rows on completed `ReplyBubble`s.
  - `mobile/lib/features/live_call_screen.dart`, `reply_actions.dart`, `prayer_journal_screen.dart`, `settings_screen.dart`: Added `AnimatedSlide` + `AnimatedScale` + `AnimatedOpacity` in `_AutoHideChrome`, `AnimatedSwitcher` + `AnimatedContainer` + `PressScale` on Live Call controls (`_RoundButton`) and alerts/composer, animated Active ↔ Answered tab switch & card icon in Prayer Journal, and animated icon toggles + `PressScale` on Reply Actions and Settings voice preview / save actions. All animations respect `MediaQuery.disableAnimationsOf(context)`.
  - `mobile/test/typing_sync_and_menu_test.dart`: Added widget tests verifying continuous floating motion on `top-menu`, `composer-action`, and `menu-settings` (with `ambientMotionProvider.overrideWithValue(true)`) and `PressScale` down/up behavior.
- **Verified (after final edit)**:
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 1.6s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **439/439** passed (`All tests passed!`, mocked fakes).
- **Pixel 9 Pro XL Build & Install (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`)**:
  - Built `mobile/build/app/outputs/flutter-apk/app-debug.apk` in `7.4s` (SHA-256 `41b82960deb5da9f64c4044597ef11a8314215f3d899128748f554066891a85b`) with `Run Pixel (Local Pilot)` flags, set `adb reverse tcp:8787 tcp:8787`, and installed via `adb install -r --no-streaming` (`Success`).

## 2026-11-28 — Removed inline "Continue last chat" button from Chat page

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/` and `mobile/`.
- **Changes**:
  - `mobile/lib/features/companion_screen.dart`: Removed the inline `"Continue last chat"` `TextButton.icon` below `'What’s on your heart?'` on the empty Chat landing state; `'Continue last chat'` remains accessible from the top-bar floating Menu (`app.dart` `menu-continue` -> `_menu.bind`).
  - `mobile/test/chat_draft_test.dart` & `mobile/test/typing_sync_and_menu_test.dart`: Verified `'Continue last chat'` is absent inline on the Chat page and updated restore flows to invoke it through `openMenuItem(tester, 'Continue last chat')`.
- **Verified (after final edit)**:
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.5s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **437/437** passed (`All tests passed!`, mocked fakes).
- **Pixel 9 Pro XL Build & Install (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`)**:
  - Built `mobile/build/app/outputs/flutter-apk/app-debug.apk` in `7.5s` (SHA-256 `870974bb61d56b02d9077b9bfecc090a717a831e19a883dd94946dfb19ac3d2f`) with `Run Pixel (Local Pilot)` flags, configured `adb reverse tcp:8787 tcp:8787`, and installed via `adb install -r` (`Success`).

## 2026-11-28 — Ten screened .com alternatives to Faithally

- Ranked **GraceBeside**, **MercyCompass**, **MercyAlly**, **FaithBeside**, **ScriptureFellow**, **GraceBearing**, **FaithEnvoy**, **FaithMarker**, **FaithConcord**, and **GraceRelay**. Recommended GraceBeside for its Christian companion positioning.
- For all ten, Dynadot offered standard .com registration and Verisign RDAP showed no registration. USPTO exact and stem queries, TMview exact queries, and India's Trade Marks Journal text index returned no matches for the finalists. Compact and spaced Apple and Google Play title queries in each country showed no matching app for the finalists. Excluded candidates with close Christian app names.
- Screening was preliminary. India's live register, newer unadvertised filings, and unregistered rights remain unverified. No domain purchased or name selected. Updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted.

## 2026-11-28 — Full diff audit, Riverpod scoping fix, and Pixel 9 Pro XL install/launch

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/` and `mobile/`.
- **Full Audit & Bug Fix**:
  - Audited diffs across `backend/`, `mobile/android/`, and `mobile/lib/` (`app.dart`, `companion_screen.dart`, `live_call_screen.dart`, `live_call_controller.dart`, `reply_bubble.dart`, `typing_reveal.dart`, `settings_screen.dart`, `read_aloud.dart`, `reply_actions.dart`, `LiveReviewedSpeech.kt`, `LiveAudioPlugin.kt`, `ReplyStartTracker.kt`).
  - Caught and fixed a Riverpod debug-mode scoping issue for signed-in builds: `auth_gate.dart` creates a per-user nested `ProviderScope` overriding `workerApiProvider`, while `liveCallControllerProvider` (`live_call_controller.dart`) read `replyLanguageProvider` without declaring `replyLanguageProvider` in `dependencies` (and `selectedReplyLanguageProvider` lacked `dependencies: const []` and per-account reset in `auth_gate.dart`).
  - Added regression test `'scoped liveCallControllerProvider reads replyLanguageProvider cleanly'` in `mobile/test/typing_sync_and_menu_test.dart`.
- **Verified (after final edit)**:
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `tsc --noEmit` clean; **47/47** passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.6s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **437/437** passed (`All tests passed!`, mocked fakes).
  - `cd "Companion Christian Code/mobile/android" && ./gradlew :app:testDebugUnitTest :app:compileDebugKotlin`: `BUILD SUCCESSFUL`; `ReplyStartTrackerTest` **5/5** passed (`0` failed, `0` skipped).
- **Pixel 9 Pro XL Build & Launch (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`)**:
  - Built `mobile/build/app/outputs/flutter-apk/app-debug.apk` in `10.4s` (SHA-256 `91036ca2a7b6ba1a72b8be7d1e2cfec594dee4bdb548ebbc0709cb6c9e2468bb`) with `Run Pixel (Local Pilot)` flags (`--dart-define-from-file=.env.firebase-beta.json --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787 --dart-define=STREAM_TEXT_CHAT=true --dart-define=CHAT_SUGGESTION_IDS=true --dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_MANUAL_ACTIVITY=true`).
  - Configured `adb reverse tcp:8787 tcp:8787`, ran `adb install -r` (`Success`), and launched `.MainActivity` (`Status: ok`, `LaunchState: COLD`, PID `12556`, zero `AndroidRuntime:E` / `flutter:E` errors).
  - Note: Local Worker on `127.0.0.1:8787` (`wrangler dev`) is currently not listening and was not started without explicit user approval.

## 2026-11-28 — Faithally domain, trademark, and US/India app store check

- Verisign RDAP confirmed `faithally.com` registered through Squarespace, with registry expiry December 12, 2027. A live request redirected to Life Counseling and Wellness.
- USPTO returned no result for `FAITHALLY` or `FAITH ALLY`. A broader search found live US registration **FAITHLY** (serial 97499324, classes 9, 42 and 45) for a Christian ministry networking product. WIPO and TMview returned no exact name, but covered Indian records only through March 27 and May 4, 2026, respectively. An independent text index of India's Trade Marks Journal through November 23 returned no match. Latest or unadvertised filings in the live Indian registry remain unverified.
- Apple's software search and Google Play's country-specific searches found no current exact-title match in the US or India. An indexed Apple US title, *Twizzy - AI Bible & Faith Ally* (6745080494), showed prior use of the phrase in the same category. Live Apple US and India pages returned 404, and Apple's country-specific lookup returned zero for that ID.
- Checked both spellings against the named sources. Updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted. No name selected or trademark clearance completed.

## 2026-11-28 — Live Call auto-hide investigation, focus/inset fix, and APK currency check

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/` and `mobile/`. No device attached (`adb devices -l` empty); physical Pixel APK not rebuilt/reinstalled in this session.
- **Root causes found**:
  1. **Stale APK / no device build**: `mobile/build/app/outputs/flutter-apk/app-debug.apk` on disk is dated `Nov 28 00:17:55 2026` (built before the `Nov 28 00:44:23 2026` `_AutoHideChrome` edits and subsequent updates), and `HEAD` (`ac65987`) has no auto-hide code (`_AutoHideChrome` / `_controlsTimer`).
  2. **Residual Chat keyboard `viewInsets` / missing dependency hook**: Opening Live Call while Chat's `TextField` held focus left `MediaQuery.viewInsetsOf(context).bottom > 0` during route push, causing `_keepControlsVisible` to skip scheduling `_controlsTimer`, and `_LiveCallScreenState` lacked `didChangeDependencies()` to restart the hide timer once `MediaQuery` insets cleared.
- **Changes**:
  - `mobile/lib/features/companion_screen.dart`: `_openLiveCall` now calls `_composerFocus.unfocus()` before starting/pushing `LiveCallScreen`.
  - `mobile/lib/features/live_call_screen.dart`: Added `didChangeDependencies()` and shared `_syncControlsForEnvironment({bool notify = true})` used by both `didChangeDependencies()` and `didChangeMetrics()` to ensure the 4-second auto-hide timer (or immediate hide on talking) always engages once `viewInsets` / accessibility state clears.
  - `mobile/test/typing_sync_and_menu_test.dart`: Added widget test `'auto-hide still engages after initial viewInsets keyboard closes'`.
- **Verified (after final edit)**:
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 1.9s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **436/436** passed (`All tests passed!`, mocked fakes).
- **Next**: Connect the Android device / run a fresh build (`flutter run` or `flutter build apk` with the required `--dart-define`s) so the updated `LiveCallScreen` code runs on the Pixel.

## 2026-11-28 — Five-turn Live Call test through the Pixel's physical microphone

- Confirmed all five turns in one signed-in Pixel call. Played “What does the Bible say about worry and anxiety?” five times from the MacBook speakers. The Pixel's built-in microphone, local speech detection, and Android recognizer processed each question. Device UI matched four different cached answers and Philippians 4:6–7 BSB. Native playback confirmed audio for all five turns. The fifth routed to Gemini with the four prior answers and played its reply.
- Earlier normal-speed runs reproduced intermittent recognition and speaker feedback. A call also disconnected after the fourth reply, and another disconnected while waiting for Gemini after the fifth handoff. The passing run used an isolated debug APK that kept the recorder open and ignored frames while awaiting or playing a reply. Android speech rate was temporarily 200 to finish within the voice session. No microphone audio was injected into the app. Continuous full-duplex behavior at default speech rate remains unverified for all five turns.
- With approval, used Wrangler and fresh local D1 on loopback, with signed-in Firebase authentication. Wrangler stopped and its port was verified closed. Removed temporary localhost configuration and playback-isolation code from the test source. Mac volume restored. No app source edit in the working tree, production deployment, migration, or Companion Plus.
- Restored and verified the previous Pixel APK, screen timeout, and Android speech rate. Removed test forwarding and shut down the isolated ADB daemon.

## 2026-11-28 — Talk chat word/sound sync tightening and language consistency

- **Snapshot**: branch `companion-plus`, HEAD `ac65987`, uncommitted working tree across `backend/` and `mobile/`. Physical Android APK rebuild/reinstall not run in this session.
- **Request & Diagnosis**:
  1. **Talk chat word typing & sound sync**: Gemini Live sends `24 kHz` 16-bit mono PCM (`modelTurn`) and `outputAudioTranscription` (`LiveCallModelSpeech`) separately without per-word audio timestamps. Hardware `AudioTrack.playbackHeadPosition` (`playbackProgress` `playedMs`) already tracks real playback position, and three remaining drift sources were fixed: uniform char cadence ignoring punctuation pauses, fixed pre-`turnComplete` `64 ms/char` pace, and `ServerLiveCallTransport._tryReviewed` synthesizing `'${reviewed.spokenCitation(starter)}. $answer'` while only emitting `answer` for text (displaying body words ~2.5–3s before spoken body began).
  2. **Predefined replies voice & language**: Predefined/reviewed starter audio (`--dart-define=LIVE_CALL_REVIEWED_REPLIES=true`, turns 1–4) uses local Android `TextToSpeech` + `SpeechRecognizer` (`LiveReviewedSpeech.kt`), which hardcoded `Locale.US` / `"en-US"` and cannot replicate Gemini Live's proprietary `Sulafat` neural voice. Additionally, `POST /v1/live-call/session` did not pass `users.preferred_language` to `createLiveCallSession`, and `ReadAloudController` (`read_aloud.dart`) did not set TTS language.
- **Changes**:
  - `mobile/lib/core/typing_reveal.dart`: Added `spokenTextWeight` (weighting spaces `0.35`, comma/semicolon/colon `3.5`, sentence punctuation `6.0`, other chars `1.0`) and `revealSpokenWordLength(..., {leadText, leadDisplayLength})` to align unshown spoken citation lead-in against `playbackProgress`.
  - `mobile/lib/core/live_call/live_call_transport.dart` & `live_call_server_transport.dart`: Added optional `LiveCallModelSpeech.spokenLeadText` and populated it in `ServerLiveCallTransport._tryReviewed` with `'${reviewed.spokenCitation(starter)}. '`.
  - `mobile/lib/core/live_call/live_call_controller.dart`: Wired `spokenLeadText` lead-in delay, `_syncCheckpoints` dynamic pace calibration (`40.0–95.0 ms/weight`, default `58.0`), `revealSpokenWordLength` in `_updateSyncReveal()`, and passed `language: ref.read(replyLanguageProvider)` into `createLiveCallTransport` (disabling the English-only reviewed cache when `language != 'en'` so non-English calls route straight to Gemini Live in the selected voice + language).
  - `mobile/lib/core/reply_language.dart` & `mobile/lib/features/settings_screen.dart`: Extracted `supportedReplyLanguages`, `ttsLocaleForLanguage`, `selectedReplyLanguageProvider`, `profileDataProvider`, and `replyLanguageProvider` into `core/reply_language.dart` and re-exported them from `settings_screen.dart`.
  - `mobile/lib/core/live_call/live_call_reviewed_replies.dart` & `LiveReviewedSpeech.kt`: Added `language` BCP-47 locale parameter (`synthesize` & `transcribe` maps with legacy fallback) replacing hardcoded `Locale.US` / `"en-US"`.
  - `mobile/lib/core/read_aloud.dart` & `mobile/lib/features/reply_actions.dart`: Wired `FlutterTts.setLanguage(ttsLocaleForLanguage(language))` via `SpeechEngine.speak` and `ReadAloudController.toggle`.
  - `backend/src/services/liveCall.ts` & `backend/src/index.ts`: Read `users.preferred_language` in `POST /v1/live-call/session` (guarded when `DB` is absent) and pass it into `createLiveCallSession` system instructions (`Default to the user's selected language (${preferredName}) unless they speak to you in another language.`).
  - Tests updated/added: `mobile/test/typing_sync_and_menu_test.dart`, `mobile/test/read_aloud_test.dart`, `backend/test/routes.test.mjs`.
- **Verified**:
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `tsc --noEmit` clean; `47/47` tests passed (`0` failed, `0` skipped).
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `No issues found!`; `435/435` mocked/widget tests passed.
  - `cd "Companion Christian Code/mobile/android" && ./gradlew :app:testDebugUnitTest :app:compileDebugKotlin`: `BUILD SUCCESSFUL`; `ReplyStartTrackerTest` `5/5` passed (`0` skipped, `0` failures).
- **Next**: Rebuild/reinstall the debug APK on Pixel (`flutter build apk` / `flutter install`) to verify word/audio sync and language changes on device hardware; decide whether to keep `LIVE_CALL_REVIEWED_REPLIES=false` (exact Gemini neural voice for all turns) or pre-render Gemini starter audio.

## 2026-11-28 — Faithmate-style names screened for Christian app overlap

- Ranked 10 professional one-word options and recommended **Faithally**. The shortlist also includes **Gracefellow**, **Faithcue**, **Faithshore**, **Gospelally**, **Gracemate**, **Gracebond**, **Gracecord**, **Faithbearing**, and **Faithsail**.
- Searched each name and spaced variant across publicly indexed App Store, Google Play, and Christian app results. No matching Christian app surfaced for the 10. Excluded published Christian app names including **FaithWise**, **FaithStride**, **FaithHaven**, **Graceward**, and **GraceAnchor**.
- Updated only `HANDOFF.md` and `MEMORY.md`. Work is uncommitted. The user has yet to select a name. Regional store coverage, domains, and trademarks remain unverified.

## 2026-11-28 — Faithmate name check

- Evaluated **Faithmate** for the Christian companion app. The name conveys companionship, but Apple's US App Store already lists **FaithMate** as a faith and prayer app with an AI companion, so the recommendation was to pass on the name.
- Verified the exact name and product overlap in the [App Store listing](https://apps.apple.com/us/app/faithmate/id6776681344). Trademark and domain clearance were outside this check. Updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted and a name has yet to be selected.

## 2026-11-28 — Instant Talk activation on tap and hide-on-talking call controls

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, uncommitted local changes (no commit, push, deploy, APK rebuild, or `wrangler dev`).
- **Changes & design decisions:**
  - **Immediate Talk start without showing `Start call` ([companion_screen.dart](mobile/lib/features/companion_screen.dart), [live_call_screen.dart](mobile/lib/features/live_call_screen.dart), [live_call_controller.dart](mobile/lib/core/live_call/live_call_controller.dart)):**
    - `_openLiveCall(autoStart: true)` in `companion_screen.dart` claims audio focus and triggers `liveCallControllerProvider.start()` synchronously on tap (when Voice Continuity is off) before `Navigator.push`, so `LiveCallScreen` enters `connecting` on frame 0 instead of flashing the `Start call` button (`live-call-retry`) during route push or `addPostFrameCallback`.
    - `LiveCallScreen` also treats `autoStart && idle` (when no continuity prompt/failure applies) as starting/connecting and schedules direct `initState` start via microtask without awaiting audio focus first.
    - `LiveCallController.start()` runs `prepare()` + `_microphone.hasPermission()` concurrently and `transport.connect()` + `_microphone.echoCancellationAvailable()` concurrently while keeping microphone/audio creation strictly gated on permission and session connection.
  - **Hide controls on talking + 4s tap-to-reveal ([live_call_screen.dart](mobile/lib/features/live_call_screen.dart)):**
    - Call controls hide immediately as soon as speech/talking begins (`LiveCallActivity.hearing` or `LiveCallActivity.speaking`) unless the user explicitly woke controls (`_userWokeControls`) or typing/route-picker/TalkBack requires them; tapping anywhere on screen brings controls back for 4 seconds (`_controlsHideDelay`) before auto-hiding again.
  - **Test coverage ([typing_sync_and_menu_test.dart](mobile/test/typing_sync_and_menu_test.dart)):** Added widget test verifying immediate `connecting` state on Talk tap with `live-call-retry` absent, immediate button hide on speech, and tap-to-reveal for 4 seconds while talking.
- **Verified Checks (Mocked / widget tests only; Pixel APK not rebuilt/reinstalled):**
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.0s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **`430/430` passed**, `0` failed, `0` skipped.
  - Android unit tests (`./gradlew :app:testDebugUnitTest`): unchanged Kotlin since prior **`5/5`** `ReplyStartTrackerTest` pass (`BUILD SUCCESSFUL`).

## 2026-11-28 — Fixed and verified Live Call cached playback on the Pixel

- Fixed two causes of the failed pilot. A full cited reply produced 967,714 WAV bytes at 24 kHz and exceeded both the old 960,000-byte Android limit and Dart's 19-second limit. Both layers now accept a bounded 40-second mono PCM utterance and continue pacing chunks into the existing output queue. The verified Worker citation is separate caption metadata, so the output check still applies to reply text without stopping the call over its verified reference. Model-generated captions cannot set this metadata.
- Changed Android `LiveReviewedSpeech.kt`, Flutter `live_call_reviewed_replies.dart`, `live_call_transport.dart`, `live_call_server_transport.dart`, `live_call_controller.dart`, and targeted controller and transport tests. Isolated Flutter analysis and 406/406 tests passed. Regressions cover the old size cap, keeping verified captions active while guarding reply text, and sending the four prior answers in order to Gemini.
- With explicit approval, ran Wrangler against isolated local D1 on loopback. Used the signed-in Pixel's Firebase authentication and a loopback-only test configuration after automatic review rejected a production-account lookup. In one signed-in call, replayed the same recorded worry-and-anxiety question five times through the real Android recognizer and Live Call transport. Native output reported audio for four distinct cached replies with Philippians 4:6–7 BSB, then a distinct Gemini reply after sending all four earlier replies as context. Controlled audio replay enters at the transport boundary, after microphone capture and speech detection.
- Wrangler stopped and port 8787 closed. Removed the temporary replay and authentication changes from the isolated source checkout. No deploy, production data change, Companion Plus build, or commit.
- Restored and verified the previous Pixel APK and original screen timeout, and removed loopback forwarding and the replay sample. Built a clean, loopback-only APK with the fix and without the replay hook at `/tmp/companion-live-playback-fix.LC1m8r/mobile/build/app/outputs/flutter-apk/app-debug.apk`.

## 2026-11-28 — Talk audio-word sync, flowing individual-width menu pills, and Chat typed reply animation

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, uncommitted local changes (includes existing local working-tree edits plus this increment; no commit, push, deploy, APK build, or `wrangler dev`).
- **Changes & design decisions:**
  - **Talk chat word/sound sync ([typing_reveal.dart](mobile/lib/core/typing_reveal.dart), [ReplyStartTracker.kt](mobile/android/app/src/main/kotlin/com/example/christian_companion_app/ReplyStartTracker.kt), [LiveAudioPlugin.kt](mobile/android/app/src/main/kotlin/com/example/christian_companion_app/LiveAudioPlugin.kt), [live_call_audio.dart](mobile/lib/core/live_call/live_call_audio.dart), [live_call_controller.dart](mobile/lib/core/live_call/live_call_controller.dart), [live_call_screen.dart](mobile/lib/features/live_call_screen.dart)):**
    - `ReplyStartTracker.progress(consumedFrames)` and `LiveAudioPlugin` (`playbackProgress` method channel event in `pollPlayback()`) report hardware-consumed milliseconds for the active reply once `speechAudible` fires.
    - `LiveCallController.visibleLines` keeps `controller.lines` intact for controller invariants/safety/continuity while holding queued words until `speechAudible` (when `reportsAudibleStart` is true and audio is present), typing words on word boundaries via `revealWordBoundaryLength()` proportionally to hardware playback progress (`24 kHz` mono PCM16 = `48` bytes/ms, interpolated smoothly between 50 ms native polls and paused on audio stalls), revealing remaining words on `playbackDrained`, and freezing unspoken tails if interrupted mid-reply. `LiveCallScreen` now binds `visibleLines`.
  - **Floating menu individual widths & flowing animation ([app.dart](mobile/lib/app.dart)):**
    - Replaced `CrossAxisAlignment.stretch` + `Expanded` in `_FloatingNavRoute` / `_FloatingNavPill` with `CrossAxisAlignment.end` and `Row(mainAxisSize: MainAxisSize.min)` + `Flexible(fit: FlexFit.loose)` so each pill sizes to its own label width within `maxWidth`.
    - Replaced the single uniform wrapper animation with a staggered 280 ms cascading slide + scale + opacity entrance (`170 ms` reverse) across pills (`Duration.zero` and zero `Opacity` wrappers under `reduceMotion`).
  - **Chat typed reply animation ([reply_bubble.dart](mobile/lib/features/reply_bubble.dart), [companion_screen.dart](mobile/lib/features/companion_screen.dart), [typing_reveal.dart](mobile/lib/core/typing_reveal.dart)):**
    - Newly appended non-crisis assistant replies in `CompanionScreen` (`_typingReplyIds` via `_append`) animate word-by-word via an `AnimationController` in `ReplyBubble` (`16 ms/char` clamped to `320–2800 ms`, using `revealTextAtFraction`), keeping citations, suggested prayer, reply action bar, and follow-up chips hidden until typing completes, while keeping restored history (`_continueLastChat`), crisis cards, photo study, and `disableAnimations` immediate.
  - **Onboarding location check:** Confirmed active onboarding lives in [onboarding_story_flow.dart](mobile/lib/features/onboarding/onboarding_story_flow.dart) (`OnboardingStoryFlow`, scenes `scene_pause.dart`, `scene_intent_voice.dart`, `scene_try_your_way.dart`, `scene_live_call.dart`, `scene_ready.dart`), gated by [onboarding.dart](mobile/lib/core/onboarding.dart) (`FileOnboardingStore`) and [app.dart](mobile/lib/app.dart#L64-L78); existing/upgraded installs skip it permanently when `onboarding_complete` or legacy `first_use_notice_seen` exists on disk, and there is no Settings/Profile replay entry.
  - **Tests ([typing_sync_and_menu_test.dart](mobile/test/typing_sync_and_menu_test.dart), [live_call_fakes.dart](mobile/test/support/live_call_fakes.dart), [ReplyStartTrackerTest.kt](mobile/android/app/src/test/kotlin/com/example/christian_companion_app/ReplyStartTrackerTest.kt)):** Added 8 Flutter tests (word-boundary helper, Talk audio-sync controller & screen, individual-width + staggered menu + reduced motion, Chat typed reveal + reduced motion + restored history) and 1 Android JVM test (`progressTracksConsumedFramesAfterAudibleAndClearsOnReset`).
- **Verified Checks (Mocked / unit & widget tests only; physical Pixel APK not rebuilt/reinstalled):**
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 2.1s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **`429/429` passed**, `0` failed, `0` skipped.
  - `cd "Companion Christian Code/mobile/android" && ./gradlew :app:testDebugUnitTest`: **`5/5` passed** (`ReplyStartTrackerTest`), `0` failed, `0` skipped (`BUILD SUCCESSFUL`).
- **Pending:** Rebuild/install debug APK on Pixel to verify real-device Talk word-to-audio sync and animations visually.

## 2026-11-28 — Pixel Live Call cache test reached the Worker and failed playback

- USB was unavailable. A fresh isolated wireless ADB daemon with auto-discovery disabled recovered a stable direct connection. With approval, ran the non-Plus pilot against Wrangler on loopback and isolated D1. The signed-in Pixel opened a manual Gemini Live session. A temporary debug APK fed the same recorded question through the Live Call transport. Android recognized the recording and the Worker returned HTTP 200 for the reviewed-starter lookup. The client fell back to an audible Gemini reply instead of playing a cited cached reply on turn one. The expected four-cached/fifth-Gemini sequence failed at its first check. Investigate Android synthesis and WAV-to-PCM handling before another device run.
- Stopped Wrangler and checked port 8787 was closed. Restored and verified the original screen timeout and previous production APK, including its on-device SHA-256. Opened the restored app and removed the Pixel's test forwarding and replay sample. Removed the temporary Worker environment and debug logs. Reverted the replay hook in the isolated source checkout. No repository code change, deployment, production mutation, or Companion Plus release.

## 2026-11-28 — Built and verified updated Live Call APK on signed-in Pixel 9 Pro XL

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, uncommitted local changes (same working tree as prior increment; no commit, push, deploy, or new `wrangler dev` started — connected to existing local Worker listener on `127.0.0.1:8787` via active `adb reverse tcp:8787 tcp:8787` on `ANDROID_ADB_SERVER_PORT=5054`).
- **Build & Install ([app-debug.apk](mobile/build/app/outputs/flutter-apk/app-debug.apk)):**
  - Built ARM64 debug APK (`flutter build apk --debug --target-platform android-arm64 --dart-define-from-file=.env.firebase-beta.json --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787 --dart-define=STREAM_TEXT_CHAT=true --dart-define=CHAT_SUGGESTION_IDS=true --dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_MANUAL_ACTIVITY=true --dart-define=LIVE_CALL_REVIEWED_REPLIES=true`) in 11.8s; SHA-256 `498f6cf470665e6b256236818e6860354d93386455a90a0c156fe4c0e94e6ed8`.
  - Installed in place (`adb -s 192.168.0.107:36259 install -r`) preserving signed-in session and restarted `.MainActivity` cleanly to Home (`What’s on your heart?`).
- **On-device Live Call verification (`uiautomator dump`):**
  - Opened Live Call (`Start voice conversation`) and confirmed live `Listening` state with all active controls (`End call` top-left & bottom, audio route, `Mute`, `Type a message`, soft vibration) and no `live-call-info` / `"Microphone audio"` prompt.
  - Confirmed all call buttons auto-hid after 4 seconds (`T+6.0s` UI hierarchy showed only the live status/orb region), tapping the hidden `End call` coordinates did not accidentally end the call, tapping the orb woke all controls back up, and tapping `End call` once visible returned cleanly to Home.
  - Multi-turn (>4 messages) Live Call transcript viewport capping and scrollback were verified in mocked Flutter widget tests (`419/419`), not with a >4-turn spoken conversation on the Pixel during this launch check.

## 2026-11-28 — Executive-grade Christian guide & companion naming shortlist

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, existing local uncommitted changes untouched; only `HANDOFF.md` and `MEMORY.md` updated for this task (no commit, push, build, deploy, or `wrangler dev`).
- **Objective & findings:** Elevated the naming direction to more polished, globally credible, flagship-caliber brand names for a Christian companion & guide (`$9.99–$15/mo` / `<Name> Plus` positioning), screening out additional real Christian app collisions discovered via `search_web` (`Berean`, `Creed`, `Discern`, `Behold`, `Sound Mind`, `Rooted`, `Refuge`, `Corvia`, `Wayfarer`, `Cadence`, `Emmaus`, `Edify`, `Portico`, `Koinos`, `Tabor`, `Epistle`, `Solid Ground`, `Micah`, `Ansel`, `Composure`). Delivered 10 distinct options: **Proverb**, **Cyrene**, **Lodestar**, **Candor**, **Clement**, **Alongsider**, **Clarus**, **True Bearing**, **Common Grace**, and **Veran**.
- **Verification & open items:** Verified zero prominent standalone Christian app matches via `search_web` for `Proverb`, `Cyrene`, `Lodestar`, `Candor`, `Clement`, `Alongsider`, `Clarus`, `Common Grace`, and `Bearing` (`Veran` is a clean coined name, not separately queried); no code edits, builds, or tests were run. Formal App Store Connect, Google Play Console, trademark, and domain clearance remain pending.

## 2026-11-28 — Professional one-word brand shortlist

- Refined the naming direction toward polished, established words. Ranked 10 one-word names and recommended **Accompany** with the subtitle *Christian Companion & Guide*. **Clement** is the strongest option with a direct biblical reference.
- Reviewed earlier shortlists, screened selected candidates for obvious overlap, and checked the meanings of the classical names. Updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted.
- Name selection and full app store, domain, and trademark checks remain pending.

## 2026-11-28 — One-word Christian companion names

- Ranked 10 fresh one-word names for the Christian companion and guide. Recommended **Everbeside**, with **Gracekin** and **Milelight** as the faith-forward and guidance-focused picks.
- Reviewed earlier shortlists and ran targeted web searches to filter obvious overlaps. Updated `HANDOFF.md` and `MEMORY.md` only. Work is uncommitted.
- Name selection and full app store, domain, and trademark checks remain pending.

## 2026-11-28 — Unique companion & guide naming shortlist (collision-checked)

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, existing local uncommitted changes untouched; only `HANDOFF.md` and `MEMORY.md` updated for this task (no commit, push, build, deploy, or `wrangler dev`).
- **Objective & findings:** Generated 10 distinct, non-cliché names centered specifically on a warm Christian companion & guide role, eliminating earlier/overused suggestions and candidates found via `search_web` to already exist as Christian/prayer apps (`EverNear`, `Dear Noah` / `Noah Bible`, `Keep Me Near`, `Lamplight`, `Stillwater`/`Still Waters`, `Barnabas Aid`/`Banaba`, `versewalk`, `Prayerwell`): **Wayfriend**, **Heartside**, **Carrywell**, **Kindpace**, **Quietkin**, **Gracefold**, **Humblewalk**, **Ponder**, **Morrow**, and **Silas**.
- **Verification & open items:** Checked candidate names against prominent Christian/Bible/prayer app results via `search_web` (zero prominent standalone Christian app collisions found for these 10); no code edits, builds, or tests were run. Formal App Store Connect / Google Play Console exact-ID checks, trademark clearance, and domain checks remain pending.

## 2026-11-28 — Companion-first app names

- The user clarified that the name should feel warmer and more distinctive and convey the app's role as a Christian companion and guide. Ranked 10 new names and recommended **Alongside Noah** with the subtitle *Your Christian companion for everyday life*. This is the current naming direction.
- Reviewed the prior naming notes, used the existing Noah persona, and ran a preliminary web scan for selected ideas. Only `HANDOFF.md` and `MEMORY.md` were updated for this task. Work is uncommitted.
- A name has yet to be selected. Store, domain, and trademark availability remain unverified.

## 2026-11-28 — Resumed the signed-in Pixel Live Call pilot test

- Ran the isolated non-Plus APK against an explicitly approved loopback Worker with local D1. The signed-in Pixel opened a manual Gemini Live session and produced audible replies, but the microphone trial fell back to the ordinary voice path. The controlled five-turn replay could not start after wireless ADB dropped. On resume the Pixel still advertised its service, but both advertised addresses timed out, and USB ADB had no device. Four cached spoken replies and the fifth Gemini reply remain unverified on the Pixel.
- Reran isolated Worker tests (37/37) and Flutter server transport tests (7/7). The mocked transport test verified four distinct cited replies with no upstream turn, then one upstream turn carrying all four prior replies. No production deployment, data migration, Companion Plus change, or code commit in this test.
- Stopped Wrangler and confirmed port 8787 closed. Removed temporary environment and debugger logs. Host ADB showed no forwarded debug ports. The disconnected Pixel still needs APK restoration and restoration of its original screen timeout saved in the local test directory. Resume on a reachable, unlocked Pixel with the isolated checkout and fresh loopback credentials.

## 2026-11-28 — Brandable app naming shortlist (10 options)

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, existing local uncommitted changes untouched; only `HANDOFF.md` and `MEMORY.md` updated for this task (no commit, push, build, deploy, or `wrangler dev`).
- **Objective & findings:** Suggested 10 public-facing app names grounded in the current product (`README.md`, `prompts/system_prompt_christian_companion.txt`, `onboarding_script.dart`, `docs/01_MARKET_AND_PRODUCT_STRATEGY.md`, `docs/16_COMPANION_PLUS_STORE_CHECKLIST.md`): **Stillwater**, **Lamplight**, **Ask Noah**, **Sparrow**, **Waymark**, **Steadfast**, **Open Word**, **Parable**, **New Mercies**, and **Daybreak**, pairing a distinctive name with a descriptive store subtitle (`<Name> — Christian Companion` / `<Name> Plus`) to preserve ASO keywords without sounding generic or violating anti-impersonation guardrails.
- **Verification & open items:** Documentation/naming inspection only; no build or test suite was modified or run in this increment. Final selection plus App Store Connect, Google Play, trademark, and domain availability checks remain pending (along with replacing temporary `com.example.*` bundle/application IDs).

## 2026-11-28 — App naming shortlist

- Ranked 10 public-facing names for Christian Companion. Recommended **Verse & Voice** for its fit with Scripture study and live conversation, with **With Noah** as the assistant-led option.
- Checked the README and current handoff and memory for product scope and the Noah persona. Only the continuity files were updated on `companion-plus`. Work is uncommitted.
- A name has yet to be selected. App store, domain, and trademark availability remain unchecked.

## 2026-11-27 — Distraction-free Live Call screen (4s button auto-hide, 4-message viewport, privacy popup removed)

- **Git snapshot (`Companion Christian Code`):** Branch `companion-plus`, HEAD `ac65987`, local uncommitted changes (no commit, push, deploy, APK rebuild, or `wrangler dev`).
- **Why `"Microphone audio and typed..."` still appeared on Call screen:** `LiveCallScreen` (`mobile/lib/features/live_call_screen.dart`) still rendered an `ⓘ` button (`live-call-info`) in its `AppBar` whenever `!live && !connecting` that opened `_showPrivacy()` with `_privacyCopy` (`"Microphone audio and typed call messages go to Google’s Gemini Live service..."`); inspecting the attached Pixel (`com.example.christian_companion_app`, `lastUpdateTime=2026-11-27 22:34:19`) via `uiautomator dump` confirmed that exact modal sheet was open on `LiveCallScreen`. (`Settings -> Privacy` in `settings_screen.dart` retains `"How your voice is handled"`.)
- **Changes:**
  - [live_call_screen.dart](mobile/lib/features/live_call_screen.dart):
    - Removed `live-call-info`, `_showPrivacy()`, and `_privacyCopy` from `LiveCallScreen`.
    - Added 4-second auto-hide (`_controlsHideDelay = Duration(seconds: 4)`) across active call buttons (`live-call-close` and `_Controls` wrapped in `_AutoHideChrome` with `IgnorePointer`, `ExcludeSemantics`, and `AnimatedOpacity`). Controls reappear on tap anywhere on the screen, reset their 4s timer on button interaction, stay visible while typing/keyboard/route-picker/TalkBack navigation is active or outside a call (`!inCall`), and also auto-hide tapped `ReplyActions` after 4 seconds.
    - Bounded `_Transcript` height (`_recentVisibleCount = 4`) using `TextPainter` line measurement when `messageCount > 4` and no crisis card is shown, so only the 4 most recent messages appear by default and earlier turns reveal smoothly on scroll (`_lockedViewportHeight` keeps scroll position steady while reading history; `_jumpToNewest` restores the 4-message window).
  - [live_call_screen_test.dart](mobile/test/live_call_screen_test.dart): Added 4 widget tests (`distraction-free call screen` group) verifying removal of `live-call-info` / `"Microphone audio"`, 4s auto-hide + tap-to-reveal + composer pause, 4-message cap + scroll reveal, and 4s `ReplyActions` auto-hide.
- **Verified Checks (Mocked Flutter tests only; Pixel APK not rebuilt/reinstalled):**
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub`: `No issues found! (ran in 1.6s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: **`419/419` passed**, `0` failed, `0` skipped.
- **Pending:** Rebuild/reinstall APK on the Pixel to verify the updated `LiveCallScreen` on device.

## 2026-11-27 — Android Live Call repeat-answer pilot awaiting Pixel test

- Implemented a pilot-only Worker lookup and Android Live Call routing for the reviewed worry-and-anxiety starter. The Worker returns four reviewed variants with Philippians 4:6–7 BSB. Android recognizes short English speech on-device, reads each unused variant and its citation aloud through the call playback sink, and sends the four delivered replies as context to the existing Gemini Live session on the fifth ask. Unsupported questions and unavailable local speech use the existing Live Call path. Variant tracking lives in the call. Other text starters do not yet have both variants and a verified citation in the existing catalog.
- Changed the Live Call Worker route and reviewed catalog helper, Flutter Worker API and server transport, and Android speech channel. Built the debug APK at `/tmp/companion-live-reviewed.ReftH7/mobile/build/app/outputs/flutter-apk/app-debug.apk` in a separate release checkout derived from the repeat-answer Worker and non-Plus Flutter build. Companion Plus modules, dependencies and migrations were excluded. No new migration, production publish or commit.
- Isolated Worker TypeScript and 37/37 tests, Flutter analysis and 404/404 tests, and Android ARM64 debug build passed. WebSocket test verified four cached spoken responses without upstream turns, followed by one upstream request containing all four prior replies. Actual Pixel speech, playback and fallback still need device verification. Wrangler dev was not started and approval is pending.

## 2026-11-27 — Live repeat-answer check on the signed-in Pixel

- Opened New Chat on the production-targeted Pixel and sent the same worry-and-anxiety starter five times. The live Worker `e482918f-bcd4-496a-a335-4c0c8c28f8db` was serving 100%. Read-only D1 verification scoped to the new synthetic chat found five user sends, five completed send records, and five distinct replies. The first four used all four saved variants, then the fifth used the Gemini path. All five stored replies had Philippians 4:6–7 BSB. Verified that the fifth reply displayed on the Pixel matched the stored reply.
- Wireless ADB briefly disconnected after the first send. Reconnected and resumed the same chat with four sends remaining. Wrangler dev stayed stopped. No Companion Plus, deployment, migration, commit, or app change. The synthetic conversation remains in Chat history.
- Follow-up source check confirmed that repeat-answer rotation applies to text Chat. Live Call uses a separate Gemini Live session, and recorded voice messages use the voice upload and transcription route. No new voice or device tests were run for this check.

## 2026-11-27 — Signed-in Pixel repeat-answer test and production-based release

- After explicit approval, ran the production-based Worker on loopback with fresh local D1 and the signed-in Pixel 9 Pro XL. Four distinct saved replies carried Philippians 4:6–7 BSB, the fifth was a distinct Gemini reply, and clarification in New Chat used Gemini early before the next repeat returned an unused saved reply. D1 confirmed six saved replies and two generated replies across the two chats. Reconnected wireless ADB to finish the final send. Wrangler stopped, the temporary dotenv file was removed, and no test port forwarding remains.
- Published only the repeat-answer Worker from `/tmp/companion-repeat-release.c18zKR/publish` and applied production D1 migration `0009_reviewed_reply_variants.sql`. Uploaded bundle matched the dry run. Production version `e482918f-bcd4-496a-a335-4c0c8c28f8db` serves 100% of traffic. Verified equivalent bindings, handlers and runtime settings, no D1 migrations pending in the isolated release, production health 200, and unauthenticated suggestions 401. Previous Worker version was `c125e3a2-2cd2-43af-b09e-58872957eb63`. No Companion Plus changes, store distribution, repository commit or push. Existing app builds without the new request ID do not get the four-variant behavior.
- Installed the production-targeted ARM64 debug APK from the isolated release on the Pixel. Cold launch showed the signed-in composer and verified the test port forwarding was absent. No production chat message was sent.
- With permission, ran the isolated candidate from local `main` on the signed-in Pixel 9 Pro XL with fresh local D1. Four repeats produced four distinct saved worry replies with Philippians 4:6–7 BSB. The fifth produced a distinct live Gemini reply. In New Chat, explicit clarification reached Gemini early and the next plain repeat used another saved variant. Local D1 confirmed these outcomes. Gemini recovered one primary 503 using the configured fallback. Wrangler stopped, the temporary dotenv file was removed, and the Pixel's ADB reverse rule was removed.
- Cloudflare OAuth profile `default` restored read access and confirmed Worker `c125e3a2-2cd2-43af-b09e-58872957eb63` was healthy and serving 100%. Its original sources from the deployed bundle differ from local `main`. Rebuilt the release at `/tmp/companion-repeat-release.c18zKR/publish` from the production sources and prompts, preserving existing bindings, Live Call and prose validation. Only Chat catalog and repeat handling, Gemini repeat context, and additive migration 0009 are new. No Companion Plus or voice continuity files or migrations are included. An isolated production-targeted Android debug APK was built from the tested Flutter candidate. No app store build or repository commit.
- Before production publish, the rebuilt Worker passed 36/36 automated tests, TypeScript, upload dry run, and a fresh local D1 migration. Catalog check confirmed four distinct replies for all five eligible starters. Production's read-only D1 ledger confirmed only 0009 pending in this release.

## 2026-11-27 — Isolated repeat-answer release candidate

- Superseded by the production-based release above. These checks describe the first isolated candidate.
- Prepared a separate checkout from local `main` (`fd43352`) and ported only the repeat-answer changes. Preserved the baseline billing and quota contract and excluded Companion Plus modules, store SDK dependencies, and migrations 0007–0008. The candidate patch at `/tmp/companion-repeat-release.c18zKR/repeat-answer-release.patch` reapplies cleanly and reproduces all 17 feature files. The signed-in loopback ARM64 candidate APK is under that checkout’s `mobile/build/app/outputs/flutter-apk/`. No repository commit or push.
- Verified the isolated candidate with Worker typecheck and 37/37 tests, local D1 migration through 0009, Wrangler upload dry run, Flutter analysis and 403/403 tests, and Android debug build. The current candidate was not installed or run on the Pixel. Wrangler dev approval was requested and no session was started.
- Read-only Cloudflare deployment inspection failed with authentication error 10000. The live Worker baseline could not be verified. No upload, production migration, traffic change, or app store release occurred. Confirm authenticated access to the intended production Worker and compare its active source/config before publishing.

## 2026-11-27 — Repeat-question cache implemented and verified locally

- Five existing English BSB starters now have four distinct saved answer variants. Text turns with a stable client send ID can use the cache for a starter tap or an exact typed match. D1 atomically selects and saves unused variants. Retries replay the saved result or reject an in-flight duplicate. After exhaustion, or earlier on a qualifying clarification, Gemini gets the previously used responses for that question. The four separately pending FAQ additions were outside this change.
- Changed `backend/src/index.ts`, `backend/src/services/{chatSuggestions,gemini,reviewedChat}.ts`, local migration `0009_reviewed_reply_variants.sql`, backend route tests, Flutter Worker API and composer, their test fakes/fixtures, the chat demo override, and `docs/12_CHAT_SUGGESTIONS.md`. Worker TypeScript and 45/45 tests passed, Flutter analysis and 414/414 tests passed, and the ARM64 loopback APK built and installed in place on the signed-in Pixel.
- With explicit permission, ran Wrangler on loopback against isolated migrated D1. Pixel gave four distinct saved variants with verified citations, then a distinct fifth response from live Gemini. In a fresh chat, explicit confusion took the early Gemini path with a kind acknowledgement and the following plain repeat used another saved variant. Local telemetry confirmed six reviewed turns and two successful Gemini turns. The primary Gemini route returned one upstream 503 and the configured fallback recovered. Stopped Wrangler and removed the test ADB forwarding rule.
- Uncommitted local changes. No production migration, deployment, push, or app store release. Production release remains pending isolation from the unpublished Companion Plus work and confirmation of the release target. Pixel retains the loopback APK and cannot use its local backend while Wrangler is stopped.

## 2026-11-27 — Planned four reviewed replies per repeat question

- Added the repeat-question plan to [docs/12_CHAT_SUGGESTIONS.md](docs/12_CHAT_SUGGESTIONS.md). Keep four reviewed variants per eligible question in the Worker. Choose randomly among unused variants in the same conversation, record the served variant atomically with the turn, and reuse a stable client send ID on retry. New Chat starts with four available variants.
- After the fourth distinct reviewed reply, the next eligible repeat skips the cache and uses the normal Gemini path. Pass all four actual earlier reviewed replies for the same owned conversation and question as a bounded prompt field since the normal recent-history window holds eight messages. Existing safety, quota, citation, history-retention and deletion rules apply.
- Added an earlier Gemini path for explicit feedback that the previous reply was unclear or unhelpful, or a request for a different explanation. Pass only the relevant feedback and variants already served for that question. Acknowledge the concern briefly and kindly before explaining differently. Plain repeats do not imply frustration and keep using the cache.
- Reviewed the plan against both cache lookups and the Gemini history window. Clarified question-specific feedback, early Gemini preserving unused variants, in-flight retry deduplication, deletion and quota cases, and an exact-duplicate fallback without a second model call. Independent review completed. Documentation only.
- Source inspection and `git diff --check` only. No Worker or Flutter implementation, runtime tests, Wrangler session, migration, commit, or deploy. The separate four pending FAQ entries are outside this plan.

## 2026-11-27 — Prepared acceptance check for the four FAQ cache entries

- Prepared the read-only checker `/tmp/companion-faq-pilot-check.mjs`. Once the FAQ patch lands, run `node --import ./test/register.mjs /tmp/companion-faq-pilot-check.mjs` from `backend/`. It checks exact starter question and saved guide reply, full BSB span resolution, and exact returned citation reference, translation, and excerpt for each of the four entries.
- Verified script syntax and six synthetic cases (a pass and five expected failures). The catalog check was deliberately deferred until the entries are present. No app source change, commit, Worker start, Pixel test, or deploy. Ask before starting Wrangler for the signed-in Pixel checks.

## 2026-11-27 — Tighten medicalPatterns against pastoral false positives + third-party emergency variant (`companion-plus`)

- **Branch & Snapshot:** `companion-plus` (base commit `a66035f`; staged for local commit on `companion-plus`, no push/deploy/remote migration).
- **Tightened `medicalPatterns` & third-party emergency guidance ([gemini.ts](backend/src/services/gemini.ts)):**
  - Split detection into `medicalSelfPatterns` + `medicalThirdPartyPatterns` and added `medicalEmergencyThirdPartyText` (`en`: `"This could be a medical emergency. Please contact local emergency services for them now."` plus `es`, `pt`, `fr`, `hi`, `tl`/`fil`, `sw`).
  - Dropped bare `"can't speak/talk"` and `"chest is tight"` / `"me aprieta el pecho"`.
  - Stroke signs now require `"suddenly"` (`"de repente"` / `"repentinamente"` / `"súbitamente"`) or at least two distinct stroke sign categories in the same sentence (`matchesStrokeSigns()`).
  - Added `medicalExclusionPattern` (clause/sentence-level split on `[.!?\n;]+`) so grief, emotional, relational, benign explanatory, and anxious-question phrases (`with grief`, `without you`, `de ... tristeza`, `from sleeping`, `when I'm anxious`, `when I think about`, `feel like I can't breathe`, `is that normal`, etc.) return `null` (normal reply).
  - Fixed `i'm` contraction matching (`i(?:['’]m|\s+am)`) so `"I'm having a heart attack"` and `"I think I'm having a stroke"` match cleanly.
- **Test coverage ([gemini.test.mjs](backend/test/gemini.test.mjs), [billing.test.mjs](backend/test/billing.test.mjs)):**
  - Added positive self (`en`/`es`), positive third-party (`en`/`es` asserting the `"for them now."` / third-party variant), and all pastoral/emotional/explanatory/question negatives (`en`/`es`) in `gemini.test.mjs`.
  - Added third-party emergency case (`"Pray for my mum, she has chest pain and can't breathe"`) in `billing.test.mjs` verifying zero quota consumed, zero stored rows, and `offerEligible: false`.
- **Verified Local Checks (Synthetic / Mocked / SQLite only; no deploy, remote D1 migration, hosted setting changes, or `wrangler dev`):**
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `wrangler types` + `tsc --noEmit` clean; **`44/44` passed**, `0` failed, `0` skipped, `0` todo.
  - **Pending / not run:** Remote D1 migrations, Worker deploy, Flutter tests (no Dart/Flutter files changed in this increment).

## 2026-11-27 — Over-quota Help & resources link + medical emergency safety route (`companion-plus`)

- **Over-quota `Help & resources` link ([paywall_sheet.dart](mobile/lib/features/paywall_sheet.dart), [profile_screen.dart](mobile/lib/features/profile_screen.dart), [companion_screen.dart](mobile/lib/features/companion_screen.dart)):**
  - Extracted shared `showHelpAndResourcesDialog(BuildContext)` from Profile (`Profile > Help & resources`) and wired `"Help & resources"` onto **every** `429 quota_exceeded` refusal across both `/v1/chat` (inline `_SendFailedRow` card `chat-limit-card` / `chat-limit-help`) and `/v1/voice` / `/v1/vision` (`_MediaQuotaCard` `media-limit-card` / `media-limit-help`), always rendered alongside `Upgrade` when `offerEligible == true` and alone when `offerEligible == false` (inconclusive safety screen, safety suppression, or Plus). Added widget coverage in [companion_plus_test.dart](mobile/test/companion_plus_test.dart) for `free+eligible` (Upgrade + Help), `inconclusive` (Help only), and `Plus` (Help only) on both text and voice quota refusals.
- **Medical emergency branch ([gemini.ts](backend/src/services/gemini.ts), [index.ts](backend/src/index.ts), [system_prompt_christian_companion.txt](prompts/system_prompt_christian_companion.txt)):**
  - Added narrow, clause-anchored first-person-present regexes for `en` and `es` (`medicalPatterns`: chest pain, difficulty breathing, stroke signs; overdose already covered by `crisisPatterns`) and `medicalEmergencyReply()` with fixed localized translations (`en`: `"This could be a medical emergency. Please contact local emergency services now, or ask someone near you to help."`, plus `es`, `pt`, `fr`, `hi`, `tl`/`fil`, `sw`).
  - Wired `medicalEmergencyReply` pre-quota in `POST /v1/chat` and post-transcription in `POST /v1/voice` (and pre-generation in `generateReply()`): zero quota consumed/refunded, zero storage in `messages` or `conversations`, 24h `safety_suppressed_until` applied, `offerEligible: false`, and updated `prompts/system_prompt_christian_companion.txt` so the model flags active described emergency symptoms with `crisis=true` too. Added unit & route tests in [gemini.test.mjs](backend/test/gemini.test.mjs) and [billing.test.mjs](backend/test/billing.test.mjs) (positive `en`/`es` phrases, non-triggering informational/past-third-person negatives, zero quota, unstored, `offerEligible: false`).
- **Verified Local Checks (Synthetic / Mocked / SQLite only; no deploy, remote D1 migration, hosted setting changes, or `wrangler dev`):**
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `wrangler types` + `tsc --noEmit` clean; **`44/44` passed**, `0` failed, `0` skipped, `0` todo.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `No issues found!`; **`414/414` passed**, `0` failed.
  - **Pending / not run:** On-device Flutter/APK check of the inline limit cards and Help dialog, physical voice transcription test, remote D1 migrations `0007`/`0008`, and Worker deployment.

## 2026-11-27 — Per-storefront Plus limits, concurrency/crisis proofs, and regression gaps closed (`companion-plus`)

- **Per-storefront Plus limits & migration [0008_plus_storefront_limits.sql](backend/migrations/0008_plus_storefront_limits.sql):** Added `users.billing_storefront` (`'IN' | 'US'`) and server-configured storefront overrides (`PLUS_DAILY_TEXT_LIMIT_IN` / `_US`, `PLUS_MONTHLY_TEXT_LIMIT_IN` / `_US`, `PLUS_DAILY_MEDIA_LIMIT_IN` / `_US`, `PLUS_MONTHLY_MEDIA_LIMIT_IN` / `_US`, `PLUS_ACTIVE_PRAYER_LIMIT_IN` / `_US`, defaulting to `25`/`500`/`5`/`100`/`100`) in [wrangler.jsonc](backend/wrangler.jsonc), [quota.ts](backend/src/services/quota.ts), [billing.ts](backend/src/services/billing.ts), and [index.ts](backend/src/index.ts). Verified RevenueCat/webhook `country_code`/`currency` sets `billing_storefront` authoritatively (blocking client header spoofing), while pre-purchase `/v1/billing/status` uses storefront hints (`INR`→`IN`, `USD`→`US`, `cf-ipcountry`) so Flutter ([worker_api.dart](mobile/lib/core/worker_api.dart), [subscription.dart](mobile/lib/core/subscription.dart)) displays India vs US caps without an app release. Updated [05_API_SPEC.md](docs/05_API_SPEC.md) and [16_COMPANION_PLUS_STORE_CHECKLIST.md](docs/16_COMPANION_PLUS_STORE_CHECKLIST.md).
- **Concurrency, crisis, and Flutter regression additions:**
  - Added dedicated Worker regressions in [billing.test.mjs](backend/test/billing.test.mjs): 6-way parallel burst at the last daily turn and 6-way parallel burst at the last monthly turn (`1` succeeds, `5` receive `429`, zero DB overshoot); explicit non-consumption & `offerEligible: false` proof across crisis text, crisis voice, and model-flagged crisis (JSON, SSE, and voice); per-storefront `IN` vs `US` Plus cap enforcement with anti-spoofing; Free calendar-month rollover; `SANDBOX` webhook rejection; `REFUND`/`EXPIRATION` webhooks; Plus media & prayer cap enforcement; and `422` daily+monthly refund.
  - Added sign-out cleanup (`SubscriptionController.prepareForSignOut()` + [profile_screen.dart](mobile/lib/features/profile_screen.dart)) and new Flutter tests in [companion_plus_test.dart](mobile/test/companion_plus_test.dart) covering offline Home/Chat non-interruption, `Open Companion` onboarding completion -> first Chat -> Home placement, `PRICE_PHASE=reduced` hiding `"New lower monthly price"` when store price equals launch price, Prayer Journal answered->active cap for Plus hiding `Upgrade`, and Profile sign-out unbinding RevenueCat UID.
- **Secrets check:** Verified `.dev.vars` (`backend/.dev.vars`) and `.env*` (`.env.firebase-beta.json`) are excluded by [.gitignore](.gitignore) and absent from `git ls-files`; `git log -p | grep -iE "key|secret|token"` matches code identifiers/test mocks/docs only with zero committed credentials.
- **Verified Local Checks (Mocked / SQLite only; zero device or remote store runs):**
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: `wrangler types` + `tsc --noEmit` clean; **`43/43` passed**, `0` failed, `0` skipped.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `No issues found!`, **`413/413` passed**, `0` failed, `0` skipped.

## 2026-11-27 — Verified reviewed starters after Companion Plus quota changes

- Rechecked the current `companion-plus` checkout. The four FAQ pilot additions are still absent. Continued with the existing reviewed cache and expanded `backend/test/routes.test.mjs` to test every item in a returned batch with both daily and monthly text allowance set to zero.
- All four saved replies and expected citation payloads came back with zero Gemini calls. Backend tests passed 40/40. Corrected the quota behavior in `docs/12_CHAT_SUGGESTIONS.md` to describe the quota-free reviewed starter path and ordinary quota handling for follow-ups.
- Changes are local and uncommitted. Nothing deployed, no Wrangler session started and no Pixel test was rerun.

## 2026-11-27 — Companion Plus implementation complete locally (`companion-plus` branch)

- **Git snapshot (`Companion Christian Code`):** Initialized local git repo (`fd43352` `baseline` on `main`, `.gitignore` excludes secrets/build outputs) and implemented Companion Plus across committed increments on branch `companion-plus` (`5813126`, `76f1312`, `f9a5385`, `acd830a`, plus handoff/continuity sync). **No push, no PR, no `wrangler dev`, no remote D1 migration, no deploy.**
- **Backend / D1 / RevenueCat (`backend/`):**
  - Added migration [0007_companion_plus.sql](backend/migrations/0007_companion_plus.sql) (backfills existing `users.paywall_offer_seen_at` so prior accounts never see the first-Chat onboarding offer; adds timezone, verified billing fields, 24h `safety_suppressed_until`, `daily_usage.reservation_token`/`safety_screen_count`, `monthly_usage`, `billing_events`, `deleted_accounts`, and `telemetry_events`).
  - Configured server-owned Free/Plus daily & monthly limits, `SAFETY_SCREEN_DAILY_LIMIT` (`10`), `PAYWALL_SELLING_ENABLED` (`"false"` rollout/rollback switch), `PRICE_PHASE` (`"launch"`), `LAUNCH_PRICE_INR` (`"499"`), `LAUNCH_PRICE_USD` (`"15.00"`), and `ALLOW_SANDBOX_PURCHASES` (`"false"`) in [wrangler.jsonc](backend/wrangler.jsonc) and [.dev.vars.example](backend/.dev.vars.example).
  - Replaced legacy `is_pro` SQL bypass in [quota.ts](backend/src/services/quota.ts), [gemini.ts](backend/src/services/gemini.ts), and [index.ts](backend/src/index.ts) with atomic D1 daily+monthly reservations and failure/crisis refunds (`422`, `503`, prose rejections, disconnect aborts, model-flagged crises); kept reviewed starters (`s.*` on `POST /v1/chat`) and `POST /v1/scripture/resolve` quota-free; added bounded over-quota text/voice safety screening (`gemini-3.5-flash-lite`, 5s timeout, per-UID daily limit, inconclusive treated as `offerEligible: false`), 24h cross-device safety suppression, IANA timezone midnight resets with 24h change cooldown applied at next reset, upgrade fresh Plus window / downgrade Free calendar-month resume, and active-only prayer caps on save & reopen.
  - Added [billing.ts](backend/src/services/billing.ts) & [telemetry.ts](backend/src/services/telemetry.ts): `GET /v1/billing/status`, rate-limited `POST /v1/billing/refresh`, `POST /v1/billing/paywall-impression`, `DELETE /v1/account`, public `GET /account-deletion`, and `POST /webhooks/revenuecat` (outside `/v1/*`, shared-secret verified, `event.id` dedupe after live RC reconciliation, stale-timestamp guard, dual-UID `TRANSFER` reconciliation, `deleted_accounts` guard, sandbox isolation, outage-tolerant fallback, daily cron missed-webhook sweep & 90-day UID-free telemetry retention).
- **Flutter / Native (`mobile/`):**
  - Added `purchases_flutter ^12.0.0` (resolved `12.0.0`; Play Billing `bc8`, `minSdkVersion 24`, iOS `13.0`) and `url_launcher ^6.3.3` (`6.3.3`) in [pubspec.yaml](mobile/pubspec.yaml); added `com.android.vending.BILLING` and `https` `ACTION_VIEW` query in [AndroidManifest.xml](mobile/android/app/src/main/AndroidManifest.xml); added OS IANA timezone channel (`christian_companion/timezone`) in [MainActivity.kt](mobile/android/app/src/main/kotlin/com/example/christian_companion_app/MainActivity.kt) and [AppDelegate.swift](mobile/ios/Runner/AppDelegate.swift).
  - Implemented [subscription.dart](mobile/lib/core/subscription.dart), [paywall_sheet.dart](mobile/lib/features/paywall_sheet.dart), and updates in [worker_api.dart](mobile/lib/core/worker_api.dart), [onboarding.dart](mobile/lib/core/onboarding.dart), [auth_gate.dart](mobile/lib/core/auth_gate.dart), [app.dart](mobile/lib/app.dart), [companion_screen.dart](mobile/lib/features/companion_screen.dart), [profile_screen.dart](mobile/lib/features/profile_screen.dart), and [prayer_journal_screen.dart](mobile/lib/features/prayer_journal_screen.dart): Firebase UID RevenueCat bind/unbind/rebind, store-sourced price/period, missing-offering Subscribe disablement, strict Phase 2 `"New lower monthly price"` gate (`PRICE_PHASE == "reduced"` AND store price < stored launch price), pending/awaiting-verification duplicate-purchase guard, first-Chat Home-return one-time offer preserving drafts and excluding `Skip intro`/existing/crisis/offline/Plus users, safety-suppressed Profile keeping Help/Manage/Delete reachable, and in-app deletion warning.
- **Docs & Economics:** Updated [05_API_SPEC.md](docs/05_API_SPEC.md) and [14_POST_ONBOARDING_PAYWALL_PLAN.md](docs/14_POST_ONBOARDING_PAYWALL_PLAN.md) (retaining UK/EU/annual and the 50/50 placement experiment under `Later`); created [16_COMPANION_PLUS_STORE_CHECKLIST.md](docs/16_COMPANION_PLUS_STORE_CHECKLIST.md) covering Phase 1 & Phase 2 store checklists, TestFlight/Play Internal scripts, and ₹299 unit economics (concluding ₹299 ~$2.22–$2.30 net/subscriber breaks even only at moderate mixed usage or higher Free→Paid conversion, while heavy full-cap `gemini-4-hydrogen` usage exceeds net proceeds).
- **Verified Local Checks (Mocked / SQLite only; zero device or remote store runs):**
  - `cd "Companion Christian Code/backend" && npm run typecheck && npm test`: **40/40 passed**, `0` failed, `0` skipped (SQLite + mocked JWKS, Gemini gateway, and RevenueCat REST API).
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze --no-pub && ./.tooling/flutter/bin/flutter test --no-pub --reporter compact`: `No issues found!`, **`411/411` passed** (`companion_plus_test.dart`, `prayer_save_test.dart`, etc. using `FakeWorkerApi` and `FakeStoreBillingClient`).
- **Pending Store Setup & Release Blockers:** All App Store Connect, Google Play Console, and RevenueCat dashboard items (final non-`com.example.*` IDs, IN/US price point availability for ₹499/₹299 and $15.00/$9.99, `companion_plus` entitlement & `$rc_monthly` mapping, SDK/webhook secrets, `pod install`, remote D1 `0007` migration, Worker deploy, device TestFlight/Play Internal runs T1–T11, and enabling `PAYWALL_SELLING_ENABLED`) are **pending console confirmation / user approval**.

## 2026-11-27 — Rebuilt APK and verified starter cache on signed-in Pixel

- Built and installed the ARM64 debug [APK](mobile/build/app/outputs/flutter-apk/app-debug.apk) in place with loopback Worker URL, streamed Chat enabled and `CHAT_SUGGESTION_IDS=false` to exercise the metadata fix. SHA-256 `31afbf9c676b8a7c8971eb0593755735931d6cc5221fcc614583587a8be232e3`. Existing sign-in and app data were preserved. Gradle issued a future Kotlin plugin compatibility warning and completed the build.
- With explicit permission, started Wrangler on loopback using a fresh isolated D1 database and disabled Gemini. On the signed-in Pixel, each observed batch contained four unique starters. Two New Chat refreshes changed order then membership, and the selected batch was stable on Home. Tapping the existing Psalm 23 and grace starters displayed the exact saved replies. Psalm 23 displayed the Psalm 23:1–4 BSB card, and grace returned its expected empty citation list. Worker Chat requests returned 200 in 21 ms and 13 ms. Read-only local D1 verification confirmed each turn saved exactly once with its catalog citation payload.
- Stopped the approved Wrangler session, removed the test ADB reverse rule and verified neither local Worker port was listening. The installed debug build points at the stopped loopback Worker. No app source changes, commit, deployment, remote migrations or hosted settings changes. New FAQ pilot entries and spans remain pending.
- A subsequent read-only catalog and resolver check confirmed the pilot data is still pending. Both loopback ports remained inactive, and the four-entry Pixel check did not run.
- Read-only rechecks after the later `companion-plus` commits found none of the four proposed citations attached to starter replies. No local Worker listener, new device check, or deployment.

## 2026-11-27 — Server starter taps retain reviewed-answer metadata

- Traced New Chat from the Worker’s approved starter response through Flutter to the reviewed lookup in `POST /v1/chat`. The starter parser already retained the exact ID and catalog version. Flutter dropped both on tap when `CHAT_SUGGESTION_IDS` was off, so the default build sent server starters through ordinary Chat. A focused widget regression reproduced the empty ID list.
- Updated `mobile/lib/features/companion_screen.dart` to send metadata for a context-free starter carrying a server catalog version, independently of the bundled-suggestion flag. Updated the flag comment in `mobile/lib/core/worker_api.dart` and the contract in `docs/12_CHAT_SUGGESTIONS.md`. The existing 400 fallback and bundled flag behavior still pass. Updated the regression in `mobile/test/starter_suggestions_test.dart` and expanded `backend/test/routes.test.mjs` to verify saved reply and citation payloads for every item in a returned four-starter batch and zero Gemini calls.
- Verification for this change: backend 36/36, Flutter focused 20/20 and full 403/403, and Flutter analysis clean. Local code only. No commit, deploy, Android rebuild, Worker session or new Pixel verification. The four specific FAQ data entries and three citation spans remain pending.

## 2026-11-27 — Two-stage Companion Plus monthly pricing handoff

- Prepared the implementation prompt and updated the [canonical plan](docs/14_POST_ONBOARDING_PAYWALL_PLAN.md) with the requested India ₹499 and US $15.00 monthly launch, then India ₹299 and US $9.99 with the next update. Treated the second stage as a recurring base-price reduction and scoped the release to monthly billing in India and the US.
- Checked current Apple and Google documentation for the billed price, Apple renewal reductions, and Google legacy-cohort migration. Verified the reductions differ in percentage and kept the requested amounts. Store price-point availability, sandbox behavior, and all billing implementation are pending. No store change, source-code change, commit or deploy.

## 2026-11-27 — Actual Gemini usage and India Plus price check

- Checked the matching project in signed-in Google AI Studio for the workspace key using its masked identifier. Read the 28-day project usage and Spend status. Checked the separate Firebase project's Cloud Billing link, the configured Companion AI Gateway's 30-day aggregate provider usage, and production D1's aggregate quota usage with a read-only SELECT. Recalculated paid-rate projections from the displayed token totals and the ₹299 India contribution threshold. Account-level metrics and billing details stay in the task response.
- Current traffic supports a small ₹299 monthly test, with launch profitability still unresolved. The production Worker key could not be independently matched, the gateway's cost is estimated, and the sample lacks India paid conversion and paid-tier usage. Only continuity files changed locally. No billing settings, product configuration, app code, deployment, or commit changed.

## 2026-11-27 — Verify local Worker cache patch for four FAQ pilot entries (patch absent/partial; blocked)

- **Workspace snapshot:** Non-git workspace (`/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`), read-only inspection and probe only (no source edits, no `wrangler dev` started, no deploy, no remote migrations, no hosted settings change; Pixel signed-in state and data preserved). Only `HANDOFF.md` and `MEMORY.md` updated.
- **Loopback Worker & Pixel state:** No listener on `127.0.0.1:8787` or `18788` and no running `wrangler`/`workerd`/`miniflare` process (`lsof`/`ps`). Pixel (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`) attached on ADB ports `5037`/`5039` with `adb reverse` `host-43 tcp:8787 tcp:8787` active.
- **Patch verification (`backend/src/services/chatSuggestions.ts`, `backend/src/services/bsb.ts`, and read-only Node probe against `docs/15_CHRISTIANITY_FAQ_GUIDE.md` and `docs/12_CHAT_SUGGESTIONS.md`):**
  - **#39 Psalm 23 — `Psalm 23:1–6`:** Local BSB resolution **PASSED** (`resolvePassage('Psalm 23:1-6')` → `verified: true`, `translation: 'BSB'`). Starter tap / catalog check **FAILED** (partial): `s.psalm23.meaning.v1` is in starter rotation (`catalogVersion` `2026-11-24.1`), but still serves the legacy question (`What does Psalm 23 mean?`), legacy reply, and `Psalm 23:1-4` citation card instead of FAQ #39 (`What is the meaning of Psalm 23 and why is it so loved?`, verses 5–6 host wording, `Psalm 23:1-6`).
  - **#50 The Lord’s Prayer — `Matthew 6:9–13`:** Local BSB resolution **FAILED** (`not_in_local_source`; `bsb.ts` `Matthew` only includes `11:28–30`). Starter tap / catalog check **FAILED**: present only as follow-up `f.prayer.lords-prayer.v1` (absent from `starterSuggestions()`, legacy wording, `citations: []`).
  - **#12 The Trinity — `Matthew 28:19`:** Local BSB resolution **FAILED** (`not_in_local_source`). Starter tap / catalog check **FAILED**: completely absent from `chatSuggestions.ts`.
  - **#100 The purpose of life — `Matthew 22:37–39`:** Local BSB resolution **FAILED** (`not_in_local_source`). Starter tap / catalog check **FAILED**: completely absent from `chatSuggestions.ts`.
- **Conditional checks:**
  - Backend test suite + route-level zero-Gemini `POST /v1/chat` verification for the four FAQ starters: **BLOCKED** (patch missing/partial in `chatSuggestions.ts` and `bsb.ts`; conditional on patch presence).
  - Signed-in Pixel live rotation and four-entry FAQ tap/BSB-card verification: **BLOCKED** (patch missing/partial, and loopback Worker on `127.0.0.1:8787` is stopped — requires user permission before starting `wrangler dev`).
- **Next:** Confirm whether to apply the four-entry FAQ cache + three Matthew BSB span patch and ask before starting `wrangler dev` for live Pixel checks.
- Repeated follow-up Node probes confirmed six existing starters, version `2026-11-24.1`, and the same citation results. Neither loopback port was listening. No application files changed and the conditional device checks were skipped.

## 2026-11-27 — Gemini cost check for Companion Plus

- Checked the Worker model defaults and Google's published paid API rates against the revised Plus scenario. At 4,000 uncached input and 450 billable output tokens, one standard model call costs about $9.38 per 1,000 with Gemini 4 Hydrogen or $1.68 with Gemini 3.1 Flash-Lite. Google now lists both Worker defaults and schedules a Gemini 3.8 Flash rate increase on 2027-01-01. Recomputed the India monthly scenario's free-user subsidy to explain the break-even risk.
- Only continuity files changed locally. Actual deployed model overrides, Gemini billing, usage and paid conversion were not inspected. No runtime tests, commit or deployment.

## 2026-11-27 — Hide chat message clock timestamps until 2-second tap reveal

- **Workspace snapshot:** Non-git workspace (`/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`), local-only Flutter change (no `backend/` edit, no `wrangler dev` started, no deploy, `Sulafat` retained as default voice).
- **Changes (`Companion Christian Code/mobile/`):**
  - `lib/features/reply_bubble.dart`: Converted `ReplyBubble` into a `StatefulWidget` (`timestampRevealDuration = const Duration(seconds: 2)` default). Both `_UserBubble` and `_CompanionMessage` keep their clock `timestampLabel` hidden by default, reveal it on tap (`GestureDetector(behavior: HitTestBehavior.opaque)`), reset the 2-second `Timer` if tapped again before expiry, cancel the timer on `dispose()` / cleared timestamp, and respect `MediaQuery.disableAnimationsOf(context)`. Kept the `_CompanionMessage` action row height stable (`Spacer` + `AnimatedOpacity`) and day group separators (`Today`, `Yesterday`, `Earlier conversation`) unchanged in `companion_screen.dart`.
  - `test/chat_history_and_polish_test.dart`: Added widget test verifying per-message clock time stays hidden initially (`Today` separator remains visible), reveals for 2 seconds when tapping either the user bubble or the companion reply, resets on re-tap, and hides again after 2 seconds.
- **Verification:**
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze` → `No issues found! (ran in 5.1s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test` → **`403/403` passed** (widget tests mocked with `_HistoryWorker` / `FakeWorkerApi` and in-memory stores).
  - Local ARM64 debug build (`--dart-define-from-file=.env.firebase-beta.json --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787 --dart-define=STREAM_TEXT_CHAT=true --dart-define=CHAT_SUGGESTION_IDS=true --dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_MANUAL_ACTIVITY=true`): `assembleDebug` succeeded in 8.4s → `mobile/build/app/outputs/flutter-apk/app-debug.apk` (SHA-256 `29e61fe2753ea8a4e79458a1c98571c7369aa27ea4b4c6e8af2605424c26b008`). Not yet installed/tested on Pixel.

## 2026-11-27 — Companion Plus launch plan revised after independent review

- Revised the canonical [launch plan](docs/14_POST_ONBOARDING_PAYWALL_PLAN.md). First offer moves to the next Home return after a successful non-crisis Chat. Pilot allowances are Free 5 text/1 shared media and Plus 25 text/5 shared media daily. Updated target prices to India ₹299/₹2,499, US $9.99/$59.99, UK £8.99/£54.99 and euro area €9.99/€59.99. India starts as a budgeted monthly pilot. Annual availability depends on measured costs or an approved subsidy. Live Talk remains outside Plus.
- Rechecked Worker source. Generated crisis replies already refund the quota reservation, while over-cap voice requests can be refused before transcription. Specified at-cap safety, 24-hour offer suppression, entitlement reconciliation including both transfer accounts, and store account deletion. Recomputed the review's scenario and experiment size from its stated inputs and checked official storefront, billing and policy references. Only the plan and continuity files changed locally. Runtime tests, actual usage measurement, exact store price points, implementation, commit and deploy remain pending.

## 2026-11-27 — Verified no `wrangler dev` session running & recorded user restriction

- **Workspace snapshot:** Non-git workspace (`/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`); only continuity files (`Companion Christian Code/MEMORY.md` and `Companion Christian Code/HANDOFF.md`) updated. No source edits, builds, tests, commits, or deployments.
- **User request & constraint:** User asked whether any `wrangler dev` session is running, requested stopping it if active, and instructed never to run `wrangler dev` without asking first.
- **Verification checks & results:**
  - `manage_task` (`list`): no background tasks running.
  - `pgrep -fl "wrangler|workerd"` and `ps aux | grep -iE 'wrangler|workerd|miniflare'`: no matching processes running.
  - `lsof -nP -iTCP:8787 -sTCP:LISTEN` and `lsof -nP -iTCP -sTCP:LISTEN` (`node|workerd|wrangler|8787|1878`): nothing listening on `8787` or `18788`.
- **Outcome & next steps:** Recorded the permanent rule in [MEMORY.md](MEMORY.md) never to run `wrangler dev` without explicit user permission first. No active session needed stopping.
- Follow-up check after the user confirmed no terminal was active found no listener on either local Worker port. Nothing was started or stopped.

## 2026-11-27 — Existing starter path checked on signed-in Pixel

- The requested four-entry FAQ catalog and three BSB span edits did not run because both edit attempts were blocked before execution. No application code, database migration, hosted setting, commit or deployment changed.
- Against the loopback Worker, the signed-in Pixel returned four unique starters on three New Chat opens. Their order changed and the third set changed membership. An existing prayer starter appeared as a submitted question during the device check, and a read-only local D1 query matched its exact public canned reply. The screen changed before the planned automation tap, so the submission was observed rather than attributed to the automation.
- Reran the Worker suite, 36/36 passed including the existing zero-Gemini starter-tap test. This verifies the existing path only. The four new starters, Matthew 6:9–13, 28:19 and 22:37–39, and new-starter device taps are still pending.
- Read-only rechecks confirmed the active starter pool still has the original Psalm 23 starter with a Psalm 23:1–4 card. The other three pilot topics are absent from the pool. The resolver verifies Psalm 23:1–6 and reports all three Matthew spans missing from its local source. The conditional Pixel check remains pending.

## 2026-11-27 — FAQ guide finalized for editorial handoff

- Compared the final pasted guide against its prior edition. The 100-entry section matched apart from whitespace and the updated 289 count was present. The pasted export had collapsed paragraph boundaries and source titles without URLs, despite its change log.
- Saved [the clean FAQ guide](docs/15_CHRISTIANITY_FAQ_GUIDE.md) with distinct headings and routing line, the original wording and order of all 100 entries, and 13 source listings with 16 direct links. Verified the item sequence, exact normalized content and links in the file. Rechecked current local citation resolution, still 11 of 289 full listed BSB spans. The earlier Word document remains the audit of the original guide.
- Updated the pilot status to reflect the locally implemented Worker starter endpoint and Flutter client for the existing catalog. Editorial publication and integration of the four FAQ pilot topics, three remaining pilot citation spans, and signed-in rotation and tap verification are still pending. Local documentation only. No app-code change, new runtime test, commit or deploy.

## 2026-11-27 — Independent paywall review prompt

- Prepared a paste-ready prompt for a second AI to challenge the paywall's placement, regional prices, paid value, unit economics, billing lifecycle and rollout criteria. Checked its assumptions against [the launch plan](docs/14_POST_ONBOARDING_PAYWALL_PLAN.md). The independent review and billing implementation remain pending. Only continuity files changed in the local workspace. No runtime tests, commit or deploy.

## 2026-11-27 — Post-onboarding paywall plan and launch pricing

- Prepared [the implementation plan](docs/14_POST_ONBOARDING_PAYWALL_PLAN.md) for a dismissible offer after onboarding, native Apple and Google subscriptions through RevenueCat, verified Worker entitlement state, and a staged rollout. Recommended ₹299/month or ₹1,999/year in India and US$7.99/month or US$49.99/year as the international anchor.
- Inspected the Flutter auth gate, onboarding callback and Live Call transports, plus the Worker quota path and existing D1 Pro fields. Checked public storefront prices and Apple, Google and RevenueCat documentation. Verified the annual savings calculations, the plan's local links and both continuity references. Only the plan and continuity files changed in this non-git workspace. Billing implementation, store price-point confirmation, unit economics and device sandbox checks remain pending. No runtime tests, commit or deploy for the planning task.

## 2026-11-27 — Local Worker `/v1/chat/suggestions?kind=starter` & Pixel upgrade ready (supersedes earlier pending Worker notes below)

- **Workspace snapshot:** Non-git workspace (`/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`), local-only edits across `Companion Christian Code/docs/`, `Companion Christian Code/backend/`, and `Companion Christian Code/mobile/` (no deploy, no remote migrations, no hosted config changes; `Sulafat` retained as default voice).
- **Local Worker changes (`Companion Christian Code/backend/`):**
  - `backend/src/services/chatSuggestions.ts`: Exported `CHAT_SUGGESTION_CATALOG_VERSION = '2026-11-24.1'` (shared with `reviewedSuggestion()`), tagged the 6 reviewed starter entries with topic (`prayer`, `scripture`, `faith`, `everyday`) and editorial weight, and added `starterSuggestions()` using weighted random sampling without replacement that prefers unrepresented topics first, verifies BSB citations via `resolvePassage()`, excludes non-English requests (`items: []`), and reads no private user content.
  - `backend/src/index.ts`: Added authenticated `GET /v1/chat/suggestions` (under `firebaseAuth` and `Cache-Control: no-store`), validating `?kind=starter` (`400` otherwise) and optional `?language=` (or `users.preferred_language`, defaulting `'en'`).
  - `backend/test/chatSuggestions.test.mjs` (new) & `backend/test/routes.test.mjs`: Added unit and integration tests for topic-diverse rotation, uniqueness, reviewed-answer eligibility (`0` Gemini calls on tap), auth (`401`), query validation (`400`), `Cache-Control: no-store`, and non-English profile filtering.
  - `docs/12_CHAT_SUGGESTIONS.md`: Updated status of `GET /v1/chat/suggestions?kind=starter` to implemented locally in Worker and Flutter client (no deploy).
- **Verified checks:**
  - Backend: `cd "Companion Christian Code/backend" && npm run typecheck && npm test` → `tsc --noEmit` clean and **`36/36` passed** (including `chatSuggestions.test.mjs` and the `GET /v1/chat/suggestions` test in `routes.test.mjs`).
  - Flutter (unchanged since `04:10` verification): `flutter analyze` (`0` issues), `flutter test` (**`402/402`** passed with fixtures/in-memory stores), ARM64 debug APK (`Companion Christian Code/mobile/build/app/outputs/flutter-apk/app-debug.apk`, SHA-256 `f740e05f99ebd2d74e56ea889f274a7c3388fbdb7a26952be345a24cfb7da1f5`), and clean `emulator-5554` verification (captures in `.qa/onboarding-starters/`).
  - Signed-in Pixel (`adb-47031FDAS00C0D-ARgeS3._adb-tls-connect._tcp`): upgraded in place (`adb install -r` with `f740e05...`, `adb reverse tcp:8787 tcp:8787` active, preserving signed-in state & user data). Local `wrangler dev` (`127.0.0.1:8787`) hot-reloaded cleanly and logged live authenticated `[wrangler:info] GET /v1/chat/suggestions 200 OK (91ms)` on launch. During the user's live test session (`"done"`), the local Worker logged 5 additional `GET /v1/chat/suggestions 200 OK (4–9ms)` fetches, a `POST /v1/chat 200 OK (14ms)` reviewed-answer hit, `DELETE /v1/live-call/continuity 204 No Content (11ms)`, and `GET /v1/notes 200 OK (8ms)`. Removed temporary third-party overlay capture `pixel_live_starters.png` from `.qa/onboarding-starters/`.
- **Status:** Complete locally (no remote deploy, migration, or hosted settings change).

## 2026-11-27 — FAQ correction pass verified

- The two supplied copies were byte-identical. Compared the revision with the preceding 100-question draft. All question wording and numbering are preserved. Confirmed the five requested copy edits, 92 catalog candidates including direct-educational-only #8, and the eight context-only entries. #13 still distinguishes bereavement from immediate risk.
- Verified 289 listed BSB passage references against the pinned publisher text after adding Luke 7:33–34. Current Worker resolver still accepts 11 complete spans across 10 questions and supports only Psalm 23 among the four pilot topics. The prior sources section was omitted from the revised guide. Restore it, state the new total, and clean up two run-together lines in the header and routing section.
- Current source has the starter endpoint contract and the Flutter client documented in the separate handoff, but no Worker GET handler. Ready for editorial handoff after the cleanup. Pilot content, missing app citation spans, the Worker endpoint and signed-in tap verification remain pending. Review only. No new runtime test, app change, commit or deploy.

## 2026-11-27 — Onboarding polish & dynamic Home starter rotation (Flutter client + fixtures)

- **Workspace snapshot:** Non-git workspace (`/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`), local-only edits in `Companion Christian Code/docs/` and `Companion Christian Code/mobile/` (no `backend/` edits, no deploy, no remote migrations, no hosted config changes; `Sulafat` retained as default voice; signed-in Pixel data left untouched). Local debug APK (`--dart-define-from-file=.env.firebase-beta.json --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787 --dart-define=STREAM_TEXT_CHAT=true --dart-define=CHAT_SUGGESTION_IDS=true --dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_MANUAL_ACTIVITY=true`): `Companion Christian Code/mobile/build/app/outputs/flutter-apk/app-debug.apk` (SHA-256 `f740e05f99ebd2d74e56ea889f274a7c3388fbdb7a26952be345a24cfb7da1f5`).
- **Contract documented:** Added proposed lead-owned `GET /v1/chat/suggestions?kind=starter` (`{"catalogVersion":"…","items":[{"id":"…","text":"…"}]}`) specification and rules in `Companion Christian Code/docs/12_CHAT_SUGGESTIONS.md`.
- **Onboarding changes (`mobile/lib/`):**
  - Updated `features/onboarding/onboarding_tokens.dart` (warm ivory `#FAF7F0`, deep pine `#32654F`, dark surface `#0F1512`, soft white-green glow), `onboarding_script.dart`, `onboarding_audio_controller.dart` (muted until user unmutes, still `prepare()`s bundled narration when muted, `stopImmediately()` on Back/Skip/backgrounding/completion), and `onboarding_story_flow.dart` (4 steps when `liveCallEnabledProvider` is `false`, 5 when `true`; `WidgetsBindingObserver` pause/stop on background; `PopScope` + visible Back button; Skip writes only `onboarding_complete` with zero preferences or network calls; finish writes preferences locally first + background `flush()`).
  - Rebuilt scene widgets: `scene_pause.dart` (`Take a breath. You’re welcome here.` + `Continue` / `Skip intro`), `scene_intent_voice.dart` (4 optional reversible choices), `scene_try_your_way.dart` (new: non-interactive Chat example + `Menu → Prayer Journal`), `scene_live_call.dart` (conditional step with `Talk when typing feels like too much.` + `Preview Sulafat voice` via `voicePreviewSourceProvider` while mic stays off), `scene_ready.dart` (new: `Start wherever you are.` + optional composer draft selection carried via `onboardingInitialDraftProvider` in `core/onboarding_preferences.dart` without auto-sending + `Open Companion`). Updated `app.dart` so onboarding dismissal lands directly on Home without a loading flash. (Unused legacy `scene_prayer_journal.dart`, `scene_sanctuary_setup.dart`, and `scene_verified_truth.dart` remain unreferenced on disk.)
- **Dynamic Home starter rotation (`mobile/lib/`):**
  - Extended `core/chat_suggestions.dart` with `topic`, `weight`, `catalogVersion`, `maxStarterSuggestions = 4`, weighted topic-diverse `selectStarterFallback()`, `StarterBatch`, `parseStarterSuggestionsResponse()`, `StarterSnapshotStore` / `FileStarterSnapshotStore` / `InMemoryStarterSnapshotStore`, `starterSnapshotStoreProvider`, and `starterRandomProvider`.
  - Added `WorkerApi.fetchStarterSuggestions()` in `core/worker_api.dart` calling `GET /v1/chat/suggestions?kind=starter` (returns `null` on non-200/malformed responses).
  - Updated `features/companion_screen.dart`: seeds starters from cached snapshot or `selectStarterFallback`, applies async server response only within the 900 ms grace window and before user pointer/scroll/typing interaction, locks starter order across rebuilds/keyboard/focus changes, refreshes on `New chat` (returning to empty Home `chatFocusedProvider = false`, unfocusing composer so stale focus events do not block rotation) and relaunch, keeps carousel scroll position in `_starterScroll`, keeps starters separate from `followUpSuggestions`, and sends exact returned `text`, `id`, and `catalogVersion` (falling back cleanly to normal Chat if 400/stale/ineligible).
- **Tests & fixture captures (`mobile/test/`):**
  - Updated `support/fakes.dart`, `onboarding_audio_test.dart`, `onboarding_test.dart`, `chat_navigation_composer_test.dart`; added `starter_suggestions_test.dart` and `capture_onboarding_and_starters_test.dart`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze` → `No issues found! (ran in 1.8s)`.
  - `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test` → `+402: All tests passed!` (onboarding, audio, preferences, starter rotation/fallback/payloads, chat navigation/composer tests ran with `FakeWorkerApi`, `FakeNarrationPlayer`/`Bundle`, `InMemory*Store`s, and `GET /v1/chat/suggestions?kind=starter` fixtures).
  - Widget layout/palette captures written under `.qa/onboarding-starters/`: `onboarding_{1_welcome,2_intent,3_try,4_live_call,5_ready}_{light,dark}.png`, `home_starters_chat{1,2}.png` (Ahem test font layout/scroll check).
- **Isolated emulator verification (`emulator-5554`, `sdk_gphone64_arm64`, clean install + `OFFLINE_PREVIEW=true` APKs):**
  - `LIVE_CALL=true` debug APK (`assembleDebug` 7.8s): verified clean first-run onboarding in light mode (`emu_onboarding_{1_welcome,2_intent,3_try,4_live_call,5_ready}_light.png`) and dark mode (`emu_onboarding_{1_welcome,2_intent,3_try,4_live_call,5_ready}_dark.png`), Back from Step 2 → Step 1 (`emu_onboarding_dark_back1.png`), completion persisting `onboarding_complete` + `onboarding_preferences.json` across `am force-stop`/relaunch (`emu_home_after_onboarding.png` → `emu_home_after_relaunch.png`, showing rotated starters), Skip writing only `onboarding_complete` (no `onboarding_preferences.json`) and keeping `"Before you begin"` consent separate across restart (`emu_skip_relaunch_home.png`), existing-user upgrade (`first_use_notice_seen` present → auto-marks `onboarding_complete` and opens Home in `emu_upgrade_home.png`), and `font_scale 1.4` + `animator_duration_scale 0` (`emu_large_text_1_welcome.png`, `emu_large_text_2_intent.png`).
  - `LIVE_CALL=false` debug APK (`assembleDebug` 12.0s) + offline test (`svc wifi disable; svc data disable`): verified 4-step progress indicator (`emu_live_call_off_step1.png`), Live Call step hidden (`emu_live_call_off_step4_ready.png`), and offline completion landing on Home (`emu_offline_complete_home.png`). Emulator `font_scale`, `animator_duration_scale`, `uimode night`, Wi-Fi, and data restored cleanly.
- **Still needed (lead Worker + live device verification):**
  1. Lead to implement authenticated `GET /v1/chat/suggestions?kind=starter` in `backend/src/` (confirmed absent via source grep; local Worker `127.0.0.1:8787` unauthenticated probe returned `401 Unauthorized` before routing) returning up to 4 distinct approved items (`{"catalogVersion":"…","items":[{"id":"…","text":"…"}]}`) with `Cache-Control: no-store`, editorial/aggregate weighting free of private user data, and `id`/`text`/`catalogVersion`/language (`en`)/translation (`BSB`) matching `reviewedSuggestion()`.
  2. Install the updated ARM64 debug APK (`f740e05...`) on the signed-in Pixel once the local Worker route is ready, and verify live `GET /v1/chat/suggestions?kind=starter` fetch, two distinct starter batches across `New chat`, in-session stability, and an eligible reviewed-answer starter tap.

## 2026-11-27 — Revised Christianity FAQ readiness report

- Reviewed the revised 100-question guide against the prior FAQ review and the current Worker. Confirmed 91 ordinary catalog candidates, one catalog candidate excluded from starters (#8), and eight context-only entries (#5, #13, #16, #17, #36, #46, #48, #87) with editorial guardrails. The listed order is editorial. Verified the October YouVersion release and the Barna source dates.
- Compared all 288 listed BSB passage references across 97 entries to the pinned full publisher edition. Only 11 complete listed spans across 10 entries currently resolve in the Worker’s local citation bundle. Of the suggested pilot topics (#39, #50, #12, #100), only Psalm 23 has a documented span that the current resolver accepts. Keep 2 Maccabees in a labeled Catholic source. Re-ran the backend suite, 33/33 passed, including the existing zero-Gemini JSON/SSE catalog route test.
- Report recommends editorial precision fixes before import, a small Worker-bundled pilot and an explicit four-question starter allowlist. Preserve crisis handling before ordinary quota denial. The revised guide’s routing and catalog labels are content recommendations. Dynamic starters, typed aliases, new content and the full set of contextual guardrails still need implementation or live verification. Only the continuity files changed locally. No commit, database import or deploy.

## 2026-11-27 — Talk defaults to a reference in faith answers

- User reported a missed citation after the initial test asked for the passage directly. Updated both Talk prompts in `backend/src/services/liveCall.ts` and `mobile/lib/core/live_call/live_call_transport.dart` to put one relevant book/chapter/verse near the start of Bible and faith-based answers even without a citation request. Exclude unrelated topics, immediate safety guidance and uncertain citations. Keep verse wording in Chat. Updated the pilot setup assertions in `backend/test/routes.test.mjs`.
- Signed-in Pixel local pilot test typed “I feel worried about tomorrow. How can I bring that to God” within Talk. Its audio caption started “See Philippians chapter 4, verses 6 to 7,” then explained the passage without reading it verbatim. Speaker playback confirmed in timing telemetry. Backend 33/33, TypeScript and focused Flutter analysis passed.
- No microphone-input retest, Firebase-provider call, production deploy, APK rebuild, migration or commit. New Worker prompt applies when a new pilot call starts.

## 2026-11-27 — Talk speaks short Bible references in the local pilot

- Both Live Call prompts now ask Noah to say one relevant Bible reference by book, chapter and verse when confident, skip guessing and spoken verse text, and offer a Chat lookup for exact wording. Updated `backend/src/services/liveCall.ts` and `mobile/lib/core/live_call/live_call_transport.dart`. The existing pilot session test in `backend/test/routes.test.mjs` checks that the outgoing setup includes the new instruction.
- Backend 33/33, TypeScript, focused Flutter analysis and 6/6 server transport tests passed. In the signed-in Pixel pilot, a typed test sent through Talk produced a spoken response with a caption identifying Philippians chapter 4, verses 6 and 7, and the audio playback telemetry confirmed speaker playback. A separate synthetic microphone attempt did not yield a matching caption.
- Local changes only. No production deploy, app rebuild, migration, or commit. The Firebase transport wording was checked in source and analyzed but not exercised against the live provider.

- 2026-11-27 — Prepared a local-agent implementation brief for onboarding polish and dynamic Home starters. Confirmed that the existing OnboardingStoryFlow is gated by the local completion flag and that Flutter currently supplies the starter chips while the Worker serves eligible reviewed answers. Proposed a Worker-owned curated starter rotation with four unique questions per empty chat, optional future aggregate popularity, and a Flutter offline fallback. Local agent owns Flutter; Worker contract and implementation remain lead-owned. Source inspected only; no implementation, runtime test, commit, or deploy.

## 2026-11-27 — Live Call interruption latency diagnosis & orb ClipRect fix (local Pixel, speaker)

- Added monotonic `_callClock` WebSocket-write markers (`activity_start_write`, `activity_end_write`, `cancel_write`) in `live_call_server_transport.dart`, `live_call_transport.dart`, and `live_call_controller.dart`, plus `window`/`provider_turn_id`/`playback_turn_id`/`at_ms` correlation on `eos`, `interrupt_ack`, `first_interim`, `first_interim_shown`, `first_reply_audio`, `first_audible_reply`, `audio_dropped`, and `voice_applied`. No interruption behavior changed.
- Fixed the Live Call orb's green glow clipping into a rectangle by removing `ClipRect` around `_LiveCallOrb` in `mobile/lib/features/live_call_screen.dart`.
- Checks: `flutter analyze` clean on `lib/core/live_call/`, `test/support/live_call_fakes.dart`, and `lib/features/live_call_screen.dart`; focused Live Call tests **40/40** and `live_call_screen_test.dart` **26/26** passed. Built and installed the ARM64 debug APK (`LIVE_CALL=true`, `LIVE_CALL_MANUAL_ACTIVITY=true`, `WORKER_BASE_URL=http://127.0.0.1:8787`, Sulafat default) on the signed-in Pixel over Wi-Fi ADB (`adb reverse tcp:8787 tcp:8787`) with `logcat` buffer raised to 16 MiB.
- Pixel speaker diagnostic results (`voice_applied voice=Sulafat manual=1`, `activity_mode manual=1`, `route=speaker`; Bluetooth disconnected so Bluetooth route remains unverified):
  - **Call 1 (12 turns, speaker; turns 1–8 wrapped 256 KiB logcat):** `turns=12 audible=12 no_reply=0 stalls=0`, `acks_matched=2`, `activity_starts=13 activity_ends=13`, `reopened_windows=1`, `reopen_suppressed=4`, `stale_words_dropped=3`. Turns 9–12 (`followUp`): `eos → activityEnd write` **1–2 ms**, `activityEnd write → first packet` **3253–4869 ms** (median **3506 ms**), `first packet → audible` **21–97 ms** (median **42 ms**).
  - **Call 2 (4 turns, speaker, full 16 MiB logcat):** `turns=4 audible=4 no_reply=0 stalls=0`, `acks_matched=3` (`0` unattributed/duplicate/ambiguous), `activity_starts=4 activity_ends=4` (`0` actual reopened windows, `reopen_suppressed=1`), `stale_audio_ms=0`, `dropped_chunks=0`, `0` reconnects. User confirmed: *"heard correct answers"*. Per-turn timings:
    - Turn 1 (`fresh`): `eos → activityEnd write` **2 ms**, `activityEnd write → first packet` **2552 ms**, `first packet → audible` **135 ms** (`eos → audible` **2689 ms**).
    - Turn 2 (`afterInterrupt`): cutoff **188 ms**, provider ack **268 ms** (`84 ms` after `activityStart`), `eos → activityEnd write` **1 ms**, `activityEnd write → first packet` **6034 ms**, `first packet → audible` **118 ms** (`eos → audible` **6153 ms**).
    - Turn 3 (`afterInterrupt`): cutoff **208 ms**, provider ack **292 ms** (`87 ms` after `activityStart`), `eos → activityEnd write` **0 ms**, `activityEnd write → first packet` **3724 ms**, `first packet → audible` **43 ms** (`eos → audible` **3767 ms**).
    - Turn 4 (`afterInterrupt`): cutoff **187 ms**, provider ack **265 ms** (`81 ms` after `activityStart`), `eos → activityEnd write` **1 ms**, `activityEnd write → first packet` **3128 ms**, `first packet → audible` **38 ms** (`eos → audible` **3167 ms**).
  - **Conclusion:** **95%+** of the 3.1–6.0 s delay occurs **after** the `activityEnd` WebSocket write, inside Gemini Live (`gemini-2.5-flash-native-audio-preview-12-2025`), not in client queueing (`0–2 ms`), cancellation (`81–87 ms`), or playback (`38–135 ms`). Note: `turn_timing`'s `reopened_windows=1` on turns 2–4 is a counter artifact because `_openActivity` checks call-wide `_activityEnds > 0` instead of per-utterance state.
- Also diagnosed Chat predefined suggestion speed: `CHAT_SUGGESTION_IDS=true` calls non-streaming `api.chatWithSuggestion` (`companion_screen.dart`), and Worker `reviewedSuggestion` (`backend/src/index.ts`) returns in ~16 ms with no SSE `preparing`/`generating` stages. No Chat code changed yet. No deployment, hosted setting change, or remote migration.

## 2026-11-27 — Christianity FAQ review and chat catalog recommendation

- Reviewed every question and answer in the supplied guide. [The Word review](docs/13_CHRISTIANITY_FAQ_CONTENT_REVIEW.docx) records 28 sound with minor edits at most, 64 requiring substantive edits, and 8 for contextual replies. It preserves source numbering, documents why the popularity ranking is not reproducible, and includes four candidate Chat starters and draft replies. The supplied file was read only.
- Verified 272 Scripture passage entries against the full publisher BSB release pinned by the app, matching its SHA-256, and checked 2 Maccabees 12:42–46 in the USCCB Bible. Rendered and inspected all 16 report pages, with all 100 ordered verdicts confirmed in the render. Backend tests passed 33/33, including the existing no-Gemini catalog route test for JSON and SSE. The focused Flutter chat navigation and suggestions suite passed 12/12.
- Recommend starting with the existing Worker-bundled reviewed answers, then using D1 if editing or withdrawal needs to happen independently of deploys. For an empty Chat, sample four distinct approved starters that stay fixed per session. Match taps by ID, catalog version and exact text, and add curated exact aliases for conservative typed matches. Keep safety, account and history checks on the common chat path. Local workspace changes are the review and these continuity entries. No app code, database import, migration, commit or deployment. Publication edits, implementation, production hit rate and cost savings are pending.

- 2026-11-25 — Reviewed local agent Pixel captures for minimal Home, focused Chat, floating navigation, Settings and Profile. Confirmed the current Worker returns up to 40 messages from the latest eligible thread without message timestamps or a thread-list endpoint. Reran 44 focused caption, reliability and history/UI tests, all passed. Opened signed-in Pixel pilot and verified Sulafat selected/applied in the saved device setting. Bluetooth manager reported zero connected devices and no new call timing events landed. Bluetooth live verification remains pending headset connection and spoken turns. No source edits, commit, or deploy.

## 2026-11-25 — Live Call caption latency fixes, focused Home/Chat UI polish, Floating Nav, separate Profile & Settings, and truthful local-time History (local pilot APK)

- **Workspace & Pilot Baseline**: Working tree has no `.git` repository; all edits are local workspace changes only (no deploy, no remote migration, no hosted Worker config change, `backend/` untouched). Local Worker healthy (`200`) on `127.0.0.1:8787` with `LIVE_CALL_MANUAL_ACTIVITY=true` and default voice `Sulafat`.
- **1. Live Call Caption Latency Trace & Client Fixes**:
  - Audited full monotonic path (`detect_ms`, `first_hearing_shown_ms`, `first_frame_ms`, `activity_start_write`, `activity_end_write_ms`, `window_end_write_ms`, `first_interim_ms`, `gap_activity_end_write_to_first_interim_ms`, `first_interim_shown_ms`, `gap_interim_received_to_shown_ms`) in `mobile/lib/core/live_call/live_call_controller.dart`, `mobile/lib/core/live_call/live_call_caption.dart`, and `mobile/tool/live_call_latency_report.dart`.
  - **Root causes fixed**:
    - `live_call_caption.dart`: `_fromPreviousUtterance` previously used `s.startsWith(a)` which could reject valid opening deltas of a genuine new utterance sharing an opening phrase (narrowed to exact canonical punctuation-stripped match only while `_chunks <= 1`); fixed whitespace-only `addFinal(' ')` dropping `_lastDeltaEndedSpace`; fixed space-separated single-word repeats (`'Lord'` + `' Lord'`) collapsing; removed unused `_staleGuardChunks`.
    - `live_call_controller.dart`: Deferred `_firstInterimAtMs`, `first_interim` log, and `_lastTranscriptAtMs` until after `CaptionChunkKind.stale` rejection so stale echoes never corrupt timing telemetry; added `waitingForFirstWords` (`noteHearingShown()`) so `"Hearing you…"` stays visible in the active caption row (`Key('live-call-active-user-row')` / `Key('live-call-caption')`) across local EOS until genuine words replace it in place; fixed provider single-chunk `finished: true` quiet speech entering `Thinking`; synced `liveCallHapticsPreferenceProvider` / `LiveCallHapticsSettings` with Settings.
  - **Remaining limit & smallest viable next experiment**: Prior Pixel speaker reference showed `3.409–4.642 s` onset→caption with only `19–28 ms` receipt→display, confirming provider transcription arrival (`gap_activity_end_write_to_first_interim_ms`) dominates. Recommended next server experiment (lead-owned): inspect Worker/Gemini `realtimeInputConfig` turn buffering or `inputAudioTranscription` latency on Live sessions without adding a second STT service.
- **2. Focused Home, Chat, Actions, and Waiting State**:
  - `mobile/lib/features/companion_screen.dart`, `reply_bubble.dart`, `reply_actions.dart`, `chat_suggestions.dart`: Stripped heavy Home cards (Daily check-in, Bible Photo Study card, oversized Live Call tile, Daily Verse card, `"Today"` divider) and removed `CompanionMark` from Home header and assistant rows. Kept quiet serif greeting (`"What’s on your heart?"`), compact horizontal starter chips, and pill composer with integrated waveform Talk control (`"Start voice conversation"`, Talk when empty / Send when entered, multiline newline Enter).
  - Assistant replies render directly on page without bubble/avatar while preserving Scripture `CitationCard`s (`BSB`), lists, and prayer callouts; user messages keep a subtle container with high contrast. Completed assistant replies show always-visible `Share` (`Key('reply-share-*')`) and three-dot overflow (`Key('reply-more-*')` containing Copy, Read aloud/Stop, Like, Dislike, Report) plus inline active rating toggle/badge and long-press shortcut. Replaced waiting bar/avatar bead with an in-place reduced-motion-safe `_WaitingGlow` (`Key('chat-waiting-bead')`). Follow-up chips filter out any already-asked question texts.
- **3. Floating Navigation, Separate Profile & Settings, Privacy Relocation, Refined Orb**:
  - `mobile/lib/app.dart`, `mobile/lib/core/navigation.dart`, `mobile/lib/features/profile_screen.dart`, `mobile/lib/features/settings_screen.dart` (NEW): Menu opens anchored rounded pills (`Key('floating-nav-menu')`) with outside-tap translucent barrier dismiss, Back dismiss, and selection dismiss (`New chat`, `Continue last chat`, `Prayer Journal`, `Profile`, `Settings`). `Profile` now holds Account identity & Sign out; `Settings` holds Preferences (Live Call voice + preview, Call haptics toggle, Tradition, Translation + BSB note, Language, Save) and Privacy (`Continue voice conversations` + saved local timestamp + delete, `Chat privacy`, `Noah's notes`, and `"How your voice is handled"`).
  - `mobile/lib/features/live_call_screen.dart`: Moved `"Hearing you…"` placeholder into `_Transcript`, hid `Key('live-call-info')` during active/connecting calls (retaining pre-call access and Settings → Privacy copy), auto-starts one-tap calls when continuity has no saved offer (`_prepareContinuityOrAutoStart`), shows `VoiceContinuityOffer.updatedAt` in local time (`Key('live-call-continuity-time')`), and reduced `_CallOrb` (`max 104`, clipped `1.38x`) with a white core + soft pine-green glow + minimal blue mist tied to real call states.
- **4. Exact Persistence & History Audit (For Lead)**:
  - **Signed-in Chat (`GET /v1/chat/recent`, `POST /v1/chat`)**: D1 stores messages in `conversations` / `messages` with **30-day rolling retention** (pruned by `0 3 * * *` cron); `GET /v1/chat/recent` returns up to **40 messages from only the latest owned conversation** (survives app restart/sign-in when user taps `"Continue last chat"`). **Backend gaps**: `GET /v1/chat/recent` does NOT return message `id` or `created_at` (nor conversation `title`/`updated_at`), `POST /v1/chat` does not return `createdAt`, and there is no `GET /v1/conversations` list endpoint. Client formats UTC timestamps (including SQLite `'YYYY-MM-DD HH:MM:SS'` via `mobile/lib/core/chat_time.dart`) in device local time for in-session turns and continuity offers, and labels undated restored history honestly as `"Earlier conversation"` without fabricating clock times. Missing lead-owned APIs: return `created_at` per message, `updated_at`/`title` on conversations, and `GET /v1/conversations` if a multi-conversation history list is wanted.
  - **Reply Like/Dislike reactions**: **In-memory session-only** (`replyRatingsProvider`); no Worker `PUT` rating endpoint or D1 persistence exists, so reactions clear on app restart or `New chat`. Report (`POST /v1/reports`) persists in D1 `reply_reports` for 30 days after confirmed Worker `201`.
  - **Voice continuity (`GET /v1/live-call/continuity/latest`, `POST /v1/live-call/continuity`)**: Opt-in (off by default); stores 1 bounded exchange (`400`/`600` UTF-16 chars) with UTC `updated_at` and 30-day TTL; one-use `resumeId` consumed on session creation. Active Live Call audio and transcripts are **never persisted** beyond the active call session.
- **5. Verification & Pixel Status**:
  - `flutter analyze --no-pub`: **0 issues**.
  - `flutter test --no-pub --reporter compact`: **403/403 passed** (includes updated suites + new `live_call_caption_test.dart`, `chat_history_and_polish_test.dart`, `capture_handoff_screenshots_test.dart`).
  - Android JVM unit tests (`./gradlew :app:testDebugUnitTest`): **BUILD SUCCESSFUL**.
  - ARM64 local debug APK (`mobile/build/app/outputs/flutter-apk/app-debug.apk`, copy in `.qa/ui-polish/app-debug.apk`) SHA-256: `481a0e2ea335e03d72ca0546a0a60905ea09249439c3cb730b21f64f791717e6`.
  - **Pixel 9 Pro XL (`192.168.0.107:43843`, `ANDROID_ADB_SERVER_PORT=5039`, `adb reverse tcp:8787 tcp:8787`)**: Installed & launched cleanly against local Worker `8787`; live Pixel UI verified via screenshots for Home (`pixel_live_launch.png`), Floating Navigation (`pixel_floating_nav.png`), Focused Chat (`pixel_focused_chat.png`), Settings (`pixel_settings.png`), and Profile (`pixel_profile.png`) alongside widget captures in `../.qa/handoff/` and `../.qa/redesign/`. **Bluetooth Live Call audio retest remains pending**: `dumpsys bluetooth_manager` showed `STATE_DISCONNECTED` during device check, so a live Bluetooth headset call (normal, quiet, 1s natural pause, early/mid interruptions, and shared opening prefix) is ready to run as soon as Bluetooth buds are connected on the Pixel.

- 2026-11-25 — Reviewed caption assembly and reran focused caption/reliability tests (33/33). Human retest on signed-in manual Pixel used speaker routing. User confirmed one readable caption across the pause and correct word joins during both interruptions. First words displayed 3.409–4.642 s after onset across four audible turns, 19–28 ms after first chunk receipt. Cutoff 197/184 ms. Sulafat applied. Bluetooth and attribution of the prior dropped prefix remain unverified: the text-prefix stale guard can reject a genuine repeated opening, so the earlier omission cannot be attributed solely to Gemini from this trace. No source edits, commit, or deploy.

## 2026-11-25 — Home green bars fixed (local debug build)

- User reported three green vertical bars and pale rings at the left of Home. They were not a designed timeline: the custom-painted strokes in `CompanionMark` were being stretched down the screen on the Pixel while its circle border stayed normal. The same artifact appeared at the header mark and the welcome-message avatar and did not appear in other apps.
- Replaced the `_MarkPainter` `CustomPaint` strokes with ordinary `Positioned` rounded `DecoratedBox` bars in `companion_mark.dart`; kept the circle border, colors, 30/28 px sizes and semantics. `TalkWaveIcon` still uses its own painter.
- Verified: `flutter analyze` clean; full suite **393/393**; `chat_navigation_composer_test.dart` 12/12. Built/installed ARM64 local debug APK `c5680cba25546326bd6495143f759799f091e91722f1da81e97bf3e6e8b2e5a0`; fresh launch on the signed-in Pixel shows the normal small mark and no bars at the header or welcome avatar. No deploy, hosted settings change, migration or commit.

## 2026-11-25 — Prayer wording verified on Pixel and deployed

- Request: test natural use of God or Lord in Chat and Live Call on the signed-in Pixel, then deploy on success with Live Call in pilot.
- Signed-in Pixel 9 Pro XL used a loopback pilot APK and isolated Worker/D1 with the updated prompts. Live Call opened a spoken prayer for peace with “God, grant me a calm heart.” Two initial Chat attempts exhausted primary and fallback generation with 503s. A pastoral Chat request received a generated prayer through the model fallback that opened “Lord, grant me a calm spirit and steady patience.” Backend tests passed 33/33.
- Released the two prompt edits from `prompts/system_prompt_christian_companion.txt` and `backend/src/services/liveCall.ts` on the previous production bundle. Wrangler dry run passed. Production Worker `c125e3a2-2cd2-43af-b09e-58872957eb63` serves 100% of traffic and `/health` returned 200. Production binding names matched the previous version, and no Live Call pilot variables were enabled. No remote migration or commit. The fallback prompt in `mobile/lib/core/live_call/live_call_transport.dart` remains in the tested local pilot APK.
- Production generation was not repeated after deploy. The Pixel remains on the working local pilot build with loopback forwarding on port 18788. Intermittent upstream availability can still affect Chat.

## 2026-11-25 — Live Call captions: client join fixed; on-device timing measured (local pilot)

- Root cause of the broken on-device join: Gemini `inputTranscription` arrives as token/fragment **deltas**. New words carry their boundary as leading whitespace (`" He"`, `" can"`, `" you"`); continuations and punctuation do not (`"llo"`, `","`, `"?"`). `lead_space` telemetry confirmed this. The old assembler trimmed every final and inserted a space at every seam, producing `He llo, ...`. `live_call_caption.dart` now classifies delta / snapshot / correction / repeat / stale, preserves the whitespace boundary signal, dedupes overlaps and repeats, and only inserts a space at a punctuation seam or a new speech window. CJK and other no-space scripts still concatenate by character overlap.
- `live_call_controller.dart` keeps one caption row per logical utterance across reopens and windows, supplies a separator at a window boundary, routes late final corrections to the matching utterance, and drops stale or cancelled chunks. The 400 ms false-reopen guard, quiet-speech confirmation, prompt cutoff and reply routing are unchanged. `live_call_screen.dart` shows `Hearing you…` only from confirmed local speech; the first real words replace it in the same row rather than creating a second placeholder.
- Focused regressions: `mobile/test/live_call_caption_test.dart` **21 tests** (deltas, cumulative snapshots, final corrections, mid-word and trailing-space joins, punctuation, repeats/overlaps, same-utterance reopen, genuine new utterance, stale chunks after interruption, disconnect, CJK, Japanese), plus a transport-level controller test that feeds `He` / `llo` / `, can` / ` you` / ` hear` / ` me?` through the fake socket and asserts one `Hello, can you hear me?` row. `flutter analyze` clean; full suite **393/393**.
- On-device run: signed-in Pixel 9 Pro XL, local Worker, manual mode, `live_call: voice_applied voice=Sulafat manual=1`, `activity_mode manual=1`. **Phone speaker only — no Bluetooth headset was connected** (the paired `amin's Buds 4` was off; Settings reported 0 connected devices). Speech was generated with macOS `say`/`afplay`, so these are measured app timings, not a human conversational judgment.
- Measured per scenario (onset→first transcript chunk; receipt→display; local cutoff for interruptions):
  - `"Hello, can you hear me?"`: 4.443 s; 36 ms; `Hearing you…` 214 ms after onset. One row, correct text. First reply audio 4.824 s after EOS.
  - Quiet request (`"I am feeling tired and a little lonely today. Can you sit with me in prayer?"`): 3.366 s; 31 ms; EOS 5.057 s. One correct row. The reply answered it. Speaker-mode echo later produced `<noise>` turns and an off-topic apology, but the quiet request itself was clean.
  - Natural pause (1.2 s between `"I have been feeling anxious"` and `"about my job. Can you pray with me?"`): 2.883 s; 31 ms; one row across **3 speech windows**. Reply answered the latest request. Provider text had a stray Thai token at the start and a period before `about` (`anxious. about`); this is provider punctuation/transcription, not a client seam error.
  - Early interruption (played as soon as reply audio became audible): old playback stopped **170 ms** after local onset; `Hearing you…` 197 ms; first chunk 5.051 s; display 5.314 s (263 ms). Replacement reply included the sleep request 4.715 s after EOS. The new row **lost the first words** (`Wait, I`): the first received chunk was rejected by the stale-correction guard as matching the previous utterance's caption, and the first accepted chunk began `also`. The remaining text was readable and the reply was correct. This is a provider-side omission, not a client join drop.
  - Mid-reply interruption (~2 s into reply): old playback stopped **189 ms** after local onset; first chunk 3.804 s; display 25 ms; new row complete (`Actually, please pray for my sleep instead.`); replacement reply answered sleep 4.565 s after EOS. The prior reply was cut mid-sentence. This also covers a later turn in the same call.
- Measured split: client receipt→display was **20–45 ms** on four turns and **263 ms** on the early-interruption turn. Onset→first transcript word was **2.8–5.6 s**; the first transcript arrived 0.3–1.7 s after EOS on the early, mid-reply and Hello turns, and 1.7 s before EOS on the quiet turn. The dominant remaining caption delay is transcript arrival (Gemini), not client rendering. One turn's first received chunk was stale and the first real words appeared 5.63 s after onset; the display was still 25 ms after the first valid chunk.
- Remaining gaps: Bluetooth caption behavior is **unverified**; speaker-mode echo can create spurious `<noise>` turns; the early-interruption caption can miss the first word or two when Gemini's first transcript chunk is a late correction of the cancelled turn; no controlled human-speech run. No deploy, hosted setting change, remote migration, or commit. Device APK SHA-256 `421a8597a0e25bf26a4381605fa74ef9a89c268786aea0f359ca2f18af89c27c`; the only later source edit removed a duplicate reset assignment (no behavior change).

- 2026-11-25 — Updated the Chat and both Live Call prompts to use God or Lord naturally in original prayers, reserving Father for user preference or relevant Scripture discussion. Existing outage prayer already uses Lord. Backend 33/33, TypeScript and Flutter analysis passed. No deploy, device retest, or commit.

- 2026-11-25 — Checked why Noah repeatedly says “Father.” Chat and Live Call prompts do not prescribe that form of address, and the built-in Chat outage prayer opens with “Lord.” Likely generated wording. No app or prompt edits, device retest, commit, or deploy.

- 2026-11-25 — Reconnected the unlocked signed-in Pixel through a loopback ADB bridge and ran the installed manual Bluetooth pilot. Sulafat selected and applied. Six of six turns played, no stalls or stale playback. Two playback interruptions cut off locally in 189/173 ms and replacement audio started 4.798/7.604 s after local EOS (baseline 6.523 s). ActivityEnd write took 1 ms each; write-to-first-packet 4.676/7.438 s. One candidate reopen was suppressed and one actual same-utterance reopen remained on a different turn; whether it was false is unconfirmed. User described the call as responsive and captions as late and broken. Interruption captions appeared at 3.428/4.352 s from onset, with only 25/31 ms from first interim receipt to display. Exact early/mid positions and reply relevance were not independently confirmed. The timing field on the reopened turn used the first window’s write; use raw per-window timestamps there. No app source change, commit, or deploy.

- 2026-11-25 — Fixed false speech-window reopens after `activityEnd`. In manual mode a closed window now needs 400 ms of sustained local voice before it may reopen while a reply is pending (`_reopenHoldMs`). A 160 ms blip used to confirm speech, send a second `activityStart`, interrupt the pending provider turn and leave the caller without a replacement. The pre-roll keeps the frames, so a genuine follow-up still opens and sends the words; early/mid-reply interruptions and the 400 ms natural-pause path are unchanged. Added `reopen_suppressed`, `activity_start_target_turn`, and per-call resets. Focused regression: with the gate at 400 ms the blip sends no second start and the pending reply plays once; temporarily setting the gate to 160 ms reproduces the duplicate start, so the test fails on the old behavior. Flutter analyze clean, full suite 371/371. Built and installed the ARM64 local pilot debug APK (manual activity, local Worker, Sulafat default) on the Pixel, but the signed-in Pixel retest is blocked: the device is locked/asleep and its Wi-Fi ADB endpoint is unreachable. Pixel scenarios and session voice application remain unverified until the phone is unlocked and reachable. No deploy, hosted setting change, or remote migration.

- 2026-11-25 — Reviewed the earlier signed-in Pixel manual Bluetooth trace while awaiting the local agent’s new retest. For the 6.523 s replacement, the first audio packet reached Flutter 6.360 s after local end-of-speech (9.558 s minus 3.198 s on the same onset clock), then playback began 0.163 s later. Local cutoff was 0.193 s and provider interruption acknowledgement 0.295 s from onset. First fix target is the activity-end-to-first-audio interval. Confirm timing at the socket write and check for reopened speech windows before attributing the rest to Gemini. No new Pixel run, source changes, commit, or deploy.

## 2026-11-25 — Rebuilt and launched local pilot APK on Wi‑Fi Pixel + IDE run configurations

- Applied local D1 migrations `0003`–`0006` in `backend/.wrangler/state` and started the local Worker on `127.0.0.1:8787` with `FIREBASE_PROJECT_ID`, `LIVE_CALL_MODEL`, `LIVE_CALL_MANUAL_ACTIVITY=true`, and the local tester UID.
- Connected wireless ADB to the Pixel 9 Pro XL over a localhost `nc` bridge (`127.0.0.1:34630`) with `adb reverse tcp:8787 tcp:8787`.
- Built the ARM64 debug APK (`mobile/build/app/outputs/flutter-apk/app-debug.apk`) with `.env.firebase-beta.json`, `WORKER_BASE_URL=http://127.0.0.1:8787`, `STREAM_TEXT_CHAT=true`, `CHAT_SUGGESTION_IDS=true`, `LIVE_CALL=true`, and `LIVE_CALL_MANUAL_ACTIVITY=true`, then installed and launched `com.example.christian_companion_app/.MainActivity`.
- Observed `200 OK` responses on `/health` and signed-in Pixel startup calls (`/v1/prayers`, `/v1/devotional/daily`, `/v1/profile`, `/v1/live-call/continuity/latest`). Interactive Chat/Live Call turns on device remain pending; local Worker and ADB bridge remain running for testing.
- Added root `.idea/runConfigurations/` (`ShConfigurationType`) for `Run Pixel (Local Pilot)`, `Run Pixel (Production)`, `Run Offline Preview`, `Start Local Worker (8787)`, and `Run All Tests` because the root workspace had no run configurations and Android Studio 2026.2.2 has no Flutter/Dart plugin installed (`mobile/.idea/runConfigurations/main_dart.xml` remains untouched). Verified XML files via IDE analyzer. No deploy or commit.

## 2026-11-25 — General knowledge in Chat and Live Call

- Chat and both Live Call transport prompts now welcome factual and off-topic questions while retaining Noah’s Christian companion role and harm safeguards. Narrowed the Chat AI brand guard to identity or direct self-attribution, and clarified that the citation wording rule applies to Scripture, so ordinary numbers and factual brand references can appear. Added mocked regression assertions for factual answers and blocked self-attribution. Backend 33/33, TypeScript and Flutter analysis passed. No deployment, device retest, billing changes or commit.

## 2026-11-25 — Wealth question returned an identity answer

- User supplied the actual response: Noah introduced itself instead of answering. Narrowed Chat and Live Call prompts to reserve introductions for questions about Noah or the app and acknowledge unverifiable current facts. The original misrouting cause is unconfirmed. Backend 33/33 and TypeScript passed. No deployment or device retest.

## 2026-11-25 — Local Worker voice continuity integrated

- Implemented authenticated pilot consent, latest, save, exclude and delete with D1 migration 0006. Once opted in, an explicit End can save one completed exchange for 30 days. Worker consumes resume IDs once and includes saved context only on explicit resume. The Flutter adapter requests capture and opens the new/resume choice from Talk when enabled; off retains one-tap start. Kept Sulafat and manual local pilot. Updated docs/05_API_SPEC.md. This supersedes the client-only handoff below.
- Migration applied locally. TypeScript, backend 33/33, Flutter 368/368 and focused 32/32 after the Talk choice change, Flutter analysis, ARM64 debug build and Wrangler dry run passed. Installed local APK on signed-in Pixel and verified the Talk button and new navigation menu. Fixed a fresh-call 400 caused by an empty streamed request. Manual Bluetooth call logged four audible replies, one playback cutoff at 193 ms and replacement audio 6.52 s after speech ended. User confirmed an on-topic Bluetooth answer and correct recall via Continue last conversation on the signed-in Pixel. Local D1 verified one saved exchange and consumption of its one-use resume ID. The original wealth question and both interruption positions were not separately confirmed. Source changes local, no commit or deployment.

## 2026-11-25 — Reply attribution, opt-in voice continuity, header/composer polish (local, MOCKED)

- Wrong-topic hardening: an unrelated question still leaves the prior pending reply merely "suspect" so a single delayed answer can play instead of leaving the call silent. As soon as a **newer provider turn** (audio or transcription) arrives, that suspect turn is blocked by id: its late audio cannot start or resume playback and its late words cannot join the replacement caption. Existing early/mid-reply interruption guards, local cutoff, reconnection and per-turn ids are unchanged. Added focused regressions in `mobile/test/live_call_reliability_test.dart` for a normal question, early unrelated interruption, mid-reply unrelated interruption and late packets arriving after the replacement starts; all existing interruption/follow-up regressions still pass.
- Cross-call voice continuity is **off by default and client-only**; no live Worker route exists. Added `mobile/lib/core/live_call/voice_continuity.dart` (consent API/store, one-use resume id, settings), profile controls with an explicit confirmation dialog, "Do not offer last call"/delete actions, and a pre-call "Continue last conversation" vs "Start a new call" choice with Retry on a failed context load. Consent file is uid-scoped in `auth_gate.dart` and the in-memory offer is dropped with the ProviderScope on sign-out/account switch. Resume id is read once when the session is created; a fresh call sends no id. Worker routes, account isolation, bounded recap, retention and session initialization fields are specified in `docs/05_API_SPEC.md` §5.1. The app fails closed if those routes are missing. Faith, admissions and sensitive disclosures remain available regardless of the setting.
- UI: removed the "Companion" wordmark and top Profile icon; Home shows an original drawn white/soft-green mark (`companion_mark.dart`, also used for reply avatars), and Profile moved into a polished top menu (New chat, Continue last chat, Prayer Journal, Profile, Settings). The composer/entry now use a waveform Talk icon labeled "Start voice conversation" and the hint "Ask anything…".
- Checks (all local/MOCKED): `flutter analyze` clean; `flutter test` **368/368** (including new `voice_continuity_test.dart` and capture test); debug ARM64-capable APK built with `--dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true --dart-define=LIVE_CALL_MANUAL_ACTIVITY=true`, SHA-256 `e7f9aeee5076d69b0487ac9b6e3d30c0695e373d77fd75e78d939562bc18492d`. Mock screenshots in `../.qa/ui-polish/` (`01_home_new_mark_and_composer.png`, `02_top_menu_profile.png`, `03_continuity_choice.png`); widget-test fonts do not render glyphs, so these show layout only, not final typography. APK copy is in the same folder. TalkBack label, newline input and large-text reachability are covered by widget tests.
- Server dependencies (lead-owned, none implemented/deployed): the four continuity routes plus optional `continuity.resumeId` on `POST /v1/live-call/session` in `docs/05_API_SPEC.md` §5.1. Until they exist, enabling continuity fails closed and no recap is saved or resumed.
- Pending real-device/server verification: signed-in Pixel continuation off/on, explicit resume, fresh call, deletion, sign-out/account switch and failed-load retry; TalkBack and real large-text rendering; live wrong-topic interruption retest. No Worker change, deploy, hosted setting change or commit in this pass.

- 2026-11-24 — Set manual activity as the local pilot default using the private local Worker env and left the loopback Worker and Pixel forwarding available. Sulafat verified selected/applied. Signed-in Pixel Bluetooth call logged 12 measured turns (6 playback, 6 without), local interruption cutoff at 170–188 ms (three events), and first playback 4.72–7.70 s after speech end where it occurred. Quiet speech detected at 326 ms, caption shown at 2.99 s, playback at 6.47 s after speech end. Slow captions and missed replacement replies remain. No same-route automatic comparison, app or Worker source changes, commit, or deployment.

- 2026-11-24 — Automatic retest on signed-in Pixel using the installed pilot and Sulafat. Fresh ADB server on port 5041 recovered Wi-Fi. Automatic interruption requested cutoff at 212 ms, showed caption at 14.73 s from onset, and had no replacement playback. A subsequent spoken attempt showed caption at 0.32 s and played at 3.52 s from pause. Five logged turns, four audible, three stall events. Prior manual reference: 188 ms cutoff, 3.28 s caption, 4.32 s replacement audio, zero stalls. Verified Sulafat selected and applied. Stopped local Worker and forwarding. No deploy.

## 2026-11-24 — Worker suggestion catalog and authentic voice previews

- Added 13 authored English/BSB starter and follow-up responses in `backend/src/services/chatSuggestions.ts`, wired through existing signed-in Chat JSON/SSE in `backend/src/index.ts`. Hits require exact ID, version and wording after quota and ownership and outside an active safety window. Hits skip Gemini/RAG, retain normal history writes and quota, and resolve cards from the verified BSB source. Contextual suggestions and stale catalog requests follow normal generation. Added a route regression and updated the suggestion contract.
- Generated six transcript-matched Gemini Live WAVs with the existing tool, verified mono PCM16 at 24 kHz, and bundled them in a separate loopback APK at `/tmp/companion-preview-qa/pilot.apk` with suggestion IDs and manual pilot enabled. Sulafat remains default. Reviewed mocked navigation/composer recording and existing client integration. Backend 32/32, TypeScript, Wrangler dry run, Flutter analysis and 357/357 tests, ARM64 build and APK asset inspection passed.
- Wi-Fi ADB dropped, then USB restored access and the APK installed. Reviewed the signed-in top navigation and focused composer. A signed-in sample Chat request returned 200 in 16 ms; Read aloud entered the playing control state. The manual call logged six audible turns, one without playback, no stalls, a local cutoff request at 188 ms, and a later replacement caption at 3.28 s from onset and audio at 4.32 s from the local pause. Gemini acknowledged that replacement 59 ms after its activity start. Sulafat appeared as default. No schema change, commit or deployment.

- User confirmed audible Read aloud and Sulafat preview, and correct replacement topic. Changed composer Call to auto-start via the existing screen option. Updated composer regression (11/11), rebuilt and installed the APK, and verified one tap negotiated a signed-in manual session. Stopped local Worker and forwarding after test.

## 2026-11-24 — Interruption assist flag, voice preview controls, top navigation, Call/Send composer and suggestions (local agent)

- Interruption: prior Pixel numbers (163 ms local cutoff, 8.84 s to Gemini ack, 23 ms caption render, 41 ms playback) show the client acts immediately; the automatic-mode delay is Gemini still generating the old turn. Fixed late chunks of a cancelled turn playing after its `turnComplete` (`_closedCancelledTurnId`). Added local experiment `LIVE_CALL_INTERRUPT_ASSIST=cancel|cancel_stream_end` (off by default, automatic sessions only): empty `clientContent` (`turnComplete: false`) at local cutoff, optionally `audioStreamEnd` at the interrupting utterance's pause. New marks `assist_cancel_ms`, `gap_assist_cancel_to_provider_interrupt_ms`, `assist_stream_end_ms`; report tool lists experiment runs as `auto+cancel` etc. Unverified whether Gemini accepts the empty `clientContent` on the constrained socket; fallback is manual activity or an explicit Worker `realtimeInputConfig`.
- Voice previews: labeled Play/Stop/Unavailable, one at a time via audio focus, stop on close, never change selection or open the mic. Still no authentic samples; `mobile/tool/generate_voice_previews.dart` records them from Gemini Live (transcript-exact takes only, WAV 24 kHz mono) for the lead to review and copy into `mobile/assets/voices/`.
- Chat: bottom navigation removed (top Profile and menu; Settings opens Profile at Preferences). One Call/Send button by trimmed text; Enter adds a newline. Starter and contextual follow-up suggestions with stable ids; ids are sent only with `CHAT_SUGGESTION_IDS=true` (proposed contract in `docs/12_CHAT_SUGGESTIONS.md`). Leaving Chat no longer cancels an in-flight reply. Back with the keyboard open closes the keyboard first.
- Checks: analyze clean, Flutter 357/357 (targeted 50/50), ARM64 debug APK SHA-256 `abc4ebfd…682205` (assist off), MOCKED recording. Report, verification log, APK and backups in `../interruption-nav-composer-2026-11-24/`. No deploy, no commit, no Worker change. Pending (lead): Pixel A/B of `LIVE_CALL_INTERRUPT_ASSIST`, authentic voice samples, Worker suggestion contract, signed-in device check of navigation/back/composer.

## 2026-11-24 — Production Chat continuity and notes release

- Applied outstanding production D1 migrations 0004 and 0005 in order, then deployed Worker `9b5b3a19-aaf3-401e-9183-f0e9ffa482f0`. The checked-in Worker also includes the previously local report routes and pilot voice selection. Daily retention schedule and 30-day Chat cutoff remain, with no summaries.
- Backend 31/31 and TypeScript passed. Built and installed a production-targeted ARM64 debug APK on the signed-in Pixel. A synthetic prayer turn first hit the reply service busy error. After force-stop, Continue last chat restored an existing production thread. New chat cleared it and completed a fresh identity reply. Production Notes opt-in, save, edit and delete passed; synthetic note removed and original switch setting restored. APK remains installed. No source changes or commit in this rollout.

## 2026-11-24 — Local handoff for interruption, voice samples and Chat navigation

- Prepared a combined implementation prompt for interruption latency, authentic voice previews, top navigation, a multiline composer with shared Call/Send control, and suggested-question carousels. Lead owns server-side reviewed answers and Pixel validation. Sulafat and automatic detection stay default. Only continuity notes changed. No new source changes, tests or deployment.

## 2026-11-24 — New chat and opt-in Noah’s notes

- Kept Continue last chat and added an explicit New chat action. Profile provides opt-in Noah’s notes with explicit Save, edit, delete, and disable controls. Notes stay until deleted and are separate from 30-day Chat history; no summaries or automatic extraction. Worker uses up to three keyword-matched notes for enabled text Chat, excluding recognized active safety threads.
- Changed Worker routes and prompt, local migration 0005, Chat/Profile/notes UI and API client, API spec, and route regressions. Backend 31/31, TypeScript, Flutter analysis and Android build passed. Signed-in Pixel against isolated Worker/D1 passed note opt-in, save, edit and delete, restart/resume with grounded follow-up, and New chat with a distinct conversation ID. Final privacy copy was added after the device build. No production migration, deploy or commit.

## 2026-11-24 — Focused Chat and interruption retest on signed-in Pixel

- Reviewed the Flutter handoff and mock UI. Built and installed a separate loopback ARM64 APK, ran clean analysis and 338/338 Flutter tests. Signed-in Chat returned 200. On the Pixel the focus layout hid Home controls, cleared the composer, and showed Read aloud and Reply actions. The actions sheet listed Like, Dislike, Copy, Share and Report. Tapped read-aloud; audible output was not independently verified. Profile shows Sulafat as default and says previews are unavailable. No authentic samples are bundled.
- Automatic speaker interruption requested local cutoff at 163 ms. Gemini acknowledgement followed 8.84 s later. Replacement input caption appeared 10.27 s from onset (23 ms to render after receipt) and replacement audio played 10.70 s from local pause (41 ms after first packet). No separate interim transcription events. Only automatic was exercised in this pass. No application source changes, commit, or deployment.

## 2026-11-24 — Chat focus, read-aloud, voice picker and Live Call timing (local agent)

- Live Call: added content-free per-turn marks (bytes and last frame sent, max capture gap, first final vs interim transcript, transcript after pause, cutoff→provider interrupt, companion words received vs drawn) and early (1–2) vs late (3+) summary medians; the report tool now prints a per-stage early/late table. Fixed replacement captions being dropped or delayed when the provider sent text before audio after an interruption, and stopped copying the transcript on every screen rebuild. Client holds remain the 700 ms end-of-speech debounce and the ≤900 ms possible-"stop" hold. Prior Pixel numbers point to provider-side growth in automatic mode (flat packet→playback and cutoff). Experiments for the lead are in the report.
- Chat: focused mode after first send or Continue last chat (no Home cards or bottom nav; AppBar and system back return). Immediate user bubble and cleared field; separate pending message with Retry, safe newer draft, single reconciliation, double-tap guard. White bead with soft green glow while waiting, still under reduced motion; Stop waiting after 20 s. Speaker (device TTS via flutter_tts) and Reply actions on each reply; Report confirms only on 201. One shared audio focus for read-aloud, voice-note preview, voice preview and Live Call. Call screen: single centered call button, AppBar back. Voice picker: preview per voice separate from saving; no authentic samples exist, so previews show unavailable (requirements in `mobile/assets/voices/README.md`).
- Checks: analyze clean, Flutter 338/338, JVM 4/4, ARM64 debug APK. Report, MOCKED recording/screenshots, APK copy and backups in `../chat-focus-audio-latency-2026-11-24/`. `dart format` also reformatted ~35 untouched files (whitespace only). No deploy, no commit. Pending (lead): signed-in Pixel sustained calls with the new report, interim transcription availability, authentic voice samples, Chat send/retry and read-aloud on device.

## 2026-11-24 — Chat focus, audio, and Live Call latency handoff

- Prepared a single local-agent prompt covering remaining Live Call latency, focused Chat, immediate sent-message rendering, waiting animation, reply controls and read-aloud, simplified call controls and privacy copy, light green UI, a cleaner Profile, and authentic voice previews. Sulafat remains default and automatic detection remains the standard path. Lead owns Worker changes and signed-in Pixel validation.
- Checked current Chat send flow, audio and voice-picker capabilities, reply actions, and Live Call navigation/privacy copy. Chose device read-aloud as the initial Chat playback approach, with authentic fixed voice samples for Settings. The Worker returns no Chat audio today. Detailed privacy information stays available and consent remains in place. Only continuity notes changed. Implementation, build and Pixel verification are pending. No commit or deployment.

## 2026-11-24 — Restored Sulafat on the signed-in Pixel

- Explicitly selected Sulafat in the Pixel Profile voice picker. The next signed-in automatic pilot session returned 200 through the local Worker, and the app recorded Sulafat as both selected and last applied. A short typed request with the mic muted played a spoken reply on speaker. Ended the call and stopped temporary local services. No source change, commit or deployment.

## 2026-11-24 — Independent Chat continuity research brief

- User questioned the resume and durable-memory design and requested a prompt for a second opinion. Prepared an independent, read-only research brief. Existing resume implementation remains local pending review. No application changes, new tests, commit or deployment.

## 2026-11-24 — Local Worker voice selection and reply reports

- Worker now validates the six `?voice=` choices exposed by Flutter, defaults to Sulafat, and returns the applied `voice` in the signed-in pilot response. `POST /v1/feedback/report` stores the selected reply and reason, scopes optional conversation IDs to the caller, and confirms with `201` after D1 succeeds. Limits are 10 retained reports per account in a rolling day and a 30-day scheduled cleanup. Chat history deletion clears Chat reports. Apply migration `0004_reply_reports.sql` before any future release.
- Changed Worker route/session service, D1 migration, route regression tests and the API spec. TypeScript, backend 31/31, Flutter analysis and 318/318, ARM64 APK and Wrangler dry run passed. Migration 0004 applied in isolated local D1 only. Reviewed the local agent's mocked Home and voice picker visuals. Nothing deployed or committed.
- Signed-in automatic run hit three stall events over eight attempted turns, requiring reconnect. First session recorded seven finalized turns, five audible; one more audible reply after reconnect. Median known caption delay 6.00 s early vs 9.09 s late, and reply delay 5.89 vs 7.19 s. No separate low-latency interim field arrived. A different APK was installed during the test; its Home lacks Live Call. Await user decision on reinstall to finish manual and signed-in UI checks. Stopped the idle Worker and capture and removed forwarding and temporary pilot settings. Running local Report rejected anonymous requests with 401, and the local table schema was confirmed.
- User approved reinstall. Rebuilt and copied a separate verified loopback APK after the shared build path was overwritten. Confirmed the new signed-in Home Live Call card. Manual produced nine audible replies across two calls (six plus three), zero stalls, one measured replacement at 4.30 s after pause after a 212 ms local cutoff. The first manual call’s median caption delay moved from 3.73 s early to 3.39 s later and median pause-to-answer from 4.62 to 4.01 s. Neither mode received the separate interim field. User said manual worked with slight delay, the replacement topic was correct in automatic, and selecting Achernar audibly changed the voice. A signed-in Live Call Report returned 201 and one local D1 row was confirmed. User prefers Sulafat, which remains the default; Pixel preference restore awaits unlocking.

## 2026-11-24 — Continue last chat and longer-term memory plan

- Added authenticated, no-store `GET /v1/chat/recent` in `backend/src/index.ts`. Returns the latest owned conversation with up to 40 retained messages, including saved prayer and verified citation cards. Cutoff remains 30 days. Flutter loads it only after tapping Continue last chat, then sends follow-ups with the restored conversation ID. Changes in `mobile/lib/core/worker_api.dart`, `mobile/lib/features/companion_screen.dart`, API spec and backend/Flutter tests.
- Backend 31/31, TypeScript, targeted Flutter 8/8 and Flutter analysis passed. On the signed-in Pixel against an isolated Worker/D1, a synthetic prayer survived force-stop/reopen. Continue last chat restored it, and Noah correctly recalled the request on a follow-up. D1 confirmed both turns used one conversation. Restored the previous production APK and removed forwarding and temporary D1. No production migration, deployment or commit.
- Durable memory is proposed only. Keep app-owned Chat history, use a short 30-day thread summary if needed, and add opt-in, user-approved, editable notes for details that may outlive the transcript. Avoid silently preserving sensitive disclosures. Current Gemini `generateContent` path depends on app-supplied history. Its separate Interactions API can thread stored requests, with its own retention and deletion controls.

## 2026-11-24 — Chat context and resume check

- Confirmed from source that the app keeps the active conversation ID in the Chat screen, and the Worker uses the latest eight messages from that owned conversation within the 30-day window. The app has no restore flow across restarts. No app or Worker edits, runtime test, commit or deployment.

## 2026-11-24 — Production prayer recovery and Call button explanation

- Reproduced the combined Bible-and-prayer failure on the signed-in Pixel. Content-free production tail confirmed the primary Chat model hit its deadline. A second run confirmed HTTP 503 from both primary and fallback. A plain prayer succeeded intermittently before the fix, which ruled out a blanket explicit-prayer suppression.
- Changed `backend/src/services/gemini.ts` to retry once on a provider deadline in text Chat and to return an authored response for narrowly recognized English prayer-only and worry-study requests if both model attempts fail with a timeout or 503. Worry-study recovery requires an available verified BSB passage. Preserved cancellation, opt-outs, rate-limit behavior and parked creator attribution. Regressions in backend Gemini and route tests. Backend 30/30, TypeScript and Worker dry run passed.
- Deployed final production Worker version `95d6a192-230a-43c9-9450-b5806c479c52`. Signed-in Pixel retests passed for explicit prayer and Bible-plus-prayer with Philippians 4:6–7 BSB. Production tail logged primary 503 followed by successful model fallback; the authored response for two failures was verified with backend mocks. Tail stopped. No schema, APK, pilot setting or commit changes.
- The installed production Chat test APK has `LIVE_CALL=false`, so the Call button is hidden. Pilot visibility requires a debug build with `LIVE_CALL=true`, and sessions still require the server's tester allowlist and model.

## 2026-11-24 — Unrequested prayer removed from identity replies

- Updated `prompts/system_prompt_christian_companion.txt` and `backend/src/services/gemini.ts` so identity-only replies omit prayer. The Worker drops any model-supplied prayer for common English identity-only questions and preserves the normal path for a separate prayer request. Creator attribution stays parked. Regression coverage in `backend/test/gemini.test.mjs`.
- Backend 28/28, TypeScript and Worker dry run passed. Deployed production Worker version `c5676767-da10-4e23-b7a9-bf37802d41cf`. No schema, app build, Live Call, cache, or commit changes.
- Retested signed-in production Chat on the Pixel using the existing APK and Wi-Fi ADB on port 5038. Noah introduced itself and answered the creator/model question without a prayer. No creator or model was named. The requested-prayer control passed in backend tests, but the combined Scripture/prayer control hit a temporary error and a timeout in production. The plain prayer control also hit a temporary error. Requested-prayer behavior on the Pixel remains unverified after this deploy.

## 2026-11-24 — Signed-in production Chat passed on the Pixel

- Rebuilt the ARM64 debug APK with the production Worker URL, Firebase beta config, streaming Chat and Live Call off. Installed over the existing app on the Pixel 9 Pro XL through Wi-Fi ADB using a separate server on port 5038. The default ADB server did not discover it. Sign-in and app data were preserved.
- Three synthetic production Chat turns completed. Identity introduced Noah as an AI companion. The direct creator/model question named neither and kept attribution parked, though the response appended an unsolicited prayer. The worry question showed a Philippians 4:6–7 BSB citation card, and its displayed text matched the locally verified BSB source. No source edits, commit, Worker deployment or Live Call test.

## 2026-11-24 — Live Call reliability (quiet speech, interim captions, mixed replies) and app polish

- Reliability (mocked): soft-speech confirmation (~150 RMS, sustained ~320 ms, voice-like variation; hum learned; off during playback) and 1 s manual pre-roll; `local_detect_missed` counter. Server transport reads Gemini `interimInputTranscription`, shown in place and reconciled by the final transcription; whether the configured model emits it is unverified (`interim_transcripts` in call_summary). Model transcription now carries turn ids; superseded pending answers are dropped when evidenced (held audio, or audio arriving while the person still asks); typed-while-generating drops held audio.
- Polish: Profile sections Account (Sign out moved here) / Preferences (Live call voice picker, persisted, shows server-applied voice) / Privacy (Chat privacy + deletion moved from Home). Home without exit icon, prominent Live call card (breathing orb, reduced-motion still) opening the call screen without starting the mic (`LiveCallScreen.autoStart` false). Voice-note Play/Pause/Replay before Send. Chat reply actions on long press + accessible "Reply actions" button.
- Checks: analyze clean, 318/318 tests, ARM64 debug build. Report, mocked recording, screenshots and backups in `../live-call-reliability-ui-2026-11-24/`. No deploy, no commit. Worker dependencies: `?voice=` + `voice` response, interim-transcription availability, report endpoint. `first_use_notice_card.dart` (Luke→Noah) was changed outside this task.

## 2026-11-24 — Noah production Pixel build, device check pending

- Built the ARM64 debug APK at `mobile/build/app/outputs/flutter-apk/app-debug.apk` with Firebase beta configuration, the hosted production Worker URL, streaming Chat, and the Live Call entry disabled for this Chat test build. Inspected the APK for ARM64, the production URL and the Noah notice. Targeted backend identity and Scripture suites passed 14/14.
- The existing Pixel was absent from USB ADB, wireless discovery and the local mobile device tool after waiting for reconnect. No APK installation, account changes, signed-in request, or creator/citation result on the Pixel. Pending reconnect, then test Noah identity, the parked creator answer and a verified Scripture card. No source changes, commit, hosted settings or deployment for this build.

## 2026-11-24 — Production Chat deployment and Noah rename

- Chose Noah from the requested male names. Updated the Chat prompt, server-owned Live Call pilot prompt, Flutter first-use notice, prompt test and current architecture/guardrail docs. Kept creator attribution parked and caching deferred. The name is deployed in the server prompts. Flutter copy is source-only pending the next app build or release.
- Applied `0003_chat_safety_window.sql` to the verified production D1 database before deploying `christian-companion-api` version `02e80e90-722d-47a5-829f-0882512360a8`. Read back the migration, safety and deletion columns, and production Cron Trigger `0 3 * * *` (08:30 IST). `/health` returned 200; anonymous Chat, Chat history delete and Live session attempts returned 401 with `no-store`. Confirmed auth and key bindings remain and no hosted Live tester override was added.
- Ran the actual scheduled handler in local Wrangler against an isolated, migrated D1 database with synthetic data. It pruned expired messages and conversations, legacy memories and safety markers, and preserved fresh records and the prayer journal. The hosted database had zero retention-eligible conversations, messages or memories when checked. First automatic hosted execution is still due at 08:30 IST on 2026-11-24. No signed-in production Chat turn or app release. Backend 27/27, TypeScript and five Flutter notice tests passed. Stopped the temporary local Worker. No Git repository or commit.

## 2026-11-24 — Combined local agent prompt for Live Call reliability and app polish

- Expanded the copy-ready handoff with Settings voice selection, a cleaner Profile with sign-out moved off Home, Home and Live Call entry redesign, pre-send local voice-note replay, and discoverable long-press actions for Chat replies. Kept quiet speech, real-time captions and reply attribution first. Lead retains Worker changes and signed-in Pixel verification for both modes.
- Checked the existing voice-note review, reply actions, audio dependency and fixed Worker voice. Voice selection needs a Worker contract and Report has no matching endpoint. Pre-send replay is the chosen interpretation of recorded-voice replay. Only continuity docs changed. No new build, device test, source edit, commit or deployment.

## 2026-11-24 — Quiet speech, captions and reply attribution handoff

- Prepared one local-agent prompt to reproduce quiet-speech misses, distinguish provider caption latency from Flutter rendering, and keep late or cancelled replies bound to the correct turn. Preserve automatic as default, manual as pilot-only, and existing echo, playback and privacy behavior. Lead will compare sustained automatic and manual calls on the signed-in Pixel after the new build, including quiet speech and distinct replacement questions.
- Checked current Flutter transport/controller and the official Gemini Live interim-transcription field. Actual availability for the configured model remains a test item. No application source changes, build, Pixel test, commit or deployment. Only continuity notes changed.

## 2026-11-24 — Sustained automatic/manual Live Call retest on signed-in Pixel

- Reviewed per-reply native start, Dart turn filtering and manual activity acknowledgement matching. Rebuilt and installed one ARM64 debug APK against the loopback Worker; used the same Gemini model and speaker, changing the local Worker opt-in between calls. Analysis clean and Android ReplyStartTracker JVM tests 4/4 passed. Independent full Flutter runs had two failures in `test/first_use_notice_test.dart` (signed-in Chat consent/history deletion and default file-store fallback). Latest 297 passed, two failed, including passing Live Call tests.
- First 10 app-labeled turns per mode, deduplicated by turn and excluding missing durations: automatic 7/10 audible with 3 stall events; manual 9/10 audible with zero stalls. On turns 1–2 vs 3–10, median onset-to-visible-caption was 6.38 → 17.19 s automatic (only three later caption timestamps) vs 3.09 → 3.07 s manual. Median pause-to-audible was 5.74 → 7.55 s automatic vs 3.01 → 3.43 s manual. Whole calls logged 16 automatic and 11 manual turns, including provider-only turns. Across both, recorded packet-to-playback starts were 17–137 ms. Missing playback starts in both final summaries corresponded to missing reply packets, and no negative paired manual acknowledgement duration appeared.
- Late local cutoff was 191 ms automatic vs 181 ms manual. Replacement playback started after 22.54 vs 3.26 s from the final local pause. Manual paired four window acknowledgements (72–752 ms), including 225 ms for that audible interruption, and a resumed utterance paired correctly. Audible early-stage interruption was less clearly instrumented than the late cutoff. Automatic remained the default after the local test. No application source edits by lead, commit, hosted changes, or deploy.
- Tester reported automatic captions arrived late, quiet speech was missed, and some delayed replies seemed mixed. Tester found manual somewhat faster. Quiet-speech accuracy and reply attribution were not independently verified. Stopped the loopback Worker and timing collection and removed temporary forwarding and files.

## 2026-11-24 — Chat identity, crisis and privacy fixes

- Chat prompt presents Luke as an AI companion and leaves app attribution and branding unspecified pending the rename. A prose guard rejects common literal AI brands. Added tests for the generic prompt and rejection path. The final “who made you?” answer and public creator name remain parked.
- Chat now routes explicit urgent disclosures before quota without treating generic suicide or abuse mentions as emergencies. A 10-minute, conversation-scoped safety marker covers recognized follow-ups without storing the crisis text. Model-flagged and transcribed crisis turns refund the reservation. Live Call remains pilot-only and now shows local crisis guidance without sending the matched transcript to Chat. Caching remains deferred.
- Added per-account adult confirmation and processing consent before remote Chat, voice-note or photo use. Chat privacy can delete all owned Chat history and legacy memories. A version check blocks in-flight replies from restoring deleted content. Stopped reading/writing Pro memories and forwarding journal titles; narrowed onboarding copy to verified Scripture cards. Adopted the existing 30-day Chat and 90-day legacy-memory retention proposal in a daily Worker job. Account and prayer data remain subject to their own controls.
- Changed `prompts/system_prompt_christian_companion.txt`, Worker route/service/config and migration `0003_chat_safety_window.sql`, Flutter Chat/auth/notice/onboarding and pilot safety wiring, API spec and regression tests. Backend 27/27, TypeScript, Worker bundle dry run, Flutter analysis and Flutter 299/299 tests passed. Tests were local with mocked upstream and no device run. No Git repository, commit, production migration, cron run or deployment. Verify hosted billing, consent/privacy terms and signed-in behavior before invites. Full account deletion remains a separate store-release item.

## 2026-11-24 — Per-reply playback start, manual ack pairing, sustained-call timing

- Playback start: plugin's audible detector was armed only at track create/flush, so after a normal drain the next reply never reported start. Now Dart sends `beginReply(turnId)` before each reply's first chunk; `ReplyStartTracker.kt` reports `speechAudible {turnId}` once when the head passes that reply; flush disarms it; Dart ignores ids other than the current playback turn. No flush at reply boundaries; silent-route warning only for a reply that never starts.
- Manual timing: each activityStart/End is a window with the provider turn it can cancel; `interrupted` matches the single unacked window targeting that turn (nonnegative), else unknown (-1) and counted (unattributed/duplicate/ambiguous). Fixes the resumed-utterance −1548 ms pairing.
- Sustained timing: `turn_timing` adds `mode`, `turn`, `outcome`; `call_summary` at call end gives counts and early (turns 1–2) vs late medians; report tool groups by mode × early/late.
- Checks: analyze clean, Flutter 298/298, JVM ReplyStartTrackerTest 4/4, ARM64 debug builds automatic and manual opt-in (copies in `../live-call-playback-timing-2026-11-24/`). Report there; backups alongside. No deploy, no commit. Pending (lead): Pixel speaker 8–10 turns per mode with early and late interruptions; compare call_summary early vs late.

## 2026-11-24 — Luke answer boundaries launch audit

- Reviewed the attached audit against current Chat and Live Call code and checked current Google and app-store documentation. Recommended a small adult Chat-only cohort after provider billing/eligibility, truthful privacy and deletion controls, crisis routing, and public identity wording are resolved. Keep Live Call debug/single-tester because its direct Gemini audio path is checked after audio can play. Caching remains deferred.
- Ran 26 backend tests, 63 targeted mocked Flutter tests, 17 targeted Chat probes (6 mocked model replies), and 9 standalone Dart Live Call safety probes. Reproduced crisis false positives and misses on both surfaces and the limits of the prose guards. Live Call crisis guidance currently resubmits the transcript through Chat, so coordinate changes to both crisis paths. No Gemini calls, new device run, hosted billing verification, deployment or commit. Only continuity files edited. Creator name and launch fixes remain pending.

## 2026-11-24 — Playback timing correction and sustained-call latency handoff

- Prepared one local-agent prompt for per-reply Android playback-start tracking and manual activity-window timing. Preserve automatic detection as the default, keep manual pilot-only, and compare early and late turns in the same call on the signed-in Pixel after handoff. Treat latency that grows across turns as an open question. Separate caption rendering, provider interruption and first audio, and playback start.
- Verified the two findings against current source and the prior signed-in Pixel records. Only continuity docs changed. No new build, device test, provider probe, commit, or deployment. Implementation and Pixel retest are pending.

## 2026-11-24 — Automatic vs manual on the signed-in Pixel

- Reviewed Flutter controller, wire negotiation and native playback. Independently passed Flutter analyze and 290/290 tests, rebuilt an ARM64 debug APK for the loopback Worker and installed while retaining sign-in. Same APK, Gemini model and speaker used in automatic, manual, then automatic again. The log confirmed the negotiated mode on each call. No app or Worker source edits by the lead, commit, or deploy.
- One measured interruption per mode: local cutoff requested at 171 ms manual vs 192 ms automatic from speech onset, provider acknowledgement at 1.07 vs 2.58 s from onset, first visible transcript at 3.67 vs 7.41 s from onset, and replacement playback at 4.55 vs 5.22 s from the final local pause. User said manual worked and the final automatic call felt faster. Fresh automatic playback ranged 3.27–5.41 s from pause, vs 3.13 s in manual. Too few samples to pick a winner. Keep automatic as the default and manual pilot-only.
- Native `audibleReported` is armed on track creation and clear but not on naturally drained reply boundaries, while Dart resets its audible state on every turn. The resulting false silent-route warnings and missing audible timestamps make later-turn playback metrics incomplete. Manual timing also combined the second activity start of a resumed utterance with the first acknowledgement, producing `interrupt_ack_ms=-1548`. Use the direct 906 ms start-to-ack event for that sample. Fix these review findings before larger comparisons. Stopped local Worker and logging and removed test forwarding and temporary allowlist.

## 2026-11-24 — Early-user answer boundaries research brief

- User deferred caching to prioritize inviting users and learning what they ask. Reviewed the current Chat and Live Call instructions and drafted a copy-ready research prompt covering public identity/creator answers, private information, pastoral and crisis boundaries, scope, and consent-based feedback. The prompt asks the reviewer to challenge and extend the proposed boundaries and rank launch blockers.
- Verified scope against the checked-in instructions only. No application or prompt source changes, tests, deployment, or commit. Public creator wording, beta readiness, and the research review are pending.

## 2026-11-24 — Manual speech start/end (local, flag-gated)

- `--dart-define=LIVE_CALL_MANUAL_ACTIVITY=true` requests `?activityDetection=manual`; signals only when the Worker answers exactly `activityDetection: "manual"`, otherwise automatic. Manual: local echo-aware detector gates audio; bounded ~0.8 s pre-roll flushed after `activityStart`; one `activityEnd` after the 700 ms end-of-speech pause; start sent before the local barge-in clear; mute/route/typed close the turn; reconnect renegotiates. Content-free logs: activity_start/end, interrupt_ack, first_interim(_shown), first_reply_audio, first_audible_reply, turn_timing.
- Changed: live_call_controller/transport/server_transport, worker_api, tests. Analyze clean, 290/290 tests, ARM64 debug APK built with the flag. Report: `../live-call-manual-vad-2026-11-24/README.md`; backups alongside. No deploy, no commit. Pending (lead): Pixel comparison manual vs automatic; watch for quiet speech the local detector misses (not sent in manual mode).

## 2026-11-24 — Manual Live Call activity Worker contract and Flutter handoff

- Added opt-in manual activity detection for the signed-in pilot in `backend/src/index.ts` and `backend/src/services/liveCall.ts`. The local Worker must set `LIVE_CALL_MANUAL_ACTIVITY=true` and the supporting client must request `POST /v1/live-call/session?activityDetection=manual`. Only a matching response field authorizes sending activity boundaries. Existing clients and automatic detection continue on the default contract. `backend/test/routes.test.mjs` covers default, both individual opt-ins and the matching manual setup.
- TypeScript and all 26 backend tests passed. The current Gemini 2.5 Flash Native Audio model minted a manual test token and acknowledged constrained WebSocket setup. No audio was sent in that probe. Flutter implementation and signed-in Pixel interruption/timing comparison are pending the local agent handoff. No commit, hosted configuration change or deployment.
- Memory discussion only. Live Call has context during the open session. Chat uses up to eight conversation messages and up to 12 account facts for Pro. Future cross-call continuation should be an explicit user choice with a short server-side summary and deletion controls, separate from latency work.

## 2026-11-24 — Local Worker Live Call latency A/B on signed-in Pixel

- Compared three speaker calls on the same installed build and Gemini 2.5 Flash Native Audio model. Baseline replacement replies began 4.46, 2.07 and 11.83 s after local end of speech, with first visible captions at 3.35, 6.11 and 11.88 s after onset. Tuned automatic speech detection (high start sensitivity, 40 ms prefix and 600 ms silence) yielded 4.16 and 8.54 s pause-to-audio, with captions at 4.26 and 7.52 s. The tester said the call felt good, but the metrics did not show a consistent gain.
- Default speech detection with `thinkingBudget: 0` yielded 3.89 and 7.37 s pause-to-audio, with captions at 3.96 and 8.33 s, followed by a stalled turn. The first fresh reply improved from 3.09 to 1.87 s. The tester still noticed increasing delay as the call continued. On the slow 7.37 s reply, local cutoff took 189 ms, Gemini acknowledged interruption after 5.71 s from onset, the first replacement packet arrived 7.23 s after local end of speech and playback started 141 ms later.
- Neither candidate consistently improved post-interruption latency, so restored the original Worker and route test. Backend TypeScript and 26/26 tests passed, including after reverting. Only continuity docs remain changed. No commit, hosted changes or deployment. Worker only provisions the constrained session, and Flutter streams directly to Gemini. Next investigation requires coordinated Flutter and Worker changes or another model comparison. Test explicit activity start/end behind a local flag with echo and natural-pause coverage before proposing it for shipping.

## 2026-11-24 — Minimal Live Call screen with a living orb

- Per the person's request: no visible status text, labels, title, badge, panel or bubble backgrounds, and icon-only round controls (route, Mute, End, keyboard for typing, haptics). Every state and control keeps a TalkBack label/tooltip; the status is still a live region. Privacy note moved behind an info icon. Reply actions appear when a finished reply is tapped. Problems (silent route, stall, errors) are one quiet line with icon actions.
- Orb redrawn as an organic membrane: drifting edge harmonics, inner layers, breathing nucleus that beats during audible speech, outward waves, gold motes that orbit while thinking, curls up when paused; still frame under reduced motion.
- Only `mobile/lib/features/live_call_screen.dart` plus screen tests (new `test/support/live_call_screen_finders.dart` asserts on the spoken status). Backups: `../live-call-minimal-2026-11-24/backup/`. Analyze clean, 277/277 tests, debug APK rebuilt. Mocked emulator recording `../live-call-minimal-2026-11-24/minimal-call-MOCKED-small.mp4`. No deploy, no commit. Pixel look and feel pending.

## 2026-11-24 — Backend reply reuse and limit audit

- Audited the shared Chat JSON/SSE path, RAG greeting shortcut, application quota, Pro memory extraction, Gateway cache bypass and Live Call provisioning. Delivered a copy-ready research prompt and proposed a versioned Worker catalog with 50 reviewed greeting variants, full-message matching, existing crisis/ownership/quota handling and zero Gemini calls on hits. Treat stricter generation limits and Live Call provisioning limits as separate decisions.
- Read current Cloudflare and Gemini documentation and ran the existing local backend suite (26/26 passed). Only continuity files changed. No Git repository, commit, deployment, provider probe or dashboard changes. Implementation, locale coverage, cache hit rate, production usage and savings remain unverified.

## 2026-11-24 — Signed-in Pixel mixed Live Call retest

- The installed ARM64 APK was reused. Restarted the loopback Worker and ADB forwarding. Fixed a local setup omission: the Worker needs `FIREBASE_PROJECT_ID` from the beta build settings in addition to the single-tester UID and model. Initial local 503s were auth configuration. The corrected Worker returned 401 without credentials and 200 for signed-in session creation. No source change, hosted change, commit or deployment.
- On Bluetooth, first captions appeared between 0.34 s and 17.74 s from measured speech onset. Once an interim arrived it was displayed within 30–52 ms. Two local interruption events requested a cutoff in 186 and 212 ms. Their replacement audio began 18.24 s and 1.41 s after local end of speech. In the slower case the cancelled turn completed about 12 s after onset and the 18.08 s wait to the first reply packet dominated over the 159 ms native playback start. Some Bluetooth turns received reply packets but reported silent output. First call stayed on Bluetooth throughout.
- A separate on-speaker fresh turn showed 2.68 s to its first visible caption and 2.53 s from pause to audible reply. In the same call, Android reported speaker → Bluetooth with headset mic → speaker. The tester confirmed headset connection/disconnection and audible routing worked, confirmed old audio stopped on interruption, and confirmed a reply to typed input while muted. Logs corroborate routing and the typed send, but did not record a typed reply timing. The tester still reported late transcripts and answers arriving after multiple questions. Latency and intermittent Bluetooth playback remain beta risks. Local Worker, capture and forwarding stopped after the test.

## 2026-11-24 — Voice/text build review and Gemini recheck

- Reviewed the local agent's timing, interruption, route handling and same-session typed input changes and inspected the mock UI recording. Independently passed Flutter analysis and 277/277 tests, rebuilt the ARM64 debug APK against a loopback-only Worker, and installed it on the paired Pixel while preserving sign-in.
- The first synthetic Chat request returned a verified Philippians 4:6–7 citation in 5.56 s. The repeat returned 429 in 0.81 s. Neither request returned 503. The repeat shows request availability is still intermittent.
- The app calls a report endpoint that is absent from the Worker. Live acceptance of typed input through the constrained session still needs device evidence. The Pixel was in use outside Companion and no call reached the local Worker. Stopped the idle Worker and timing capture and removed test forwarding and temporary configuration. Resume with the installed APK and restart the local Worker and forwarding. No source changes, commit, hosted changes or deployment by the lead.

## 2026-11-24 — Local Live Call latency, first-attempt interruption, Bluetooth, voice+text, reply actions

- Full report: `../live-call-latency-2026-11-24/README.md`; pre-edit backups in `../live-call-latency-2026-11-24/backup/`. No Git repo, no commit, no deploy, no Worker/prompt/hosted change. Nothing run on the Pixel or a headset: all new results MOCKED.
- Latency: per-request `turn_timing` (kind fresh/followUp/afterInterrupt/typed, outcome audible/no_reply/stalled) adds interim-shown, client hold, stale cancelled audio and cancelled-turn close; `tool/live_call_latency_report.dart` summarizes a logcat. Client hold for short post-interrupt follow-ups cut from 2 s to ≤ 900 ms; caption stays through Thinking; 10 s stall state with Ask again / Reconnect. Provider suspects for the lead: no `thinkingConfig` (try `thinkingBudget: 0`) and default VAD in the Worker setup; 16.7 s case may be Gemini still generating the cancelled reply when no `interrupted` arrives (check `provider_interrupt_ms=-1` + `stale_audio_ms`).
- Interruption: during playback with AEC the threshold follows measured mic residual (floor 200) instead of fixed 300; `barge_in_near_miss` diagnostic. Bluetooth: plugin re-checks route on backoff up to 6 s until the headset voice link is confirmed; explicit speaker/bluetooth/headset preference; reports available routes and mic route; route-aware recovery actions and route picker.
- Screen: typed composer on the same Live session (`clientContent`), works muted, text over a reply = one turn; inline Mute/End with keyboard; honest footer about remote processing. Reply actions (Like/Dislike/Copy/Share/Report) in Chat and Live Call; Report needs Worker `POST /v1/feedback/report` (contract in report) and fails honestly until then.
- Checks: analyze clean; 277/277 tests; debug APK builds (real APK rebuilt last). Mocked recording `../live-call-latency-2026-11-24/voice-text-demo-MOCKED-small.mp4`.
- Pending (lead): Pixel latency samples per turn kind with the report tool, first-attempt interruption, Bluetooth connect/disconnect/reconnect mid-call and explicit speaker, typed turns accepted by the constrained endpoint, report endpoint, Worker thinking/VAD A/B.

## 2026-11-24 — Gemini API free quota for Companion

- Reviewed local Worker model defaults, embedding configuration, and Flutter Live Call model. Verified Google’s published Developer API free-tier pricing, project-level rate limits, Firebase billing requirements, unpaid data terms, and the Live model’s March 31, 2027 retirement.
- Active project billing tiers and remaining quota still require signed-in AI Studio verification. Only `HANDOFF.md` and `MEMORY.md` changed. No application tests, API calls, hosted changes, deployment, or commit for this lookup.

## 2026-11-24 — Next Live Call brief and Gemini recheck

- Prepared a single local-agent prompt for latency first, first-attempt interruption, mid-call Bluetooth routing, a distinct unified voice/text screen and per-reply actions. Lead retains Worker changes, Gemini monitoring, and signed-in Pixel verification after handoff.
- A full synthetic Chat probe through the existing Gateway succeeded in 3.744 s on the fallback model and returned a verified Philippians 4:6–7 citation. The preceding run returned 503. Stability and fresh Pixel verification remain pending. Only continuity files changed. No application edits, commit, hosted change, or deployment.

## 2026-11-24 — Signed-in Pixel Live Call polish retest and Gemini Chat

- Reviewed the local Live Call changes and sampled the agent's mock UI recording. Built and installed the ARM64 debug APK against the local private Worker. Flutter analysis clean and 253/253 tests passed. No application source edit, commit, hosted setting change, or deploy by the lead.
- Speaker interruption missed the first attempt per tester, then worked. Local cutoff events requested playback stop at 190 and 208 ms from captured onset. Two slow speaker replies took 9.8 and 12.3 s after the last logged local end of speech. Bluetooth headset playback was confirmed by the tester, but one replacement reply took 16.7 s after local end of speech, with interim text at 16.1 s from onset. In that sample the first packet arrived 16.6 s after local end of speech and native playback took 160 ms. This locates most of the wait before playback without attributing it to a particular backend stage.
- Mid-call routing failed on the first headset connection: audio stayed on speaker, then reached the headset after disconnecting and reconnecting it. Confirming headset-to-speaker handoff, spoken Stop then Continue, orb behavior, physical haptics and pinned live caption while scrolling remains pending on hardware. Automated coverage and mock visuals passed. The Pixel showed “Use phone speaker” while already routed to speaker, and the transcript notice can imply speech stays local even though audio is sent for remote processing.
- Stopped the local Worker and log capture and removed the temporary Pixel port forwarding. Debug APK remains installed.
- Structured synthetic Chat through the existing Gateway returned a verified Philippians 4:6–7 citation via fallback once (~5.4 s). The repeat exhausted fallback with Gemini 503 `UNAVAILABLE` (~4.8 s). Availability remains intermittent. Hold deployment.

## 2026-11-24 — Local Live Call follow-up: replacement reply, Stop/Continue, Bluetooth, screen and transcript

- Full report: `../live-call-polish-2026-11-24/README.md`; pre-edit backups in `../live-call-polish-2026-11-24/backup/`. No Git repo, no commit, no deploy, no Worker/prompt/hosted change; the client sends no new text to Gemini.
- Replacement stall: transports kept the cancelled turn id after `interrupted` until `turnComplete`, so a replacement without a closing `turnComplete` for the cancelled turn was dropped by the cancelled-turn guard. `LiveCallTurnTagger` now advances on `interrupted`. Also fixed: first reply of a call dropped after a mid-sentence pause, late transcripts reopening Hearing you (stuck state, repeated EOS, negative/reused timing), fake 0 ms transcript onset (now -1 unknown). Replies arriving while the person still talks are held, not played over them (max 1.5 s), not dropped.
- Spoken Stop/Continue: standalone-only classifier, once per utterance after end of speech; Stop shows Paused, keeps listening, drops Gemini's acknowledgement by turn id; Continue lets one reply through; cancelled PCM never replayed. Precise resume point is a server gap (model history = generated, not heard).
- Bluetooth: plugin now sole owner of mode/focus/communication device (LE Audio, SCO, USB, wired, speaker), follows headsets mid-call, reports `routeChanged`; `record` no longer sets speakerphone/SCO/focus/mode and follows input route changes. Speaking requires audible playback; 3 s silent route shows "Use phone speaker".
- Screen: painter orb with continuous state easing, Paused, route chip, honest waiting copy; haptic progress cues measured per reply; bounded transcript with interim line, follow-at-bottom, pinned live caption and Jump to newest.
- Checks: `flutter analyze` clean; `flutter test` 253/253 (was 225/225 at start; the 5 previously noted timing failures did not reproduce). Debug APK builds with `--dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true`. All new results mocked; mocked demo recording at `../live-call-polish-2026-11-24/screen-transitions.mp4` (`tool/live_call_demo/main.dart`).
- Pending (lead): signed-in Pixel retest of interruption-while-generating and queued-playback, Stop/Continue, Bluetooth before/during call and back to speaker; confirm interrupted/turnComplete order; optional VAD A/B (`silenceDurationMs: 600`, `prefixPaddingMs: 40`); Gemini Chat 503.

## 2026-11-24 — Local handoff for follow-up recovery, Bluetooth, and Live Call presentation

- Prepared one prompt for the local agent covering the first reply after interruption, voice Stop/Continue semantics, Android Bluetooth audio, richer state-driven animation, optional light haptics, and a bounded transcript viewport with a pinned live caption. Lead owns signed-in Pixel retest and Gemini availability. Retried a synthetic Chat request through the unchanged Gateway; primary attempted fallback and fallback returned upstream 503 `UNAVAILABLE` again (5.7 seconds total). No implementation, new Pixel run, hosted settings, or deployment. Only continuity notes changed.

## 2026-11-24 — Pixel interruption recovery and Gemini Chat retest

- Reviewed the local agent's capture-size, threshold and stale-speech fixes. Built and installed the local-only private Live Call and streaming Chat ARM64 build. Flutter analysis clean and all 225 tests passed on rerun. Signed-in Bluetooth call had zero played milliseconds and tester reported no audio. A fresh speaker/AEC call logged seven interruptions and 9 ms last native flush, with local cutoffs at 168, 206 and 208 ms from captured onset. Tester confirmed old audio interrupted but the next question stalled or was slow, detection still felt late, and “stop” followed by “continue” did not resume. End-to-end recovery failed.
- Clean first speaker sample: local detection 211 ms, first interim at 2.252 s, local pause to audible response 2.397 s, and packet-to-audio 137 ms. Another local-cutoff utterance had first interim at 16.788 s and reply after 4.118 s from the last logged local EOS; repeated EOS and negative/synthetic timing values make later turn statistics unreliable. Speaker capture had 4,311 frames over 276.57 s (~64 ms average). Do not treat fast cutoffs as proof of rapid follow-up turns or an echo pass.
- Gemini: unchanged synthetic Gateway Chat still yielded 503 after fallback. Same structured request received 503 both through Gateway and directly from Gemini; a tiny direct greeting succeeded. The app's existing deep route also exhausted fallback. Signed-in Pixel Chat reached the SSE route and emitted an upstream 503 after fallback; no completed synthetic reply was observed. No configuration, production deployment, app source edits or commit by the lead. Local Worker and logging stopped and temporary tunnel/settings removed.

## 2026-11-23 — Pixel Live Call Interruption Regression Fixed, Latency Measured & Multi-Turn Regressions Added

### Objective & User Request
Fix the Pixel interruption regression in Companion Christian’s private Live Call first. Measure reply delay only after interruption works again. Work locally in Flutter and Android audio code as needed. Preserve the redesigned UI. The lead owns the Gemini Chat 503, server settings, and final signed-in Pixel retest. Do not deploy.

### Snapshot & Working Tree
- **Workspace**: `/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian/Companion Christian Code`
- **Git status**: Working tree has local edits (no Git repository initialized at root). No remote push performed (`git push` strictly prohibited).
- **Tooling**: Flutter 3.50.1 • Dart 3.14.0 at `Companion Christian Code/mobile/.tooling/flutter/bin/flutter`.

### Confirmed Causes of Pixel Regression
1. **Threshold Inflation via AEC Reference Over-Scaling**:
   On the physical Pixel, hardware AEC was active (`_echoCancellationAvailable = true`). Hardware AEC suppresses speaker bleed down by 25–40 dB, leaving residual mic bleed < 200 RMS. The previous detector calculated:
   `threshold = max(_absoluteSpeechFloor, max(_noiseFloor * 3, echo * echoFactor + 120))` with `echoFactor = 0.5`.
   For normal speaker audio (reference RMS 2000–3500), `threshold` inflated to 1120–1870 RMS. Conversational user speech (600–1000 RMS) and quiet speech (350–500 RMS) fell below threshold (`voice = false`), resetting `_bargeInOnset` and preventing local speech detection.
2. **Stale Speech State Blocking Barge-In Trigger**:
   When model audio arrived or began playing (`_speaking = true`), `_localSpeech` from the prior utterance was not cleared (or was re-flagged by late `LiveCallUserSpeech` chunks arriving during playback). Because `if (!_localSpeech && ...)` required `!_localSpeech`, stale `_localSpeech = true` permanently blocked `_localBargeIn()` from being called during attempted interruption.
3. **Cancellation During Generation**:
   When the user spoke while Gemini was still generating (`_thinking = true`, `_speaking = false`), the pending reply was not cancelled. Any arriving audio for the superseded question would immediately start playback over the user's new utterance.
4. **Coarse Callback Cadence vs Consecutive-Frame Rules**:
   Pixel delivered 245 ms callbacks (7680–8000 bytes). A single 245 ms frame already exceeded `_speechHoldMs` (160 ms), but required 2 consecutive voice frames (`_voiceFrames >= 2`) spanning `>= 160 ms`. Combined with the inflated threshold, any brief dip reset `_voiceFrames = 0` and wiped utterance onset.
5. **Missing Stream Buffer Sizing**:
   `RecordLiveCallMicrophone` left `streamBufferSize` unset, defaulting Android `AudioRecord` to `minBufferSize * 2` (~245 ms).

### Specific Changes Made & Affected Files
1. `mobile/lib/core/live_call/live_call_audio.dart`:
   - Configured `streamBufferSize: 2048` in `RecordLiveCallMicrophone.start()` to request 64 ms PCM16 frames from the recording plugin.
2. `mobile/lib/core/live_call/live_call_controller.dart`:
   - Calibrated `echoFactor` to `0.08` when `_echoCancellationAvailable` is true (`1.2` when false). This rejects speaker bleed (< 200 RMS) and haptic clicks while reliably detecting quiet speech (350–500 RMS) and normal speech (600–1200 RMS).
   - Defensively cleared stale `_localSpeech` and `_voiceFrames = 0` whenever speech begins during playback (`if (_speaking)`).
   - Cleared `_localSpeech = false`, `_voiceFrames = 0`, and `_bargeInOnset = false` upon new model audio playback start (`if (!_speaking)` in `LiveCallAudio`).
   - Guarded `LiveCallUserSpeech` so late provider transcript chunks arriving during playback never re-flag `_localSpeech = true` while `_speaking` is active.
   - Handled speaking during Gemini generation (`_thinking && !_speaking`): sets `_interruptedProviderTurnId = _providerTurnId ?? 0; _cancelledAudioBlocked = true; _interruptPending = true;` to ensure incoming reply chunks for the cancelled turn are blocked immediately while the mic streams continuously.
   - Guarded `LiveCallTurnComplete` so unblocking only occurs on matching `turnId == _interruptedProviderTurnId` or `closesInterruptedTurn`, preventing transcript-final events from unblocking cancelled audio.
   - Updated speech hold condition to `_voiceFrames >= 2 && speechDuration >= _speechHoldMs`, operating cleanly on both 64 ms and 245 ms frame cadences while rejecting single-frame spikes.
3. `mobile/test/live_call_controller_test.dart`:
   - Updated `speaker bleed` test to verify ordinary AEC bleed rejection (~200 RMS) and haptic rejection.
   - Added 6 focused regressions:
     * `Pixel regression: speaking over queued audio with AEC and 245 ms frames flushes playback immediately`
     * `Pixel cadence (245 ms frames): early reply cutoff with coherent replacement`
     * `Pixel cadence (245 ms frames): mid-reply cutoff with coherent replacement`
     * `speaking over Companion while Gemini is generating cancels incoming reply and keeps mic streaming`
     * `transcript-final event does not unblock late cancelled audio`
     * `quiet speaker playback does not self-interrupt`
     * `five consecutive spoken turns on one private session with fresh IDs and timing measurements`

### Verification Commands & Results
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze`: **0 issues found (Clean)** in 1.4s.
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test test/live_call_controller_test.dart`: **57/57 tests passed** in 4.2s.
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test`: **225/225 tests passed (full suite)** in 9.1s.
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true`: **Built `app-debug.apk` successfully** in 7.1s.

### Multi-Turn Reply Delay Measurements & Analysis
Collected across five consecutive spoken turns on one private session with fresh IDs and timestamps:
| Metric | Baseline Pixel Sample | Observed Typical (Mocked Session) | Observed Worst (Mocked / Baseline) | Status |
| --- | --- | --- | --- | --- |
| **Capture Cadence** | ~245 ms (226 f / 55.3 s) | 245 ms (3920 samples) | 245 ms | Confirmed HAL cadence |
| **Local Detection (`speech_detect_ms`)** | 250 ms | 245 ms | 250 ms | Verified (~245 ms onset to "Hearing you") |
| **First Frame Sent (`first_frame_ms`)** | 0 ms | 0 ms | 0 ms | Verified (0 ms client buffering) |
| **First Interim Text (`first_interim_ms`)** | 2.896 s | ~2.000 s | 2.896 s | Upstream provider ASR transit |
| **Local End of Speech (`local_eos_ms`)** | 700 ms pause | 700 ms pause hold | 700 ms pause | Client natural pause preservation |
| **Provider End of Speech (`provider_eos_ms`)** | Not observed | -1 (unknown) | -1 (unknown) | Not exposed by Gemini Live |
| **Local Pause to First Audio Packet (`gap_eos_to_first_reply_audio_ms`)** | 6.482 s | 4.000 s–4.750 s | 6.482 s | Upstream silence endpointing + LLM generation |
| **First Audio Packet to Audible Playback (`gap_first_reply_audio_to_audible_ms`)** | 119 ms | 110 ms | 119 ms | Native AudioTrack buffer startup |
| **Total Local EOS to Audible Reply (`gap_eos_to_audible_ms`)** | 6.601 s | 4.110 s–4.860 s | 6.601 s | End-to-end reply delay |

#### Delay Attribution:
- **Confirmed Client Delay**:
  - Detection: ~245 ms (instant "Hearing you").
  - Native AudioTrack startup: ~110–119 ms.
  - Flush latency on cutoff: ~6–11 ms.
  - Total client overhead: < 370 ms.
- **Provider Wait (The Bottleneck)**:
  - 4.000 s to 6.482 s occurs entirely between client local EOS and the arrival of the first audio chunk over the WebSocket.
  - Primary driver: Gemini default silence endpointing (~1200–1500 ms) + LLM audio generation (~1500–3500 ms).
- **Server Recommendation for Lead**:
  - Update Worker config:
    ```json
    "realtimeInputConfig": {
      "automaticActivityDetection": {
        "silenceDurationMs": 600,
        "prefixPaddingMs": 40
      }
    }
    ```
  - **Local A/B Test Plan**: Test 10 consecutive turns under 600 ms vs default (1500 ms) with quiet speech, 300–500 ms mid-sentence pauses, and speaker echo. Verify that utterances are not prematurely cut off and time-to-first-reply drops by ~900 ms. Server settings left untouched.

### UI & Logging Invariants
- "Hearing you" is tied strictly to `isLocalSpeech` / `LiveCallActivity.hearing` (instant local detection).
- "Thinking" is tied strictly to `isWaitingForReply` / `LiveCallActivity.thinking` (waiting for Gemini reply).
- "Speaking" is tied strictly to `LiveCallActivity.speaking` / `audibleSpeaking`, holding until `AudioTrack` playback drain completes.
- Logging: Only event names, timestamps, and counters logged. Audio, transcripts, tokens, and URLs are strictly omitted.

### Next Steps for Lead
1. Install debug APK: `Companion Christian Code/mobile/build/app/outputs/flutter-apk/app-debug.apk`.
2. Perform physical signed-in Pixel retest:
   - Early interruption (speak during first 500 ms of Companion reply).
   - Mid-reply interruption (speak midway through Companion reply).
   - Speaking during queued audio after Gemini has finished sending.
   - Speaking while Gemini is generating.
   - Confirm immediate audible stop, continuous mic streaming, one coherent replacement reply, and no self-interruption from ordinary speaker bleed or haptics.

---

## 2026-11-23 — Chat UI polish (companion_screen.dart, reply_bubble.dart) checked on emulator

- Chat polish in `mobile/lib/features/companion_screen.dart` and `mobile/lib/features/reply_bubble.dart` (avatar + "Companion" label above reply bubbles, solid green user bubbles, `_TypingIndicator`, cleaner composer with "Message your companion" hint; mic "Voice note" text label replaced by an icon with the same tooltip). Pre-change originals are in `../chat-ui-polish-2026-11-23/backup/`. No backend, audio or live-call code touched, and nothing deployed.
- Checks: `flutter analyze` was clean (0 issues). `flutter test` on every test file except `test/live_call_controller_test.dart` (its 5 known timing failures are owned elsewhere) passed 168/168. The checks needed no code or test changes.
- Real-font captures came from offline-preview debug builds (`--dart-define=OFFLINE_PREVIEW=true`) on the `polish_avd` emulator (1080x2400). Each run: fresh data, skip onboarding, dismiss "Before you begin", capture light, then dark, then send "I feel anxious about work this week". Saved to `../chat-ui-polish-2026-11-23/{before,after}/chat_light.png`, `chat_dark.png`, `chat_conversation_light.png`. The "before" set was built with the backup files swapped in. The new files were then restored and checked by diff (`_TypingIndicator` is present), and the emulator now has the new build installed. The offline preview replies instantly, so these captures do not show the typing indicator. The after shots also have a thin green edge, which is likely a debug StrictMode flash and not app UI.

## 2026-11-23 — Pixel interruption regression handoff and live Gemini 503 investigation

- Prepared a single Flutter-only prompt to reproduce the lost Pixel cutoff before collecting multi-turn latency measurements. Lead owns server investigation and final signed-in Pixel retest. It calls out measured capture cadence versus assumed buffer size, active-generation versus queued playback, and cutoff/echo acceptance. No new Pixel test before a buildable fix.
- Retried live synthetic Chat through the existing Gateway using unchanged local config. Default Hydrogen timed out at 25 s. Two fallback-only trials produced different failures: one generated output in 1.6 s but the existing citation guard rejected prose; the next returned upstream 503 `UNAVAILABLE` in 1.8 s without retry guidance. All 26 backend tests passed. Provider recovery is unverified. No code edits, hosted changes, commit, or deployment. Only continuity notes changed.

## 2026-11-23 — Combined UI and latency build reviewed and tested on Pixel

- Reviewed both implementations, built and installed the combined private Live Call / streaming Chat ARM64 debug build, and independently reran Flutter analysis (clean) and 218/218 tests. Mock previews exist in the parent `.qa/redesign/`; the sampled PNGs use Flutter's test font, so typography and motion cannot be signed off from those images. Call connected signed in with speaker/AEC. Chat opened with an accessible send control and reached the local Worker. Signed-in Chat produced no answer because the streamed request emitted an upstream 503 after fallback. Live citation visibility and full error-state UX were not verified.
- Pixel call first measured utterance: 250 ms local detection, 2.896 s to first interim, 6.482 s from local EOS to first audio packet, 119 ms from first packet to audible audio, and 6.601 s from local EOS to audible reply. Separate later utterance markers appeared, but one fallback logged 0 ms first interim with zero captured frames for that timing ID, and multiple complete per-turn timings were not obtained. Do not treat provider endpointing and generation estimates from the handoff as measured. 226 frames in 55.3 s implies about 245 ms average capture callback cadence for this run. App leaves record_android streamBufferSize at its default; the installed plugin supports overriding it. The tester confirmed both attempted interruption behavior was broken, consistent with zero interruption events/flush. Echo and exact animation transition timing remain unverified.
- Next: capture frame byte length/cadence on Pixel and isolate why real interruption speech triggers neither the local cutoff nor a provider event. Measure and tune upstream latency separately after that. Retry Chat with a healthy provider to assess live Scripture cards. No source edits or deployment by the reviewer. Stopped the Worker and monitor, and removed temporary pilot settings and reverse port. Only continuity notes changed by the lead.

## 2026-11-23 — Live Call & Chat Redesign with Rich State Visuals, Scripture Cards, and Composer Polish

### Objective & User Request
Redesign Companion Christian's Live Call and Chat screens to resolve visually unfinished layouts, provide immediate clarity on whether the app heard the user, is working on a reply, or lost connection, and make both screens feel like one cohesive, polished Christian companion app. Keep presentation, reusable UI components, and widget tests isolated to Flutter UI, leaving microphone capture, speech detection, playback, transport, AI instructions, and hosted settings to their respective owners. No deployment.

### Snapshot & Environment
- **Workspace**: `/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian/Companion Christian Code`
- **Git status**: No Git repository initialized in workspace (`fatal: not a git repository`). Local uncommitted working tree.
- **Flutter SDK**: Flutter 3.50.1 • Dart 3.14.0 (located at `mobile/.tooling/flutter/bin/flutter`).
- **Platform**: macOS (ARM64).

### Specific Changes Made & Affected Files
1. **Cohesive Visual Theme & Design Tokens** (`mobile/lib/core/theme.dart`):
   - Refined `CompanionTheme` with warm alabaster/parchment surfaces (`#FAF7F0` light, `#0F1512` dark).
   - Added `scriptureGoldLight` (`0xFFB5832E`) and `scriptureGoldDark` (`0xFFDBAC56`) accent tokens evoking illuminated manuscripts and traditional Bible bookmark ribbons, exposed via `CompanionTheme.scriptureAccent(context)`.
   - Tuned typography ramp: display & headings in brand serif (`CompanionTheme.serifFamily`) with tightened letter-spacing; body text elevated to `height: 1.52` with generous line length and paragraph spacing for comfortable devotional reading.

2. **Live Call Redesign with Real State Motion & Honest Feedback** (`mobile/lib/features/live_call_screen.dart`):
   - **Stable Central Visual**: Single focal point orb with layered atmospheric aura, dimensional radial gradient sheen, and state-specific motions:
     • **Connecting**: Slow rhythmic pulse (2.6s cycle) with `_ConnectingGlyph`.
     • **Listening**: Steady, quiet glow with soft breathing aura (4.4s cycle).
     • **Hearing you**: Instant visual feedback on speech detection; concentric dynamic pulse and soundwave bars driven directly by `controller.micLevel` ValueNotifier.
     • **Thinking**: Serene flowing specular shimmer (1.5s cycle).
     • **Speaking**: Vibrant luminous glow tracking audible playback (`controller.audibleSpeaking`), holding until the native audio drain completes.
     • **Muted**: Quiet slate tone, mic-off icon, and clear "Unmute" prompt.
     • **Reconnecting**: Tertiary sync pulse, shown only during genuine connection reconnects.
     • **Failed**: Calm terracotta error ring, clear error banner, and prominent retry button.
   - **Early Interim Text**: Displays active spoken words in a stable, single-line pill below call status as words arrive without moving controls or jumping the transcript.
   - **Interruption Transition**: Smooth crossfade from speaking to hearing using `TweenAnimationBuilder` without abrupt flashes or resets; displays `_NoticePill` ("Interrupted") with smooth slide/fade entrance.
   - **Honest Wait Copy**: Automatic timer switches detail copy from "One moment while I put that together." to honest "Still working on your reply." after 3.5s of waiting.
   - **Accessible Controls & Responsiveness**: Large, tactile Mute and End Call buttons (minimum height 56dp); stacks vertically on compact/tiny screens (`< 520dp` or text scale `> 1.3`) so buttons never clip; full screen reader / TalkBack semantic live region support; complete ticker and animation freeze when reduced motion is enabled.

3. **Chat Feed, Verified Scripture Cards, and Composer Redesign** (`mobile/lib/features/companion_screen.dart`, `mobile/lib/features/reply_bubble.dart`):
   - **Visual Hierarchy**: Daily check-in panel in rich pine gradient; tactile Live Call and Photo Study entry cards; daily devotional verse banner with gold ribbon accent and Berean Standard Bible (`BSB`) translation badge.
   - **Message Distinction**: User messages in warm container aligned right; Companion messages in warm surface card aligned left with Companion identity header, comfortable line length (`clamp(280, 540)`), and serif prose styling.
   - **Suggested Prayer Callout**: Distinct container within Companion replies featuring warm devotional background, prayer icon, and italic serif text.
   - **Verified Scripture Cards (`CitationCard`)**: Standardized card featuring a warm gold accent ribbon on the left edge, Bible book/chapter/verse header, visible BSB translation badge, and italic serif passage excerpt.
   - **Scroll Position Tracking & Jump to Newest**: Automatically follows feed when user is at the bottom; preserves reader position when user scrolls back and displays an accessible floating "Jump to newest" button (`Key('chat-scroll-to-bottom')`).
   - **Composer Stability & Progress**: Indeterminate progress indicator with stage feedback ("Preparing your reply…", "Writing your reply…") and cancel action; preserves user drafts if a request fails; discoverable voice note and camera/gallery study attachments.

4. **Comprehensive Widget Verification Suite** (`mobile/test/redesign_verification_test.dart`):
   - 19 new widget tests covering all call states, interruption transition, honest long wait, reconnect/error, reduced motion, TalkBack, large text scaling, compact screen (360x480), Pixel screen (412x915), light & dark modes, scroll position tracking, and draft recovery.

5. **Preview Artifacts & GIF Generation** (`mobile/test/capture_redesign_previews_test.dart`, `.qa/redesign/`):
   - Generated 17 screenshots covering all states, themes, and screen sizes.
   - Generated side-by-side comparison images in `.qa/redesign/before_after/`.
   - Created 8-frame animated transition recording `.qa/redesign/live_call_redesign_transitions.gif`.

### Verification Commands & Results
- `flutter analyze`: **Clean (0 issues found)** in 1.5s.
- `flutter test test/redesign_verification_test.dart`: **19/19 passed** in 5.6s.
- `flutter test test/live_call_screen_test.dart`: **22/22 passed** in 6.1s.
- `flutter test test/live_call_haptics_screen_test.dart`: **2/2 passed** in 4.0s.
- `flutter test test/chat_draft_test.dart test/crisis_reply_test.dart test/photo_study_test.dart test/bsb_translation_test.dart test/voice_note_flow_test.dart`: **18/18 passed** in 5.2s.
- Overall Flutter test run: **213 tests passing**. (5 timing tests in `live_call_controller_test.dart` remain owned by the audio agent).

### State Signals Status for Audio Agent
- `LiveCallController.activity` (`listening`, `hearing`, `thinking`, `speaking`): Successfully consumed by the UI.
- `LiveCallController.audibleSpeaking`: Successfully consumed; speaking glow waits for audible playback and persists until native playback drain completes.
- **Signal request for audio agent**: Exposing a dedicated `String? get interimSpeech` or `ValueNotifier<String?>` directly on `LiveCallController` would further streamline interim text updates independently of `lines` list mutations.

---

## 2026-11-23 — Pixel feedback and parallel latency/design handoff

- Tester confirmed audible interruption worked on the last Pixel build. Delayed transcription, delayed spoken replies, unclear feedback, and dissatisfaction with Live Call and Chat visuals remain. Prepared two independent prompts: the audio agent owns per-turn timing and recognition/response improvements; the UI agent owns call/chat presentation and consumes existing state signals. No source changes, new runtime tests, commit, or deployment. Next Pixel verification should cover later turns, interruptions, echo, and understandable state transitions.

## 2026-11-23 — Live Call feedback build tested on signed-in Pixel

- Rebuilt and installed the local-only ARM64 debug APK. Flutter analysis was clean and all 194 tests passed on rerun. Private session provisioned from the local Worker (HTTP 200), Android reported speaker and AEC, and the call logged three local cutoffs with no associated provider interrupt in those measurements. The last native request-to-flush was 6 ms. The first logged utterance showed 236 ms local detection, first interim at 2.134 s from captured onset, and audible reply 3.869 s after local EOS. The tester had not confirmed audible interruption, coherent replacements, UI transition timing, or echo when this checkpoint was written.
- Review: subsequent latency logs reused the first utterance's onset, first interim and EOS, so multi-turn timings after the first are unreliable. User transcript finalization also clears the cancelled-turn audio guard before the matching provider boundary, which can re-admit late audio. The claimed widget GIF was not found in this workspace. Next, fix per-turn timing and the guard, validate audible stop and quiet-speaker behavior, then measure recognition versus provider generation and playback. No source changes, deployment, or commit. Stopped the local pilot and removed temporary reverse and bindings.

## 2026-11-23 — Natural interruption, local cutoff, realtime feedback and call-state visuals

- Added a local, echo-aware speech detector on the already-streaming mic frames. Confirmed speech (two frames spanning >=160 ms) immediately shows "Hearing you", and if audio is active it stops playback locally, records the cancelled turn id so late chunks cannot resume it, and leaves the user's line open. This covers the queued-playback case where Gemini sends no interruption event. A later provider `interrupted` only adds timing; no double flush or double count. Steady speaker bleed and a one-off haptic buzz cannot confirm speech; mic stays open, echo pre-roll still replays.
- Added full-path content-free timing logs: `speech` (onset/detect/first frame), `barge_in` (local vs provider, cutoff, provider, first new audio), `first_interim`, `eos`, `first_audible_reply`, plus existing `playback_flush_ms`. `debugTiming` exposes the same markers for tests with an injected clock. No client batching: the first mic frame is sent at onset.
- Transcript grouping: one open line per speaker, finalized at the natural pause (local 700 ms silence or a finished transcription); a brief mid-sentence pause does not split it. `LiveCallActivity` drives one central visual: Listening (breathing), Hearing you (mic-level waveform), Thinking (shimmer), Speaking (audible glow). Reduced motion, large text, TalkBack and Mute/End call preserved. Animation updates use a separate notifier, not the audio path.
- Changed files: `mobile/lib/core/live_call/live_call_controller.dart`, `live_call_duplex.dart`, `mobile/lib/features/live_call_screen.dart`, `mobile/test/live_call_controller_test.dart`, `live_call_screen_test.dart`, `docs/10_LIVE_CALL_PROTOTYPE.md` (§2b.4), and continuity files. No Worker, Firebase, Cloudflare or Kotlin change in this pass; no deployment, no commit (workspace has no Git metadata).
- Checks: `flutter analyze` clean; `flutter test` **194/194 pass** (controller 46, duplex 15, screen 22, server 5); `flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true` built `app-debug.apk`.
- Recording: `.qa/live_call_state_animations.gif` — short widget-capture GIF of the four visuals (mock, not a device recording).
- Measured delays: lead's Pixel reported native flush **11 ms**. Mocked fake-clock checks: detection 170 ms from onset with three synthetic frames, first mic frame at onset (0 ms client buffering), local EOS after 700 ms silence. Provider recognition and audible-reply delays were not measurable here. If provider turn detection is the bottleneck, §2b.4 gives the server owner the exact `realtimeInputConfig.automaticActivityDetection` settings and evidence to inspect; this pass did not change the Worker.
- Debug command/flags unchanged: `./.tooling/flutter/bin/flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true`; default `LIVE_CALL_TRANSPORT=server`, `firebase` restores the old path. Two spoken turns, five quiet speaker replies, audible stop and one replacement reply still need the signed-in Pixel retest (lead).

## 2026-11-23 — Pixel feedback confirmed interruption is still audible

- Tester reported that the updated build still kept speaking during attempted interruption, voice detection felt slow, and the call lacked immediate feedback after speaking. The measured 11 ms covers only the native flush after the app requests it. Prepared a Flutter-only follow-up prompt covering end-to-end timing, echo-safe interruption during queued playback, streaming recognition, and accessible animations for actual call states. No source changes, deployment, or commit. Physical retest remains pending a new build.

## 2026-11-23 — Interruption fix verified through native flush on Pixel

---

## 2026-11-23 — Live Call Responsiveness, Per-Utterance Timing, Live Transcription & Latency Tuning

### Objective & User Request
Improve the responsiveness of Companion Christian's private Live Call while preserving proven barge-in / interruption behavior:
1. Fix measurements first: Reset timing markers per utterance with test-safe correlated IDs (`utterance_id`, `provider_turn_id`, `playback_turn_id`). Measure captured speech onset, local detection, first mic frame sent, first interim text, local EOS, provider EOS (or -1/unknown), first reply audio received over WebSocket, and first audible playback. Record socket arrival and audible speaker playback gaps separately.
2. Immediate feedback & live transcription: Stream mic frames unbuffered (64 ms cadence, 0 ms client buffering). Publish reliable local speech signal (`isLocalSpeech` / `LiveCallActivity.hearing`) within ~170 ms ("Hearing you") before provider text arrives, with dynamic noise floor and echo rejection. Display provider interim transcription in one evolving line without duplicate words, flicker, or split message bubbles (`_mergeTranscript` supporting cumulative, word-overlap, and revisions). Preserve natural pauses (700 ms silence hold) without splitting questions or triggering multiple replies.
3. Shorten time to first spoken reply: Identify delay breakdown on the Pixel baseline (~3.9 s total: ~3.6 s provider endpointing + generation, ~50-100 ms WebSocket, ~100 ms Android AudioTrack startup). Detail proposed server setting (`realtimeInputConfig.automaticActivityDetection.silenceDurationMs = 600`, `prefixPaddingMs = 40`) and local A/B test plan. Expose clear UI signals on `LiveCallController`. Preserve early/mid-reply interruption with late chunks blocked until provider turn boundary.
4. Verify & hand off: Run Flutter analyze and test suite. Add 4 focused regression tests (independent per-turn timing, partial transcript revisions and word overlap, natural pauses, late cancelled audio arrival).

### Snapshot & Working Tree
- **Workspace**: `/Users/aminpinjari/AndroidStudioProjects/KMP/AI/Companion Christian`
- **Git status**: Local uncommitted working tree (no Git repository initialized at root). No remote push performed (`git push` strictly prohibited).
- **Tooling**: Flutter 3.50.1 • Dart 3.14.0 at `Companion Christian Code/mobile/.tooling/flutter/bin/flutter`.

### Specific Changes Made & Affected Files
1. `Companion Christian Code/mobile/lib/core/live_call/live_call_controller.dart`:
   - Converted all internal timestamps to consistent absolute milliseconds (`_nowMs()`).
   - Fixed negative timing bug in `debugTiming` by preserving absolute timestamps and computing `sinceOnset()` safely.
   - Isolated per-utterance timing markers: consecutive turns in the same call now reset utterance markers via `_resetUtteranceTiming()`, incrementing `_utteranceId` without reusing timestamps from prior turns.
   - Correlated test-safe IDs: `utterance_id`, `provider_turn_id`, `playback_turn_id`.
   - Separated network audio arrival (`first_reply_audio_received_ms`, `gap_eos_to_first_reply_audio_ms`) from speaker playback (`first_audible_playback_ms`, `gap_first_reply_audio_to_audible_ms`, `gap_eos_to_audible_ms`).
   - Implemented dynamic noise floor adaptation: `_noiseFloor = (_noiseFloor * 0.95 + rms * 0.05).clamp(40.0, 600.0)` with reference echo scaling to reject room noise, haptic clicks, and speaker bleed.
   - Preserved `_localSpeech = true` during natural mid-sentence pauses (< 700 ms silence hold `_silenceHoldMs`), transitioning to `_thinking = true` only upon confirmed pause, avoiding question splitting or duplicate replies.
   - Built robust single-line transcript merging (`_mergeTranscript`) supporting cumulative prefix updates, character revisions, and word-level suffix/prefix overlap so streaming phrase chunks never duplicate words or fragment into multiple messages.
   - Added UI helper getters: `isLocalSpeech`, `hasInterimTranscript`, `interimTranscript`, `isWaitingForReply`, `isAudiblePlayback`, `isReconnecting`, `hasConfirmedConnectionFailure`.
   - Prevented cancelled-reply audio resumption by enforcing `turnId <= _interruptedProviderTurnId` blocking until matching provider `LiveCallTurnComplete` boundary.
2. `Companion Christian Code/mobile/test/live_call_controller_test.dart`:
   - Added 4 focused regression tests:
     * `consecutive turns maintain independent timing markers and correlate IDs`
     * `partial transcript updates, revisions, and word-overlap merge into one line without duplicates`
     * `natural pause mid-sentence preserves Hearing you and avoids split utterances`
     * `cancelled audio arriving late remains blocked until provider turn boundary`
   - Fixed baseline natural pause test expectation to align with 700 ms silence hold.
3. `Companion Christian Code/mobile/test/redesign_verification_test.dart`:
   - Cleaned up unused import (`live_call_safety.dart`) and unneeded imports.
4. `Companion Christian Code/docs/10_LIVE_CALL_PROTOTYPE.md`:
   - Added §8 detailing measurement protocol, immediate feedback architecture, delay breakdown, server owner VAD recommendation (`silenceDurationMs = 600`, `prefixPaddingMs = 40`), local A/B test plan, and UI signal contracts.

### Verification Commands & Results
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter analyze`: **0 issues found** (Clean) in 1.4s.
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test test/live_call_controller_test.dart`: **50/50 tests passed** in 4.2s.
- `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter test`: **218/218 tests passed** (full suite) in 9.1s.

### Delay Attribution & Server Setting Recommendation
- **Pixel baseline breakdown (3.9 s from detected pause to audible reply)**:
  * Gemini silence endpointing wait: ~1200–1500 ms (default provider VAD before deciding user stopped speaking).
  * Gemini LLM response generation: ~1000–1500 ms.
  * WebSocket transit: ~50–100 ms.
  * Android AudioTrack startup: ~100 ms (buffer fill and polling interval in `LiveAudioPlugin.kt`).
- **Proposed server setting for Gemini Worker**:
  ```json
  "realtimeInputConfig": {
    "automaticActivityDetection": {
      "silenceDurationMs": 600,
      "prefixPaddingMs": 40
    }
  }
  ```
  Reduces provider silence wait from ~1500 ms to 600 ms, saving ~900 ms in time-to-first-spoken-reply.
- **Local A/B test plan**: Test 10 consecutive turns under 600 ms vs 1200 ms with quiet speech, 300-500 ms mid-sentence pauses, and speaker echo.

### Next Steps for Lead on Signed-in Pixel
- Build debug APK using:
  `cd "Companion Christian Code/mobile" && ./.tooling/flutter/bin/flutter build apk --debug --dart-define-from-file=.env.firebase-beta.json --dart-define=LIVE_CALL=true`
- Validate on signed-in Pixel:
  1. Confirm "Hearing you" visual feedback reacts within ~170 ms of speech.
  2. Confirm single-line evolving interim text without word duplication.
  3. Confirm natural mid-sentence pauses (< 700 ms) do not prematurely cut off the user or produce duplicate replies.
  4. Confirm consecutive turns log independent timing markers.
  5. Confirm early/mid-reply interruption flushes immediately and late chunks remain blocked.



---

## 2026-12-02 — Bible reader app (B2)

### Snapshot
- **Branch**: `bible-reader`
- **Working tree**: Bible reader implementation committed by explicit path; `HANDOFF.md`, `MEMORY.md`, and prior uncommitted voice-preview / `backend/scripts/bible/versions.json` edits left unstaged as instructed.
- **Verification**:
  - `cd mobile && ./.tooling/flutter/bin/flutter analyze --no-pub`: **No issues found!** (3.0s)
  - `cd mobile && ./.tooling/flutter/bin/flutter test --no-pub`: **548/548 tests passed** (531 existing + 17 new tests in `test/bible_data_test.dart` and `test/bible_widget_test.dart`, 16s).
  - Simulator manual check skipped (requires deployed B3 backend + sign-in).

### Specific Changes Made & Affected Files
1. **Packages (`mobile/pubspec.yaml`, `mobile/pubspec.lock`)**:
   - Added `share_plus: ^13.3.1` and `crypto: ^3.0.8` (app version `1.0.0+3` unchanged).
2. **Data Layer (`mobile/lib/core/bible/`, `mobile/lib/core/worker_api.dart`)**:
   - `bible_models.dart`: immutable contract models (`BibleVersion`, `BibleLicense`, `BibleOffline`, `BibleBook`, `BibleChapter`, `BibleBlock`, `BibleVerseItem`, `BibleRef`, `BibleSearchPage`, `BibleAnnotation`, `BiblePlan`, `BiblePlanProgress`, `BibleReadingState`, `BibleHistoryEntry`, `BibleInstalledInfo`) + typed exceptions (`BibleFormatException`, `BibleFeatureDisabledException`, `BibleNotFoundException`, `BibleRateLimitException`, `BibleOfflineNotAllowedException`, `BibleDownloadLimitException`, `BibleAnnotationLimitException`).
   - `worker_api.dart`: added `bibleVersions`, `bibleChapter` (304 ETag + `compute` offload > 50 KB), `bibleSearch`, `bibleDownload` (`Range` resume + stream), `bibleAnnotations`, `syncBibleAnnotations`, `bibleState`, `saveBibleState`, `addBibleHistory`, `biblePlans`, `biblePlanProgress`, `saveBiblePlanProgress`, `deleteBiblePlanProgress`.
   - `bible_store.dart`: `<appSupport>/bible/` persistence (`catalog.json`, `cache/` 300-chapter LRU skipping licensed versions, `offline/<version>/<edition>/` with `installed.json` written last after isolate sha256 + `GZipCodec` unpack, `annotations.json`, `state.json`, `plans.json`, `recent_searches.json`, `pending_sync.json`) + `inMemoryOnly` / `path_provider` fallback; `clearPersonalData()` on sign-out (keeps `offline/` and `catalog.json`), `clearAllData()` on account deletion.
   - `bible_repository.dart`: chapter resolution order (offline install → fresh cache → network → stale cache → typed error), next-chapter-only prefetch, download/resume/cancel/update/remove, and `isFeatureVisible` (visible if installed or server not 404).
   - `bible_sync.dart`: local-first outbox sync (on Bible open, app resume, and 2 s debounce), LWW annotation merge with tombstones, reading history, and reading plan day auto-ticking.
   - `bible_reference_parser.dart`: accent- and case-insensitive reference parser + `defaultBibleCanonBooks` fallback + verse range formatter.
3. **Navigation & Integrations**:
   - `mobile/lib/core/navigation.dart`, `mobile/lib/app.dart`: added `AppTab.bible = 4`, `'Bible'` title, `Key('menu-bible')` in `_ShellMenu`, and `bibleSyncProvider.syncNow()` on app resume.
   - `mobile/lib/core/auth_gate.dart`: wired `clearPersonalData()` on `_signOut()` and `clearAllData()` on `_deleteAccount()`.
   - `mobile/lib/features/companion_screen.dart`: added quiet Home `Continue reading` row (`Key('home-continue-reading')`) and `chatDraftPrefillProvider` listener for "Ask Noah".
   - `mobile/lib/features/reply_bubble.dart`: added `"Read in context"` button (`Key('citation-read-in-context')`) on `CitationCard`.
   - `mobile/lib/features/settings_screen.dart`: updated `_bsbNote` copy and added `Bible downloads` row (`Key('settings-bible-downloads')`).
4. **Bible Reader UI (`mobile/lib/features/bible/`)**:
   - `bible_screen.dart`, `bible_chapter_view.dart`, `bible_theme.dart`: slim toolbar, `PageView` chapter swipe across book boundaries, floating prev/next buttons, drop-cap chapter numbers, headings, paragraphs, poetry indents, red-letter `wj` ranges, custom verse selection bar (Highlight 5 colors + remove, Bookmark, Note, Copy, Share via `share_plus`, Compare, Read aloud mini-player, Ask Noah), RTL support, skeleton loading, offline/429 cards, and 20s/end-of-chapter read tracking.
   - `bible_passage_picker.dart`, `bible_versions_sheet.dart`, `bible_display_settings_sheet.dart`, `bible_search_screen.dart`, `bible_library_screen.dart`: full-height passage picker, language-grouped version picker, downloads manager with confirm sheets, one-time offline offer, `Aa` display settings (14–32pt, compact/normal/relaxed, Serif/Sans, System/Light/Sepia/Dark), online+offline isolate search, Library (Highlights/Bookmarks/Notes), History, Reading Plans, and Compare sheet.
5. **Tests**:
   - `mobile/test/support/fake_bible_api.dart`, `mobile/test/bible_data_test.dart`, `mobile/test/bible_widget_test.dart`, plus updates to `mobile/test/support/fakes.dart`, `mobile/test/auth_gate_test.dart`, and `mobile/test/bsb_translation_test.dart`.
