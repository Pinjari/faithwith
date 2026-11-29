import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/auth_gate.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  _FakeFirebaseAuth([this.currentUser]);

  @override
  final User? currentUser;

  @override
  Stream<User?> authStateChanges() => Stream<User?>.value(currentUser);

  final revocationAttempts = <String>[];
  bool signedOut = false;

  @override
  Future<void> revokeTokenWithAuthorizationCode(
    String authorizationCode,
  ) async {
    revocationAttempts.add(authorizationCode);
    throw FirebaseAuthException(code: 'network-request-failed');
  }

  @override
  Future<void> signOut() async => signedOut = true;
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
  FirebaseAuth auth,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        onboardingStoreProvider.overrideWith(
          (ref) => InMemoryOnboardingStore(),
        ),
        onboardingPreferencesStoreProvider.overrideWith(
          (ref) => InMemoryOnboardingPreferencesStore(),
        ),
      ],
      child: MaterialApp(home: AuthGate(auth: auth)),
    ),
  );
  await tester.pump();
  return tester.widget<CompanionApp>(find.byType(CompanionApp));
}

void main() {
  const code = 'test-authorization-code';
  for (final (description, authorizationCode, expectedAttempts) in [
    ('the authorization code is missing', null, const <String>[]),
    ('the authorization code is blank', '  ', const <String>[]),
    ('token revocation fails', code, const [code]),
  ]) {
    testWidgets('Apple deletion continues when $description', (tester) async {
      final user = _AppleUser(authorizationCode);
      final auth = _FakeFirebaseAuth(user);
      final api = FakeWorkerApi();
      final app = await _pumpSignedInApp(tester, auth);

      await app.onDeleteAccount!(api);

      expect(auth.revocationAttempts, expectedAttempts);
      expect(api.deleteAccountCalled, isTrue);
      expect(user.deleted, isTrue);
      expect(auth.signedOut, isTrue);
    });
  }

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

    debugDefaultTargetPlatformOverride = null;
  });
}
