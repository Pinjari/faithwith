import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../features/companion_mark.dart';
import 'first_use_notice.dart';
import 'live_call/voice_continuity.dart';
import 'reply_language.dart';
import 'subscription.dart';
import 'worker_api.dart';

const _googleWebClient = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
const _googleIosClient = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

FirebaseOptions betaFirebaseOptions() {
  const project = String.fromEnvironment(
    'FIREBASE_PROJECT_ID',
    defaultValue: 'christiancompanion-erp',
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
        if (_googleWebClient.isEmpty ||
            (Platform.isIOS && _googleIosClient.isEmpty)) {
          throw StateError('Google OAuth client setup is required.');
        }
        final google = GoogleSignIn.instance;
        await (_googleInitialization ??= google.initialize(
          clientId: Platform.isIOS ? _googleIosClient : null,
          serverClientId: _googleWebClient,
        ));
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
          () => _error = 'Google sign-in failed. Check your beta setup.',
        );
      }
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Sign-in failed. Check your beta setup and try again.',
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
    await api.deleteAccount();
    await RevenueCatBillingClient().unbindUser();
    final current = widget.auth.currentUser;
    if (current != null) {
      try {
        await current.delete();
      } on FirebaseAuthException catch (e) {
        if (e.code != 'requires-recent-login') rethrow;
      }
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
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : () => _signIn(apple: false),
                  child: const Text('Continue with Google'),
                ),
                if (Platform.isIOS &&
                    const bool.fromEnvironment('ENABLE_APPLE_SIGN_IN'))
                  OutlinedButton(
                    onPressed: _busy ? null : () => _signIn(apple: true),
                    child: const Text('Continue with Apple'),
                  ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
                if (_error != null) Text(_error!, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
    },
  );
}
