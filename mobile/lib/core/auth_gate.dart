import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform, kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../features/companion_mark.dart';
import 'first_use_notice.dart';
import 'live_call/voice_continuity.dart';
import 'reply_language.dart';
import 'subscription.dart';
import 'worker_api.dart';

const _googleWebClient = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
const _googleIosClient = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');
const _enableAppleSignIn = bool.fromEnvironment(
  'ENABLE_APPLE_SIGN_IN',
  defaultValue: true,
);

FirebaseOptions betaFirebaseOptions() {
  const project = String.fromEnvironment(
    'FIREBASE_PROJECT_ID',
    defaultValue: 'faith-with-production',
  );
  const sender = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  final apiKey = Platform.isIOS
      ? const String.fromEnvironment('FIREBASE_IOS_API_KEY')
      : const String.fromEnvironment('FIREBASE_ANDROID_API_KEY');
  final appId = Platform.isIOS
      ? const String.fromEnvironment('FIREBASE_IOS_APP_ID')
      : const String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
  if ((!Platform.isAndroid && !Platform.isIOS) ||
      [project, sender, apiKey, appId].any((v) => v.isEmpty)) {
    throw StateError('Missing platform Firebase configuration.');
  }
  return FirebaseOptions(
    apiKey: apiKey,
    appId: appId,
    messagingSenderId: sender,
    projectId: project,
    iosBundleId: Platform.isIOS
        ? const String.fromEnvironment(
            'FIREBASE_IOS_BUNDLE_ID',
            defaultValue: 'com.niyatway.biblecompanion',
          )
        : null,
  );
}

class AuthGate extends StatefulWidget {
  const AuthGate({required this.auth, super.key});
  final FirebaseAuth auth;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final _authStates = widget.auth.authStateChanges();
  Future<void>? _googleInitialization;
  bool _busy = false;
  String? _error;

  late final TapGestureRecognizer _termsRecognizer = TapGestureRecognizer()
    ..onTap = () => _openExternalUrl(companionTermsUrl);
  late final TapGestureRecognizer _privacyRecognizer = TapGestureRecognizer()
    ..onTap = () => _openExternalUrl(companionPrivacyUrl);

  @override
  void dispose() {
    _termsRecognizer.dispose();
    _privacyRecognizer.dispose();
    super.dispose();
  }

  Future<void> _openExternalUrl(String url) async {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<GoogleSignIn> _ensureGoogleInitialized() async {
    if (_googleWebClient.isEmpty ||
        (Platform.isIOS && _googleIosClient.isEmpty)) {
      throw StateError('Google OAuth client setup is required.');
    }
    final google = GoogleSignIn.instance;
    await (_googleInitialization ??= google.initialize(
      clientId: Platform.isIOS ? _googleIosClient : null,
      serverClientId: _googleWebClient,
    ));
    return google;
  }

  Future<void> _signIn({required bool apple}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (apple) {
        await widget.auth.signInWithProvider(AppleAuthProvider());
      } else {
        final google = await _ensureGoogleInitialized();
        final account = await google.authenticate();
        final token = account.authentication.idToken;
        if (token == null) throw StateError('Google returned no ID token.');
        await widget.auth.signInWithCredential(
          GoogleAuthProvider.credential(idToken: token),
        );
      }
    } on GoogleSignInException catch (error) {
      if (mounted && error.code != GoogleSignInExceptionCode.canceled) {
        setState(
          () => _error = "Google sign-in didn't finish. Please try again.",
        );
      }
    } catch (_) {
      if (mounted)
        setState(
          () => _error = "Sign-in didn't finish. Please try again.",
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    await RevenueCatBillingClient().unbindUser();
    await widget.auth.signOut();
    if (_googleInitialization != null) {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
    }
  }

  Future<void> _deleteAccount(WorkerApi api) async {
    final current = widget.auth.currentUser;
    String? appleAuthCode;
    if (current != null) {
      final providers = current.providerData
          .map((info) => info.providerId)
          .toSet();
      try {
        if (providers.contains('apple.com')) {
          final cred = await current.reauthenticateWithProvider(
            AppleAuthProvider(),
          );
          appleAuthCode = cred.additionalUserInfo?.authorizationCode;
        } else if (providers.contains('google.com')) {
          final google = await _ensureGoogleInitialized();
          final account = await google.authenticate();
          final token = account.authentication.idToken;
          if (token == null) {
            throw const AccountDeleteReauthException();
          }
          await current.reauthenticateWithCredential(
            GoogleAuthProvider.credential(idToken: token),
          );
        }
      } on AccountDeleteReauthException {
        rethrow;
      } catch (_) {
        throw const AccountDeleteReauthException();
      }
    }

    await api.deleteAccount();

    if (appleAuthCode != null && appleAuthCode.trim().isNotEmpty) {
      try {
        await widget.auth.revokeTokenWithAuthorizationCode(appleAuthCode);
      } catch (error) {
        if (kDebugMode) debugPrint('Apple token revocation failed: $error');
      }
    }

    if (current != null) {
      await current.delete();
    }
    await _signOut();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<User?>(
    stream: _authStates,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      final user = snapshot.data;
      if (user != null) {
        return ProviderScope(
          key: ValueKey(user.uid),
          overrides: [
            currentUidProvider.overrideWith((ref) => user.uid),
            selectedReplyLanguageProvider.overrideWith((ref) => null),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => FileFirstUseNoticeStore(
                fileName: 'chat_privacy_v2_${Uri.encodeComponent(user.uid)}',
              ),
            ),
            // Consent is scoped to this account too. The ProviderScope key
            // already drops every in-memory offer on sign-out or account
            // switch, so another account can never read the previous one.
            voiceContinuityStoreProvider.overrideWith(
              (ref) => FileVoiceContinuityStore(
                fileName: 'voice_continuity_${Uri.encodeComponent(user.uid)}',
              ),
            ),
            workerApiProvider.overrideWith((ref) {
              final dio = WorkerApi.createClient();
              ref.onDispose(() => dio.close(force: true));
              return WorkerApi(
                dio,
                () => widget.auth.currentUser?.uid == user.uid
                    ? user.getIdToken()
                    : Future<String?>.value(),
              );
            }),
          ],
          child: CompanionApp(
            onSignOut: _signOut,
            onDeleteAccount: _deleteAccount,
          ),
        );
      }
      final showApple =
          defaultTargetPlatform == TargetPlatform.iOS && _enableAppleSignIn;
      final theme = Theme.of(context);
      final isDark = theme.brightness == Brightness.dark;
      return Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CompanionMark(size: 88, rounded: true),
                const SizedBox(height: 16),
                Text(
                  'Faith With',
                  style: theme.textTheme.headlineMedium,
                ),
                const SizedBox(height: 20),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showApple) ...[
                        FilledButton.icon(
                          key: const Key('sign-in-apple'),
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                isDark ? Colors.white : Colors.black,
                            foregroundColor:
                                isDark ? Colors.black : Colors.white,
                            minimumSize: const Size.fromHeight(48),
                          ),
                          onPressed: _busy ? null : () => _signIn(apple: true),
                          icon: const Icon(Icons.apple, size: 22),
                          label: const Text('Continue with Apple'),
                        ),
                        const SizedBox(height: 12),
                      ],
                      OutlinedButton(
                        key: const Key('sign-in-google'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                        onPressed: _busy ? null : () => _signIn(apple: false),
                        child: const Text('Continue with Google'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Text.rich(
                    TextSpan(
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      children: [
                        const TextSpan(text: 'By continuing you agree to our '),
                        TextSpan(
                          text: 'Terms of Use',
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            decoration: TextDecoration.underline,
                          ),
                          recognizer: _termsRecognizer,
                        ),
                        const TextSpan(text: ' and '),
                        TextSpan(
                          text: 'Privacy Policy',
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            decoration: TextDecoration.underline,
                          ),
                          recognizer: _privacyRecognizer,
                        ),
                      ],
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, textAlign: TextAlign.center),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
