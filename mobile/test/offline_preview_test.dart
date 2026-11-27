import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/navigation_helpers.dart';

void main() {
  testWidgets('keeps chat and journal interactions in the offline session', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          onboardingStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingStore(completed: true),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
        ],
        child: const CompanionApp(),
      ),
    );
    // The onboarding gate resolves asynchronously before the shell renders.
    await tester.pumpAndSettle();

    // Quiet Home opens without mood chips or heavy check-in tiles.
    expect(find.byKey(const Key('home-greeting')), findsOneWidget);
    expect(find.text('Daily check-in'), findsNothing);
    expect(find.text('Grateful'), findsNothing);
    await tester.enterText(find.byType(TextField), 'A friend checked in.');
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    expect(find.text('A friend checked in.'), findsOneWidget);
    expect(
      find.text(
        'Take a quiet moment to reflect on what you shared. What matters most to you right now?',
      ),
      findsOneWidget,
    );

    // The offline preview never needs the Worker: no voice controls, and the
    // local fixture only.
    expect(find.byTooltip('Record voice note'), findsNothing);

    // The first send focused Chat; system back returns to Home.
    final dynamic widgetsAppState = tester.state(find.byType(WidgetsApp));
    expect(await widgetsAppState.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-back-home')), findsNothing);
    await openMenuItem(tester, 'Prayer Journal');
    await tester.tap(find.text('Add prayer'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField).first,
      'Pray for a friend',
    );
    await tester.tap(find.text('Save prayer'));
    await tester.pumpAndSettle();
    expect(find.text('Pray for a friend'), findsOneWidget);

    await tester.tap(find.byTooltip('Prayer actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as answered'));
    await tester.pumpAndSettle();
    expect(find.text('Pray for a friend'), findsNothing);
    await tester.tap(find.text('Answered'));
    await tester.pumpAndSettle();
    expect(find.text('Pray for a friend'), findsOneWidget);
  });
}
