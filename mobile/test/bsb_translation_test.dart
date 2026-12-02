import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:christian_companion_app/features/translation_badge.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  testWidgets('quiet Home hides heavy verse cards; Scripture cards carry BSB, not KJV', (tester) async {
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
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('home-greeting')), findsOneWidget);
    expect(find.textContaining('KJV'), findsNothing);
    expect(find.byType(TranslationBadge), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: const Scaffold(
          body: CitationCard(
            reference: 'Psalm 23:1',
            translation: 'BSB',
            excerpt: 'The LORD is my shepherd; I shall not want.',
          ),
        ),
      ),
    );
    expect(find.textContaining('KJV'), findsNothing);
    expect(find.text('BSB'), findsOneWidget);
    expect(find.text('Psalm 23:1'), findsOneWidget);
    expect(find.textContaining('The LORD is my shepherd'), findsOneWidget);
    expect(find.byType(TranslationBadge), findsOneWidget);
  });

  testWidgets('Settings explains BSB and keeps the translation round-trip', (
    tester,
  ) async {
    final api = FakeWorkerApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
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
    await tester.pumpAndSettle();

    await openSettings(tester);

    expect(find.byKey(const Key('bsb-translation-note')), findsOneWidget);
    expect(
      find.textContaining('Berean Standard Bible (BSB). The Bible reader offers more translations.'),
      findsOneWidget,
    );
    // The translation setting is still offered.
    expect(find.text('Bible translation'), findsOneWidget);

    await tester.ensureVisible(find.text('Save preferences'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save preferences'));
    await tester.pumpAndSettle();
    expect(api.savedProfiles, hasLength(1));
    expect(api.savedProfiles.single['preferredTranslation'], 'BSB');
    expect(find.text('Preferences saved.'), findsOneWidget);
    expect(find.byKey(const Key('bsb-translation-note')), findsOneWidget);
  });
}
