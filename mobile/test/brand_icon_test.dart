// Brand icon & asset verification for CompanionMark across Faith With screens.
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/features/companion_mark.dart';
import 'package:christian_companion_app/features/companion_screen.dart';
import 'package:christian_companion_app/features/onboarding/scene_pause.dart';
import 'package:christian_companion_app/features/onboarding/scene_ready.dart';
import 'package:christian_companion_app/features/profile_screen.dart';
import 'package:christian_companion_app/features/settings_screen.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('faith_with_icon.webp brand asset is bundled and non-empty', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await rootBundle.load(faithWithIconAsset);
    expect(data.lengthInBytes, greaterThan(1024));
  });

  testWidgets('CompanionMark renders bundled brand image with optional label', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              CompanionMark(size: 64, rounded: true),
              CompanionMark(
                size: 40,
                semanticLabel: 'Faith With emblem',
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(CompanionMark), findsNWidgets(2));
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(2));
    for (final img in images) {
      expect(img.image, isA<AssetImage>());
      expect((img.image as AssetImage).assetName, faithWithIconAsset);
    }
    expect(find.bySemanticsLabel('Faith With emblem'), findsOneWidget);
    expect(find.bySemanticsLabel('Faith With'), findsNothing);
  });

  testWidgets('CompanionMark appears on Onboarding, Home, Settings, and Profile', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveCallEnabledProvider.overrideWith((ref) => false),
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
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  SizedBox(
                    height: 600,
                    child: ScenePause(onBegin: () {}, onSkip: () {}),
                  ),
                  SizedBox(
                    height: 600,
                    child: SceneReady(
                      selectedDraft: null,
                      onSelectDraft: (_) {},
                      onEnter: () {},
                      busy: false,
                    ),
                  ),
                  const SizedBox(height: 600, child: CompanionScreen()),
                  const SizedBox(height: 600, child: SettingsScreen()),
                  const SizedBox(height: 600, child: ProfileScreen()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(CompanionMark), findsNWidgets(5));
    expect(find.text('About'), findsOneWidget);
  });
}
