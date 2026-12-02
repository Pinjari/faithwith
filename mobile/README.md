# Christian Companion Flutter beta

The live app uses Firebase Authentication and the deployed Cloudflare Worker for chat, voice notes, Bible photo study, daily devotional, Prayer Journal, and preferences. RevenueCat and remote avatar/audio storage are deferred. Both Android and iOS use the production app identifier `com.niyatway.biblecompanion`.

## Toolchain

The verified toolchain for this checkout is **Flutter 3.50.1 stable / Dart 3.14.0** (framework revision
`ae9b586f34a8443573f82ef57c3bf914a908cbf7`). No other Flutter version has been exercised here.

- The SDK used for verification is vendored at `mobile/.tooling/flutter`, which is git-ignored and holds macOS binaries
  only. From `mobile/`, invoke it as `./.tooling/flutter/bin/flutter` when `flutter` is not on `PATH`.
- `mobile/pubspec.lock` pins the environment floor: `dart: ">=3.13.0 <4.0.0"` and `flutter: ">=3.47.0"`. Any SDK below
  those floors cannot resolve this lockfile.
- `mobile/pubspec.yaml` declares `environment: sdk: '>=3.13.0 <4.0.0'` to match the lockfile. Keep the two in sync when
  the lockfile is regenerated.
- Verification on this toolchain in the 2026-11-23 beta-fix pass: `flutter analyze --no-pub` (no issues),
  `flutter test --no-pub` (36 local tests, all passed), and a debug Android APK built with `OFFLINE_PREVIEW=true`,
  installed and launched on a local emulator. Live device sign-in, authenticated Worker flows and iOS builds remain
  unverified here; the lead owns those gates.
- Do not run `flutter pub get` for documentation-only changes; run it (with network access) only after a dependency edit.

## Release builds and app size

- Build releases with `tool/build_release.sh ios` (App Store), `tool/build_release.sh android` (Google Play `.aab`) or `tool/build_release.sh apk` (one APK per CPU type, for direct installs). The script always leaves the `LIVE_CALL*` keys out, even when `.env.firebase-beta.json` has them for local Live Talk testing.
- Never hand testers or a store the universal `flutter build apk --release` output. It carries three CPU types (about 62 MB) while a phone needs one (about 24 MB). Google Play delivers only the right one from the `.aab`.
- Each release build writes Dart debug symbols to `mobile/symbols/<platform>-<version>/` (git-ignored). Keep a copy with each release's IPA or AAB. To read a Dart stack trace from that release, for example: `./.tooling/flutter/bin/flutter symbolize -i trace.txt -d symbols/ios-1.0.1+4/app.ios-arm64.symbols` (Android: `app.android-arm64.symbols`).
- The Live Talk voice previews are AAC `.m4a`; see [assets/voices/README.md](assets/voices/README.md).

## App icon and brand assets

- The app's launcher icon (Android adaptive & legacy `mipmap-*/ic_launcher*`, `drawable-nodpi/launch_icon.png`, iOS `AppIcon.appiconset`, and `LaunchImage.imageset`) and shared in-app `CompanionMark` (`lib/features/companion_mark.dart`, used across sign-in, fallback setup, onboarding welcome/ready, Home empty landing, Settings About, and Profile) come from the golden dove over open Scripture artwork (`../Assets/Gemini_Generated_Image_nh3b9ynh3b9ynh3b.webp`, compressed `2048x2048` WebP copy of `Gemini_Generated_Image_nh3b9ynh3b9ynh3b.png`, with the bundled `512x512` UI asset at `assets/brand/faith_with_icon.webp`).

## Prayer Journal and Photo Study behavior

- A prayer save keeps the dialog and both fields open until the Worker returns success. Network errors, timeouts and the
  free 10-prayer cap leave the draft editable so it can be retried.
- Each save attempt gets one idempotency key (`saveKey`) that is reused across retries of that save. The Worker stores at
  most one row per `(user, saveKey)`, so a lost response cannot create a duplicate; saving the same text again later is a
  separate entry by design. If the retry carries edited text under the same key, the Worker answers `409` instead of
  acknowledging the older entry: the dialog stays open with the edits, the message says the original save may already
  exist, and nothing is overwritten or duplicated.
- Bible Photo Study always shows the extracted (unverified) text with Retake/Choose another. A reference from OCR or the
  model is only a candidate: tap one or type a correction, then **Confirm passage**. Only a confirmed reference that
  resolves against the local labeled BSB source renders a Scripture card; otherwise the card is omitted and an
  unverified message is shown. Confirmation makes no provider call and consumes no media turn.

## Firebase Console and device setup

1. Open [Firebase Authentication](https://console.firebase.google.com/project/christiancompanion-erp/authentication/providers) and enable **Google** under **Sign-in method**. Choose a project support email and save. Leave Anonymous disabled.
2. In [Project settings → General](https://console.firebase.google.com/project/christiancompanion-erp/settings/general), add a new Android app with package name `com.niyatway.biblecompanion`. Add the SHA-1 and SHA-256 of both your release/upload keystore and any local debug key used to sign builds. For this computer’s debug key, retrieve both fingerprints with:

   ```sh
   keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android
   ```

   Download `google-services.json` after saving the fingerprints and enabling Google, and place it at `mobile/android/app/google-services.json` (git ignores it, and the build does not read it because the Google Services Gradle plugin is not applied). If Google sign-in is restricted to test users in Google Auth Platform, add your tester there.
3. For iOS, add an iOS app with bundle ID `com.niyatway.biblecompanion` in the same Firebase project (`christiancompanion-erp` — iOS Firebase setup is still pending), enable Google sign-in, and download `GoogleService-Info.plist` to `mobile/ios/Runner/GoogleService-Info.plist` (gitignored). In Xcode, choose your development team for Runner if a device build needs signing. Apple sign-in uses the same Firebase project and remains hidden until the Apple provider and the Runner **Sign in with Apple** capability are configured.
4. From `mobile/`, build the local configuration from the project-local config files (`android/app/google-services.json` and `ios/Runner/GoogleService-Info.plist`):

   ```sh
   python3 tool/configure_firebase_beta.py
   # Or explicitly / with iOS once ios/Runner/GoogleService-Info.plist is downloaded:
   python3 tool/configure_firebase_beta.py \
     --android android/app/google-services.json \
     --ios ios/Runner/GoogleService-Info.plist
   ```

   This writes ignored, local Dart defines and the iOS callback URL scheme. The app initializes Firebase with those options, so do not separately add the downloaded files to the app target. Pass `--apple` only after configuring Apple in Firebase and Xcode. Do not share sign-in credentials or tokens.
5. Connect a physical device or start an emulator/simulator, then run from `mobile/`:

   ```sh
   flutter pub get
   flutter devices
   flutter run --dart-define-from-file=.env.firebase-beta.json
   ```

   This workspace also has Flutter at `.tooling/flutter/bin/flutter`. Substitute that path for `flutter` if it is not installed globally. Sign in on the device, send a chat, record a short voice note, select a Bible photo, add and answer a prayer, save preferences, and sign out. Use an Android emulator image with Google Play or a physical Android device for Google sign-in.

For a preview without Firebase, run `flutter run --dart-define=OFFLINE_PREVIEW=true`. This mode uses fixtures and keeps edits only until restart.

### Email/Password access for QA and Google Play review

The release build targets Firebase project `faith-with-production` (the default `FIREBASE_PROJECT_ID` in `lib/core/auth_gate.dart` and `mobile/.env.firebase-beta.json`). The sign-in screen keeps **Continue with Apple** (iOS) and **Continue with Google** as primary choices and hides the email/password form behind a secondary **Login with credentials** button. In-app signup, password reset, and account linking are intentionally omitted.

1. **Enable the provider in `faith-with-production`:**
   - Open [Firebase Authentication → Sign-in method](https://console.firebase.google.com/project/faith-with-production/authentication/providers).
   - Enable **Email/Password** and save. Leave **Email link (passwordless sign-in)** disabled so sign-in never requires a one-time code.
   - Note: Keep project-wide user creation enabled so first-time Apple and Google sign-ins continue to work; the app omits email/password self-registration, password reset, and account linking from the UI.
2. **Manually provision separate QA and reviewer accounts:**
   - In **Firebase Authentication → Users → Add user**, create two separate accounts with distinct emails and strong unique passwords:
     - An **internal QA** account (use this account for destructive tests such as **Delete account**).
     - A dedicated **Google Play reviewer** account (reusable across review passes, with no one-time code or 2FA).
   - Never place real credentials in app source, git-tracked files, `.env` files, command logs, `HANDOFF.md`, or `MEMORY.md`. Store them only in your password manager and Play Console's **App access** fields.
   - Standard signed-in features (onboarding, Chat, Voice Note, Bible Photo Study, Daily Devotional, Prayer Journal, Profile, Sign out, and Account deletion) work for any `faith-with-production` account. If a submitted build enables `LIVE_CALL=true`, also ensure the reviewer UID is authorized in the Worker's `LIVE_CALL_PILOT_UIDS` secret (or ship with `LIVE_CALL=false` if Live Talk is not part of the release). Do not run destructive deletion tests on the active reviewer account before review finishes.
3. **Google Play Console → App access instructions:**
   - In Google Play Console → **App content → App access**, choose **All or some functionality is restricted**, add the provisioned reviewer email and password, and include these instructions:

     > Open the app and tap "Login with credentials" below the Google sign-in button. Enter the provided reviewer email and password, then tap "Sign in" to complete onboarding and access all app features. No one-time code or two-factor verification is required. This account may be reused across review passes.

### Try live text progress locally

From `backend/`, run `npm run db:migrate:local`, then
`npm run dev -- --local --ip 127.0.0.1 --port 8787`. Configure the local Worker with the same
`FIREBASE_PROJECT_ID` as the app and authorized development Gemini gateway credentials through
its ignored `.dev.vars`. The default `USE_RAG=false` runs without a Vectorize index.

From `mobile/`, bind the emulator loopback to that port and enable text progress for this build:

```sh
adb -s emulator-5554 reverse tcp:8787 tcp:8787
flutter run -d emulator-5554 --dart-define-from-file=.env.firebase-beta.json \
  --dart-define=WORKER_BASE_URL=http://127.0.0.1:8787 \
  --dart-define=STREAM_TEXT_CHAT=true
```

Sign in, send a message, and check that progress appears before the validated reply. Cancel a turn
while it is generating and verify the draft remains. The default app build still uses the JSON
response. The progress stream is for typed chat and the current voice-note flow still uses explicit Send.

### Try Live Talk

Live Talk is off by default on Android and iOS. Build with the feature flag, sign in with the
Worker's configured Live Talk pilot account, and tap the waveform button in Chat.

```sh
flutter run --dart-define-from-file=.env.firebase-beta.json \
  --dart-define=LIVE_CALL=true
```

iOS defaults to the Worker's direct session endpoint. Android defaults to the Worker relay.
Leaving the screen, backgrounding the app or signing out ends the call.

The legacy Firebase transport (`--dart-define=LIVE_CALL_TRANSPORT=firebase`) is available on Android
debug builds and requires Firebase AI Logic and a registered App Check debug token. See
[the prototype notes](../docs/10_LIVE_CALL_PROTOTYPE.md) for that setup and the audio test checklist.
