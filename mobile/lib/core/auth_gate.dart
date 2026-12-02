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
import 'bible/bible_store.dart';
import 'credits_intro.dart';
import 'first_use_notice.dart';
import 'live_call/voice_continuity.dart';
import 'onboarding.dart';
import 'onboarding_preferences.dart';
import 'reply_language.dart';
import 'subscription.dart';
import 'worker_api.dart';

const _googleWebClient = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
const _googleIosClient = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');
const _enableAppleSignIn = bool.fromEnvironment(
  'ENABLE_APPLE_SIGN_IN',
  defaultValue: true,
);
const _appleRevocationHelpUrl = 'https://support.apple.com/en-us/102571';
final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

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
  const AuthGate({
    required this.auth,
    this.onboardingStoreBuilder,
    this.onboardingPreferencesStoreBuilder,
    this.bibleStoreBuilder,
    super.key,
  });

  final FirebaseAuth auth;
  final OnboardingStore Function(String uid)? onboardingStoreBuilder;
  final OnboardingPreferencesStore Function(String uid)?
  onboardingPreferencesStoreBuilder;
  final BibleStore Function()? bibleStoreBuilder;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final _authStates = widget.auth.authStateChanges();
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  Future<void>? _googleInitialization;
  bool _busy = false;
  bool _showCredentialsForm = false;
  bool _needsManualAppleRevocation = false;
  String? _error;

  late final TapGestureRecognizer _termsRecognizer = TapGestureRecognizer()
    ..onTap = () => _openExternalUrl(companionTermsUrl);
  late final TapGestureRecognizer _privacyRecognizer = TapGestureRecognizer()
    ..onTap = () => _openExternalUrl(companionPrivacyUrl);

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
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
      _needsManualAppleRevocation = false;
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

  void _openCredentialsForm() {
    if (_busy) return;
    setState(() {
      _showCredentialsForm = true;
      _error = null;
    });
  }

  void _closeCredentialsForm() {
    if (_busy) return;
    _passwordController.clear();
    setState(() {
      _showCredentialsForm = false;
      _error = null;
    });
  }

  Future<void> _signInWithCredentials() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      _needsManualAppleRevocation = false;
      _showCredentialsForm = false;
      _emailController.clear();
      _passwordController.clear();
    } on FirebaseAuthException catch (error) {
      if (mounted) {
        setState(() => _error = _credentialErrorMessage(error.code));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = "Sign-in didn't finish. Please try again.");
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _credentialErrorMessage(String code) => switch (code) {
    'invalid-credential' ||
    'wrong-password' ||
    'user-not-found' ||
    'invalid-email' ||
    'user-disabled' ||
    'INVALID_LOGIN_CREDENTIALS' =>
      'Invalid email or password. Please try again.',
    'too-many-requests' =>
      'Too many sign-in attempts. Please wait a moment and try again.',
    'network-request-failed' =>
      'Network error. Check your connection and try again.',
    _ => "Sign-in didn't finish. Please try again.",
  };

  Future<String?> _promptPasswordForDeletion(String email) {
    if (!mounted) return Future<String?>.value();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PasswordReauthDialog(email: email),
    );
  }

  Future<void> _signOut() async {
    await RevenueCatBillingClient().unbindUser();
    await (widget.bibleStoreBuilder?.call() ?? FileBibleStore())
        .clearPersonalData();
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
    var needsManualAppleRevocation = false;
    if (current != null) {
      final providers = current.providerData
          .map((info) => info.providerId)
          .toSet();
      try {
        if (providers.contains('apple.com')) {
          needsManualAppleRevocation = true;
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
        } else if (providers.contains('password')) {
          final email = current.email?.trim();
          if (email == null || email.isEmpty) {
            throw const AccountDeleteReauthException();
          }
          final password = await _promptPasswordForDeletion(email);
          if (password == null || password.isEmpty) {
            throw const AccountDeleteReauthException();
          }
          await current.reauthenticateWithCredential(
            EmailAuthProvider.credential(email: email, password: password),
          );
        }
      } on AccountDeleteReauthException {
        rethrow;
      } catch (_) {
        throw const AccountDeleteReauthException();
      }
    }

    await api.deleteAccount();
    await (widget.bibleStoreBuilder?.call() ?? FileBibleStore()).clearAllData();

    if (appleAuthCode != null && appleAuthCode.trim().isNotEmpty) {
      try {
        await widget.auth.revokeTokenWithAuthorizationCode(appleAuthCode);
        needsManualAppleRevocation = false;
      } catch (_) {
        if (kDebugMode) debugPrint('Apple token revocation failed.');
      }
    }

    if (current != null) {
      await current.delete();
    }
    if (mounted && needsManualAppleRevocation) {
      setState(() => _needsManualAppleRevocation = true);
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
        final encodedUid = Uri.encodeComponent(user.uid);
        return ProviderScope(
          key: ValueKey(user.uid),
          overrides: [
            currentUidProvider.overrideWith((ref) => user.uid),
            selectedReplyLanguageProvider.overrideWith((ref) => null),
            onboardingStoreProvider.overrideWith(
              (ref) =>
                  widget.onboardingStoreBuilder?.call(user.uid) ??
                  FileOnboardingStore(
                    fileName: 'onboarding_complete_$encodedUid',
                    newAccountOfferFileName:
                        'new_account_offer_pending_$encodedUid',
                    legacyMarkerNames: ['chat_privacy_v2_$encodedUid'],
                  ),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) =>
                  widget.onboardingPreferencesStoreBuilder?.call(user.uid) ??
                  FileOnboardingPreferencesStore(
                    fileName: 'onboarding_preferences_$encodedUid.json',
                  ),
            ),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => FileFirstUseNoticeStore(
                fileName: 'chat_privacy_v2_$encodedUid',
              ),
            ),
            creditsIntroStoreProvider.overrideWith(
              (ref) => FileCreditsIntroStore(
                fileName: 'credits_intro_seen_$encodedUid',
              ),
            ),
            // Consent is scoped to this account too. The ProviderScope key
            // already drops every in-memory offer on sign-out or account
            // switch, so another account can never read the previous one.
            voiceContinuityStoreProvider.overrideWith(
              (ref) => FileVoiceContinuityStore(
                fileName: 'voice_continuity_$encodedUid',
              ),
            ),
            if (widget.bibleStoreBuilder != null)
              bibleStoreProvider.overrideWith(
                (ref) => widget.bibleStoreBuilder!(),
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
                if (_needsManualAppleRevocation)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                'Revoke Apple sign-in access',
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Your Faith With account was deleted. To remove '
                              'Apple sign-in access, open Settings, tap your '
                              'name, then tap Sign in with Apple and Faith With. '
                              'Tap Delete, then Stop Using.',
                            ),
                            TextButton(
                              onPressed: () =>
                                  _openExternalUrl(_appleRevocationHelpUrl),
                              child: const Text('Apple Support instructions'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: _showCredentialsForm
                      ? Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextFormField(
                                key: const Key('credentials-email'),
                                controller: _emailController,
                                enabled: !_busy,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                autocorrect: false,
                                enableSuggestions: false,
                                autofillHints: const [AutofillHints.email],
                                decoration: const InputDecoration(
                                  labelText: 'Email',
                                ),
                                validator: _validateEmail,
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                key: const Key('credentials-password'),
                                controller: _passwordController,
                                enabled: !_busy,
                                obscureText: true,
                                textInputAction: TextInputAction.done,
                                autocorrect: false,
                                enableSuggestions: false,
                                autofillHints: const [AutofillHints.password],
                                decoration: const InputDecoration(
                                  labelText: 'Password',
                                ),
                                validator: _validatePassword,
                                onFieldSubmitted: (_) =>
                                    _signInWithCredentials(),
                              ),
                              const SizedBox(height: 16),
                              FilledButton(
                                key: const Key('credentials-submit'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                ),
                                onPressed: _busy
                                    ? null
                                    : _signInWithCredentials,
                                child: const Text('Sign in'),
                              ),
                              const SizedBox(height: 8),
                              TextButton(
                                key: const Key('credentials-back'),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size.fromHeight(44),
                                ),
                                onPressed: _busy
                                    ? null
                                    : _closeCredentialsForm,
                                child: const Text('Back to sign-in options'),
                              ),
                            ],
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (showApple) ...[
                              FilledButton.icon(
                                key: const Key('sign-in-apple'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: isDark
                                      ? Colors.white
                                      : Colors.black,
                                  foregroundColor: isDark
                                      ? Colors.black
                                      : Colors.white,
                                  minimumSize: const Size.fromHeight(48),
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => _signIn(apple: true),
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
                              onPressed: _busy
                                  ? null
                                  : () => _signIn(apple: false),
                              child: const Text('Continue with Google'),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              key: const Key('sign-in-credentials'),
                              style: TextButton.styleFrom(
                                minimumSize: const Size.fromHeight(44),
                              ),
                              onPressed: _busy ? null : _openCredentialsForm,
                              child: const Text('Login with credentials'),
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
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(_error!, textAlign: TextAlign.center),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

String? _validateEmail(String? value) {
  final trimmed = value?.trim() ?? '';
  if (trimmed.isEmpty) return 'Enter your email address.';
  if (!_emailPattern.hasMatch(trimmed)) return 'Enter a valid email address.';
  return null;
}

String? _validatePassword(String? value) {
  if (value == null || value.isEmpty) return 'Enter your password.';
  return null;
}

class _PasswordReauthDialog extends StatefulWidget {
  const _PasswordReauthDialog({required this.email});

  final String email;

  @override
  State<_PasswordReauthDialog> createState() => _PasswordReauthDialogState();
}

class _PasswordReauthDialogState extends State<_PasswordReauthDialog> {
  final _formKey = GlobalKey<FormState>();
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() ?? false) {
      Navigator.of(context).pop(_controller.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Confirm your password'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the password for ${widget.email} to delete your account.',
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const Key('delete-reauth-password'),
              controller: _controller,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.password],
              decoration: const InputDecoration(labelText: 'Password'),
              validator: _validatePassword,
              onFieldSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('delete-reauth-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('delete-reauth-confirm'),
          onPressed: _submit,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
