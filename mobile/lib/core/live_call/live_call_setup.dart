import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';

/// App Check bootstrap for the legacy Firebase Live Call prototype.
///
/// Firebase AI Logic requires App Check on every request. The app does not use
/// App Check anywhere else, so activation is scoped to `LIVE_CALL=true` and to
/// debug builds; nothing changes for the existing beta build.
///
/// The debug provider token must be registered once in the Firebase console
/// (*App Check -> Apps -> Manage debug tokens*). Either let the SDK print it to
/// logcat on the first run, or pass it explicitly:
///
/// ```
/// --dart-define=APP_CHECK_DEBUG_TOKEN=<token from the console>
/// ```
///
/// No token, prompt, transcript or audio is ever logged or stored here.
class LiveCallSetup {
  const LiveCallSetup._();

  static String? _problem;
  static bool _activated = false;

  static const _token = String.fromEnvironment('APP_CHECK_DEBUG_TOKEN');

  /// Content-free reason the call cannot start, or null when setup succeeded.
  static String? get problem => _problem;

  /// The prototype only plays audio through the Android channel, and streaming
  /// audio on another platform would connect and stay silent.
  static String? get platformProblem {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) return null;
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    return 'Live Call is an Android prototype. Spoken audio is not wired for '
        '$platform yet.';
  }

  /// Activates the App Check debug provider only for explicit Firebase mode.
  /// The server-owned path authenticates through the signed-in Worker API.
  static Future<void> activate() async {
    if (_activated) return;
    if (!const bool.fromEnvironment('LIVE_CALL')) return;
    if (const String.fromEnvironment(
          'LIVE_CALL_TRANSPORT',
          defaultValue: 'server',
        ) !=
        'firebase') {
      return;
    }
    if (!kDebugMode) {
      _problem =
          'Live Call is a debug-build prototype. Build it with '
          'flutter run (debug), not a release build.';
      return;
    }
    try {
      await FirebaseAppCheck.instance.activate(
        providerAndroid: AndroidDebugProvider(
          debugToken: _token.isEmpty ? null : _token,
        ),
        providerApple: const AppleDebugProvider(),
      );
      _activated = true;
      _problem = null;
    } on FirebaseException {
      _problem = _activateCopy;
    } catch (_) {
      _problem = _activateCopy;
    }
  }

  static const _activateCopy =
      'App Check could not be activated, so the live '
      'call cannot be authorized. Check the App Check debug token and the '
      'docs/10_LIVE_CALL_PROTOTYPE.md setup steps, then try again.';
}
