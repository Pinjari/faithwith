// Handoff screenshot capture across Light, Dark, Keyboard, Large Text, and
// Reduced Motion modes for Home, focused Chat, Reply Overflow, Floating Nav,
// Profile, Settings, and Live Call. MOCKED widget tests -> writes to ../../.qa/handoff.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter/foundation.dart' show Brightness;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as material;

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  const outputDir = '../../.qa/handoff';

  Future<void> savePng(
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

  Future<void> pumpShell(
    WidgetTester tester,
    material.GlobalKey key, {
    material.ThemeMode mode = material.ThemeMode.light,
    Size size = const Size(412, 892),
    double textScale = 1.0,
    bool disableAnimations = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    tester.platformDispatcher.platformBrightnessTestValue =
        mode == material.ThemeMode.dark ? Brightness.dark : Brightness.light;
    if (disableAnimations) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
    } else {
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    }

    final controller = LiveCallController(
      transportFactory: () => FakeLiveCallTransport(),
      microphone: FakeLiveCallMicrophone()..permission = true,
      audio: FakeLiveCallAudioSink(),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(const material.SizedBox.shrink());
    await tester.pumpWidget(
      ProviderScope(
        key: material.UniqueKey(),
        overrides: [
          workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          liveCallEnabledProvider.overrideWith((ref) => true),
          liveCallControllerProvider.overrideWith((ref) => controller),
          onboardingStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingStore(completed: true),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
        ],
        child: material.RepaintBoundary(
          key: key,
          child: const CompanionApp(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('capture handoff screenshots across themes and accessibility states', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final key = material.GlobalKey();

    // Home Light, Dark, Large text, Keyboard
    await pumpShell(tester, key);
    await savePng(tester, key, '01_home_light.png');

    await pumpShell(tester, key, mode: material.ThemeMode.dark);
    await savePng(tester, key, '02_home_dark.png');

    await pumpShell(tester, key, textScale: 1.5);
    await savePng(tester, key, '03_home_large_text.png');

    await pumpShell(tester, key);
    await tester.tap(find.byType(material.TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await savePng(tester, key, '04_home_keyboard.png');
    tester.view.resetViewInsets();

    // Floating Navigation Light & Dark
    await pumpShell(tester, key);
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await savePng(tester, key, '05_floating_nav_light.png');

    await pumpShell(tester, key, mode: material.ThemeMode.dark);
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await savePng(tester, key, '06_floating_nav_dark.png');

    // Profile & Settings
    await pumpShell(tester, key);
    await openProfile(tester);
    await savePng(tester, key, '07_profile_light.png');
    await openMenuItem(tester, 'Settings');
    await savePng(tester, key, '08_settings_light.png');

    await pumpShell(tester, key, mode: material.ThemeMode.dark);
    await openMenuItem(tester, 'Settings');
    await savePng(tester, key, '09_settings_dark.png');

    // Focused Chat + Reaction + Overflow sheet (Light & Dark)
    await pumpShell(tester, key);
    await tester.enterText(
      find.byType(material.TextField),
      'What does John 1:1 mean?',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More actions').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Like'));
    await tester.pumpAndSettle();
    await savePng(tester, key, '11_reply_overflow_sheet_light.png');

    final dynamic appState = tester.state(find.byType(material.WidgetsApp));
    await appState.didPopRoute();
    await tester.pumpAndSettle();
    await savePng(tester, key, '10_chat_focused_light.png');

    await pumpShell(tester, key, mode: material.ThemeMode.dark);
    await tester.enterText(
      find.byType(material.TextField),
      'What does John 1:1 mean?',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();
    await savePng(tester, key, '12_chat_focused_dark.png');

    // Live Call reduced-motion + keyboard check
    final callKey = material.GlobalKey();
    final callController = LiveCallController(
      transportFactory: () => FakeLiveCallTransport(),
      microphone: FakeLiveCallMicrophone()..permission = true,
      audio: FakeLiveCallAudioSink(),
    );
    addTearDown(callController.dispose);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpWidget(
      ProviderScope(
        key: material.UniqueKey(),
        overrides: [
          liveCallEnabledProvider.overrideWith((ref) => true),
          liveCallControllerProvider.overrideWith((ref) => callController),
        ],
        child: material.MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: CompanionTheme.light(),
          home: material.RepaintBoundary(
            key: callKey,
            child: const LiveCallScreen(autoStart: true),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const material.Key('live-call-keyboard')));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await savePng(tester, callKey, '13_live_call_reduced_motion_keyboard.png');
    tester.view.resetViewInsets();
  });
}
