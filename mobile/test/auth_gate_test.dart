import 'dart:async';
import 'dart:io';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/auth_gate.dart';
import 'package:christian_companion_app/core/bible/bible_store.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_story_flow.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  _FakeFirebaseAuth([this._currentUser, this.failRevocation = true]);

  User? _currentUser;

  @override
  User? get currentUser => _currentUser;

  @override
  Stream<User?> authStateChanges() async* {
    yield _currentUser;
    yield* _authChanges.stream;
  }

  final _authChanges = StreamController<User?>.broadcast();
  final bool failRevocation;
  final revocationAttempts = <String>[];
  final signInAttempts = <(String, String)>[];
  Future<UserCredential> Function(String email, String password)? signInHandler;
  bool signedOut = false;

  @override
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    signInAttempts.add((email, password));
    if (signInHandler != null) {
      return signInHandler!(email, password);
    }
    final user = _PasswordUser(email: email);
    _currentUser = user;
    _authChanges.add(user);
    return _SimpleUserCredential(user);
  }

  @override
  Future<void> revokeTokenWithAuthorizationCode(
    String authorizationCode,
  ) async {
    revocationAttempts.add(authorizationCode);
    if (failRevocation) {
      throw FirebaseAuthException(code: 'network-request-failed');
    }
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
    _currentUser = null;
    _authChanges.add(null);
  }
}

class _SimpleUserCredential extends Fake implements UserCredential {
  _SimpleUserCredential(this.user);

  @override
  final User? user;
}

class _PasswordUserInfo extends Fake implements UserInfo {
  @override
  String get providerId => 'password';
}

class _PasswordUser extends Fake implements User {
  _PasswordUser({
    required this.email,
    this.uid = 'test-password-user',
    this.failReauthentication = false,
  });

  @override
  final String? email;
  @override
  final String uid;
  final bool failReauthentication;
  final reauthenticatedCredentials = <AuthCredential>[];
  bool deleted = false;

  @override
  List<UserInfo> get providerData => [_PasswordUserInfo()];

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async => null;

  @override
  Future<UserCredential> reauthenticateWithCredential(
    AuthCredential credential,
  ) async {
    reauthenticatedCredentials.add(credential);
    if (failReauthentication) {
      throw FirebaseAuthException(code: 'wrong-password');
    }
    return _SimpleUserCredential(this);
  }

  @override
  Future<void> delete() async => deleted = true;
}

class _AppleUserInfo extends Fake implements UserInfo {
  @override
  String get providerId => 'apple.com';
}

class _AppleUser extends Fake implements User {
  _AppleUser(this.authorizationCode, {this.failReauthentication = false});

  final String? authorizationCode;
  final bool failReauthentication;
  bool deleted = false;

  @override
  String get uid => 'test-apple-user';

  @override
  List<UserInfo> get providerData => [_AppleUserInfo()];

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async => null;

  @override
  Future<UserCredential> reauthenticateWithProvider(
    AuthProvider provider,
  ) async {
    expect(provider, isA<AppleAuthProvider>());
    if (failReauthentication) {
      throw FirebaseAuthException(code: 'network-request-failed');
    }
    return _AppleCredential(authorizationCode);
  }

  @override
  Future<void> delete() async => deleted = true;
}

class _AppleCredential extends Fake implements UserCredential {
  _AppleCredential(String? authorizationCode)
    : additionalUserInfo = _AppleAdditionalUserInfo(authorizationCode);

  @override
  final AdditionalUserInfo additionalUserInfo;
}

class _AppleAdditionalUserInfo extends Fake implements AdditionalUserInfo {
  _AppleAdditionalUserInfo(this.authorizationCode);

  @override
  final String? authorizationCode;
}

Future<CompanionApp> _pumpSignedInApp(
  WidgetTester tester,
  _FakeFirebaseAuth auth,
) async {
  addTearDown(auth._authChanges.close);
  await tester.pumpWidget(
    MaterialApp(
      home: AuthGate(
        auth: auth,
        onboardingStoreBuilder: (_) => InMemoryOnboardingStore(),
        onboardingPreferencesStoreBuilder: (_) =>
            InMemoryOnboardingPreferencesStore(),
        bibleStoreBuilder: () => FileBibleStore(inMemoryOnly: true),
      ),
    ),
  );
  await tester.pump();
  return tester.widget<CompanionApp>(find.byType(CompanionApp));
}

void main() {
  const code = 'test-authorization-code';
  final manualInstructions = find.text('Revoke Apple sign-in access');
  for (final (description, authorizationCode, expectedAttempts) in [
    ('the authorization code is missing', null, const <String>[]),
    ('the authorization code is blank', '  ', const <String>[]),
    ('token revocation fails', code, const [code]),
  ]) {
    testWidgets('Apple deletion shows manual steps when $description', (
      tester,
    ) async {
      final user = _AppleUser(authorizationCode);
      final auth = _FakeFirebaseAuth(user);
      final api = FakeWorkerApi();
      final app = await _pumpSignedInApp(tester, auth);

      await app.onDeleteAccount!(api);
      await tester.pumpAndSettle();

      expect(auth.revocationAttempts, expectedAttempts);
      expect(api.deleteAccountCalled, isTrue);
      expect(user.deleted, isTrue);
      expect(auth.signedOut, isTrue);
      expect(manualInstructions, findsOneWidget);
      expect(
        find.textContaining('Tap Delete, then Stop Using.'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(TextButton, 'Apple Support instructions'),
        findsOneWidget,
      );
    });
  }

  testWidgets('successful Apple revocation signs out without manual steps', (
    tester,
  ) async {
    final user = _AppleUser(code);
    final auth = _FakeFirebaseAuth(user, false);
    final api = FakeWorkerApi();
    final app = await _pumpSignedInApp(tester, auth);

    await app.onDeleteAccount!(api);
    await tester.pumpAndSettle();

    expect(auth.revocationAttempts, [code]);
    expect(api.deleteAccountCalled, isTrue);
    expect(user.deleted, isTrue);
    expect(auth.signedOut, isTrue);
    expect(find.byType(CompanionApp), findsNothing);
    expect(manualInstructions, findsNothing);
  });

  testWidgets('Apple deletion stops when reauthentication fails', (
    tester,
  ) async {
    final user = _AppleUser(code, failReauthentication: true);
    final auth = _FakeFirebaseAuth(user);
    final api = FakeWorkerApi();
    final app = await _pumpSignedInApp(tester, auth);

    await expectLater(
      app.onDeleteAccount!(api),
      throwsA(isA<AccountDeleteReauthException>()),
    );

    expect(auth.revocationAttempts, isEmpty);
    expect(api.deleteAccountCalled, isFalse);
    expect(user.deleted, isFalse);
    expect(auth.signedOut, isFalse);
    expect(manualInstructions, findsNothing);
  });

  testWidgets(
    'sign-in screen on iOS shows Apple first with matching dimensions and legal text',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await tester.pumpWidget(
        MaterialApp(
          theme: CompanionTheme.light(),
          home: AuthGate(auth: _FakeFirebaseAuth()),
        ),
      );
      await tester.pumpAndSettle();

      final appleButton = find.byKey(const Key('sign-in-apple'));
      final googleButton = find.byKey(const Key('sign-in-google'));
      expect(appleButton, findsOneWidget);
      expect(googleButton, findsOneWidget);
      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.byIcon(Icons.apple), findsOneWidget);

      // Apple button must appear before Google button on iOS.
      expect(
        tester.getTopLeft(appleButton).dy,
        lessThan(tester.getTopLeft(googleButton).dy),
      );

      final appleSize = tester.getSize(appleButton);
      final googleSize = tester.getSize(googleButton);
      expect(appleSize.width, equals(googleSize.width));
      expect(appleSize.width, lessThanOrEqualTo(320));
      expect(appleSize.height, equals(googleSize.height));
      expect(appleSize.height, greaterThanOrEqualTo(48));

      final appleStyle = tester.widget<FilledButton>(appleButton).style;
      expect(appleStyle?.backgroundColor?.resolve({}), Colors.black);
      expect(appleStyle?.foregroundColor?.resolve({}), Colors.white);

      expect(
        find.textContaining(
          'By continuing you agree to our Terms of Use and Privacy Policy',
          findRichText: true,
        ),
        findsOneWidget,
      );

      // Verify dark mode flips Apple button colors to white background / black text.
      await tester.pumpWidget(
        MaterialApp(
          theme: CompanionTheme.dark(),
          home: AuthGate(auth: _FakeFirebaseAuth()),
        ),
      );
      await tester.pumpAndSettle();

      final darkAppleStyle = tester.widget<FilledButton>(appleButton).style;
      expect(darkAppleStyle?.backgroundColor?.resolve({}), Colors.white);
      expect(darkAppleStyle?.foregroundColor?.resolve({}), Colors.black);

      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('sign-in screen on Android hides Continue with Apple', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(
      MaterialApp(
        theme: CompanionTheme.light(),
        home: AuthGate(auth: _FakeFirebaseAuth()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Continue with Apple'), findsNothing);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Login with credentials'), findsOneWidget);
    expect(find.byKey(const Key('credentials-email')), findsNothing);
    expect(find.byKey(const Key('credentials-password')), findsNothing);

    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> pumpAuthGate(
    WidgetTester tester,
    _FakeFirebaseAuth auth, {
    bool onboardingCompleted = false,
    OnboardingStore Function(String uid)? onboardingStoreBuilder,
    OnboardingPreferencesStore Function(String uid)?
    onboardingPreferencesStoreBuilder,
  }) async {
    addTearDown(auth._authChanges.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: CompanionTheme.light(),
        home: AuthGate(
          auth: auth,
          onboardingStoreBuilder:
              onboardingStoreBuilder ??
              (_) => InMemoryOnboardingStore(completed: onboardingCompleted),
          onboardingPreferencesStoreBuilder:
              onboardingPreferencesStoreBuilder ??
              (_) => InMemoryOnboardingPreferencesStore(),
          bibleStoreBuilder: () => FileBibleStore(inMemoryOnly: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'credentials form stays hidden until tapped, masks password, omits signup/reset, and returns to choices',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final auth = _FakeFirebaseAuth();
      await pumpAuthGate(tester, auth);

      expect(find.byKey(const Key('sign-in-apple')), findsOneWidget);
      expect(find.byKey(const Key('sign-in-google')), findsOneWidget);
      expect(find.byKey(const Key('sign-in-credentials')), findsOneWidget);
      expect(find.byKey(const Key('credentials-email')), findsNothing);
      expect(find.byKey(const Key('credentials-password')), findsNothing);

      await tester.tap(find.byKey(const Key('sign-in-credentials')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sign-in-apple')), findsNothing);
      expect(find.byKey(const Key('sign-in-google')), findsNothing);
      expect(find.byKey(const Key('credentials-email')), findsOneWidget);
      expect(find.byKey(const Key('credentials-password')), findsOneWidget);
      expect(find.byKey(const Key('credentials-submit')), findsOneWidget);
      expect(find.byKey(const Key('credentials-back')), findsOneWidget);

      final passwordField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('credentials-password')),
          matching: find.byType(TextField),
        ),
      );
      expect(passwordField.obscureText, isTrue);

      expect(find.textContaining('Sign up'), findsNothing);
      expect(find.textContaining('Create account'), findsNothing);
      expect(find.textContaining('Forgot'), findsNothing);
      expect(find.textContaining('Reset'), findsNothing);

      await tester.tap(find.byKey(const Key('credentials-back')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sign-in-apple')), findsOneWidget);
      expect(find.byKey(const Key('sign-in-google')), findsOneWidget);
      expect(find.byKey(const Key('sign-in-credentials')), findsOneWidget);
      expect(find.byKey(const Key('credentials-email')), findsNothing);
    },
  );

  testWidgets('credentials form validates email and requires nonempty password', (
    tester,
  ) async {
    final auth = _FakeFirebaseAuth();
    await pumpAuthGate(tester, auth);

    await tester.tap(find.byKey(const Key('sign-in-credentials')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('credentials-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Enter your email address.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsOneWidget);
    expect(auth.signInAttempts, isEmpty);

    await tester.enterText(
      find.byKey(const Key('credentials-email')),
      'not-an-email',
    );
    await tester.enterText(
      find.byKey(const Key('credentials-password')),
      'secret',
    );
    await tester.tap(find.byKey(const Key('credentials-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsNothing);
    expect(auth.signInAttempts, isEmpty);

    await tester.enterText(
      find.byKey(const Key('credentials-email')),
      'qa@example.com',
    );
    await tester.enterText(find.byKey(const Key('credentials-password')), '');
    await tester.tap(find.byKey(const Key('credentials-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid email address.'), findsNothing);
    expect(find.text('Enter your password.'), findsOneWidget);
    expect(auth.signInAttempts, isEmpty);
  });

  testWidgets(
    'successful credential sign-in prevents duplicate submissions and routes through onboarding',
    (tester) async {
      final completer = Completer<UserCredential>();
      final auth = _FakeFirebaseAuth();
      auth.signInHandler = (email, password) => completer.future;

      await pumpAuthGate(tester, auth, onboardingCompleted: false);

      await tester.tap(find.byKey(const Key('sign-in-credentials')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('credentials-email')),
        '  reviewer@example.com  ',
      );
      await tester.enterText(
        find.byKey(const Key('credentials-password')),
        'reviewer-secret',
      );

      await tester.tap(find.byKey(const Key('credentials-submit')));
      await tester.pump();
      expect(auth.signInAttempts, [('reviewer@example.com', 'reviewer-secret')]);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // Duplicate tap while in flight is ignored.
      await tester.tap(find.byKey(const Key('credentials-submit')));
      await tester.pump();
      expect(auth.signInAttempts, hasLength(1));

      final user = _PasswordUser(email: 'reviewer@example.com');
      auth._currentUser = user;
      auth._authChanges.add(user);
      completer.complete(_SimpleUserCredential(user));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(CompanionApp), findsOneWidget);
      expect(find.byType(OnboardingStoryFlow), findsOneWidget);

      // Sign-out returns to the original sign-in choices.
      final app = tester.widget<CompanionApp>(find.byType(CompanionApp));
      await app.onSignOut!();
      await tester.pumpAndSettle();

      expect(auth.signedOut, isTrue);
      expect(find.byKey(const Key('sign-in-google')), findsOneWidget);
      expect(find.byKey(const Key('sign-in-credentials')), findsOneWidget);
      expect(find.byKey(const Key('credentials-email')), findsNothing);
    },
  );

  for (final code in ['user-not-found', 'wrong-password', 'invalid-credential']) {
    testWidgets(
      'invalid credentials ($code) shows generic error without revealing email existence',
      (tester) async {
        final auth = _FakeFirebaseAuth()
          ..signInHandler = (_, _) =>
              Future<UserCredential>.error(FirebaseAuthException(code: code));
        await pumpAuthGate(tester, auth);

        await tester.tap(find.byKey(const Key('sign-in-credentials')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('credentials-email')),
          'qa@example.com',
        );
        await tester.enterText(
          find.byKey(const Key('credentials-password')),
          'wrong-pass',
        );
        await tester.tap(find.byKey(const Key('credentials-submit')));
        await tester.pumpAndSettle();

        expect(
          find.text('Invalid email or password. Please try again.'),
          findsOneWidget,
        );
        expect(find.byType(CompanionApp), findsNothing);
      },
    );
  }

  testWidgets(
    'password account deletion reauthenticates before deleting Worker or Firebase user',
    (tester) async {
      final user = _PasswordUser(email: 'qa@example.com');
      final auth = _FakeFirebaseAuth(user);
      final api = FakeWorkerApi();
      final app = await _pumpSignedInApp(tester, auth);

      final deleteFuture = app.onDeleteAccount!(api);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Confirm your password'), findsOneWidget);
      expect(api.deleteAccountCalled, isFalse);
      expect(user.deleted, isFalse);

      await tester.enterText(
        find.byKey(const Key('delete-reauth-password')),
        'qa-password',
      );
      await tester.tap(find.byKey(const Key('delete-reauth-confirm')));
      await deleteFuture;
      await tester.pumpAndSettle();

      expect(user.reauthenticatedCredentials, hasLength(1));
      expect(api.deleteAccountCalled, isTrue);
      expect(user.deleted, isTrue);
      expect(auth.signedOut, isTrue);
      expect(find.byType(CompanionApp), findsNothing);
    },
  );

  testWidgets(
    'password account deletion aborts before destructive calls when reauthentication fails or is cancelled',
    (tester) async {
      final user = _PasswordUser(
        email: 'qa@example.com',
        failReauthentication: true,
      );
      final auth = _FakeFirebaseAuth(user);
      final api = FakeWorkerApi();
      final app = await _pumpSignedInApp(tester, auth);

      final failedDeleteExpectation = expectLater(
        app.onDeleteAccount!(api),
        throwsA(isA<AccountDeleteReauthException>()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(
        find.byKey(const Key('delete-reauth-password')),
        'wrong-pass',
      );
      await tester.tap(find.byKey(const Key('delete-reauth-confirm')));
      await failedDeleteExpectation;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(api.deleteAccountCalled, isFalse);
      expect(user.deleted, isFalse);
      expect(auth.signedOut, isFalse);

      final cancelledDeleteExpectation = expectLater(
        app.onDeleteAccount!(api),
        throwsA(isA<AccountDeleteReauthException>()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('delete-reauth-cancel')));
      await cancelledDeleteExpectation;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(api.deleteAccountCalled, isFalse);
      expect(user.deleted, isFalse);
      expect(auth.signedOut, isFalse);
    },
  );

  testWidgets(
    'new credential login still enters onboarding even when prior global or other-UID markers exist',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('auth-gate-onboarding-');
      addTearDown(() => dir.deleteSync(recursive: true));

      // Simulate prior global and another user's completion files on the device.
      File('${dir.path}/onboarding_complete').writeAsStringSync('done');
      File('${dir.path}/first_use_notice_seen').writeAsStringSync('seen');
      File('${dir.path}/onboarding_complete_uid-alpha').writeAsStringSync('done');
      File('${dir.path}/chat_privacy_v2_uid-legacy').writeAsStringSync('seen');

      final auth = _FakeFirebaseAuth()
        ..signInHandler = (email, _) async {
          final uid = switch (email) {
            'new@example.com' => 'uid-new',
            'alpha@example.com' => 'uid-alpha',
            _ => 'uid-legacy',
          };
          final user = _PasswordUser(email: email, uid: uid);
          return _SimpleUserCredential(user);
        };

      await pumpAuthGate(
        tester,
        auth,
        onboardingStoreBuilder: (uid) {
          final encoded = Uri.encodeComponent(uid);
          return FileOnboardingStore(
            fileName: 'onboarding_complete_$encoded',
            newAccountOfferFileName: 'new_account_offer_pending_$encoded',
            legacyMarkerNames: ['chat_privacy_v2_$encoded'],
            directory: () async => dir,
          );
        },
      );

      // 1. Fresh account enters OnboardingStoryFlow instead of jumping inside app.
      await tester.tap(find.byKey(const Key('sign-in-credentials')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('credentials-email')),
        'new@example.com',
      );
      await tester.enterText(
        find.byKey(const Key('credentials-password')),
        'pass123',
      );
      await tester.tap(find.byKey(const Key('credentials-submit')));
      await tester.pump();
      // Propagate authStateChanges manually like _FakeFirebaseAuth default.
      final newUser = _PasswordUser(email: 'new@example.com', uid: 'uid-new');
      auth._currentUser = newUser;
      auth._authChanges.add(newUser);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(OnboardingStoryFlow), findsOneWidget);
      expect(find.byKey(const Key('home-greeting')), findsNothing);

      // Skipping onboarding writes only this UID's markers, then reaches Home.
      await tester.tap(find.byKey(const Key('onboarding-skip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(OnboardingStoryFlow), findsNothing);
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(
        File('${dir.path}/onboarding_complete_uid-new').existsSync(),
        isTrue,
      );
      expect(
        File('${dir.path}/new_account_offer_pending_uid-new').existsSync(),
        isTrue,
      );

      // 2. Returning user with completed per-UID onboarding lands directly in app.
      final app = tester.widget<CompanionApp>(find.byType(CompanionApp));
      await app.onSignOut!();
      await tester.pumpAndSettle();

      final alphaUser = _PasswordUser(
        email: 'alpha@example.com',
        uid: 'uid-alpha',
      );
      auth._currentUser = alphaUser;
      auth._authChanges.add(alphaUser);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(OnboardingStoryFlow), findsNothing);
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);

      // 3. Legacy per-UID chat user migrates without re-running onboarding.
      final app2 = tester.widget<CompanionApp>(find.byType(CompanionApp));
      await app2.onSignOut!();
      await tester.pumpAndSettle();

      final legacyUser = _PasswordUser(
        email: 'legacy@example.com',
        uid: 'uid-legacy',
      );
      auth._currentUser = legacyUser;
      auth._authChanges.add(legacyUser);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(OnboardingStoryFlow), findsNothing);
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(
        File('${dir.path}/onboarding_complete_uid-legacy').existsSync(),
        isTrue,
      );

      // Drain bounded path_provider lookup timers created by CompanionScreen stores.
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
