// Captures mocked visual evidence for all onboarding steps (light & dark) and
// rotating Home starter sets across two fresh chats + stability check.
import 'dart:math' as math;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/chat_suggestions.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice_preview.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_audio_controller.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_story_flow.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as material;

import 'support/audio_fakes.dart';
import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

class _PreviewStub implements VoicePreviewSource {
  @override
  Future<bool> has(String voiceId) async => voiceId == defaultLiveCallVoiceId;
  @override
  Future<void> play(String voiceId, {void Function()? onDone}) async {}
  @override
  Future<void> stop() async {}
}

void main() {
  const outputDir = '../../.qa/onboarding-starters';

  Future<void> save(
    WidgetTester tester,
    material.GlobalKey key,
    String filename,
  ) async {
    await tester.binding.runAsync(() async {
      final boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 1.5);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final file = File('$outputDir/$filename');
      file.parent.createSync(recursive: true);
      await file.writeAsBytes(bytes);
    });
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final label = brightness == Brightness.dark ? 'dark' : 'light';
    testWidgets('capture all 5 onboarding steps in $label mode', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final repaint = material.GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            voicePreviewSourceProvider.overrideWith((ref) => _PreviewStub()),
            onboardingNarrationPlayerFactoryProvider.overrideWith(
              (ref) => () => FakeNarrationPlayer(),
            ),
            onboardingNarrationBundleProvider.overrideWith(
              (ref) => FakeNarrationBundle(),
            ),
          ],
          child: material.RepaintBoundary(
            key: repaint,
            child: material.MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: CompanionTheme.light(),
              darkTheme: CompanionTheme.dark(),
              themeMode: brightness == Brightness.dark
                  ? material.ThemeMode.dark
                  : material.ThemeMode.light,
              home: OnboardingStoryFlow(onDone: () {}),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await save(tester, repaint, 'onboarding_1_welcome_$label.png');

      await tester.tap(find.byKey(const material.Key('onboarding-primary-cta')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.tap(find.byKey(const material.Key('intent-prayer')));
      await tester.pump(const Duration(milliseconds: 250));
      await save(tester, repaint, 'onboarding_2_intent_$label.png');

      await tester.tap(find.byKey(const material.Key('onboarding-primary-cta')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await save(tester, repaint, 'onboarding_3_try_$label.png');

      await tester.tap(find.byKey(const material.Key('onboarding-primary-cta')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await save(tester, repaint, 'onboarding_4_live_call_$label.png');

      await tester.tap(find.byKey(const material.Key('onboarding-primary-cta')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await save(tester, repaint, 'onboarding_5_ready_$label.png');
    });
  }

  testWidgets('capture two different starter sets across two fresh chats', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final b1 = parseStarterSuggestionsResponse({
      'catalogVersion': '2026-11-27.1',
      'items': [
        {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
        {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin reading the Bible?'},
        {'id': 's.anxiety.verses.v1', 'text': 'What does the Bible say about worry and anxiety?'},
        {'id': 's.grace.meaning.v1', 'text': 'What is grace, in simple words?'},
      ],
    })!;
    final b2 = parseStarterSuggestionsResponse({
      'catalogVersion': '2026-11-27.1',
      'items': [
        {'id': 's.psalm23.meaning.v1', 'text': 'What does Psalm 23 mean?'},
        {'id': 's.gratitude.practice.v1', 'text': 'How can I practice gratitude this week?'},
        {'id': 's.prayer.how-to-start.v1', 'text': 'How do I start praying when I don’t know what to say?'},
        {'id': 's.bible.where-to-begin.v1', 'text': 'Where should I begin reading the Bible?'},
      ],
    })!;
    var calls = 0;
    final api = FakeWorkerApi()
      ..starterSuggestionsHandler = () async => (++calls == 1) ? b1 : b2;
    final repaint = material.GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          starterSnapshotStoreProvider.overrideWith(
            (ref) => InMemoryStarterSnapshotStore(),
          ),
          starterRandomProvider.overrideWith((ref) => math.Random(7)),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          liveCallEnabledProvider.overrideWith((ref) => true),
          onboardingStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingStore(completed: true),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
        ],
        child: material.RepaintBoundary(
          key: repaint,
          child: const CompanionApp(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await save(tester, repaint, 'home_starters_chat1.png');

    await openMenuItem(tester, 'New chat');
    await save(tester, repaint, 'home_starters_chat2.png');
  });
}
