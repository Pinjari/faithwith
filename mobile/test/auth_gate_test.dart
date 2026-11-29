import 'package:christian_companion_app/core/auth_gate.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  @override
  Stream<User?> authStateChanges() => Stream<User?>.value(null);

  @override
  User? get currentUser => null;
}

void main() {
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
