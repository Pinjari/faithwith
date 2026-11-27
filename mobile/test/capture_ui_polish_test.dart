// MOCKED UI evidence for the new header mark, top menu, Call/Send composer and
// the opt-in continuation choice. Widget test only: no device or server.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/voice_continuity.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as material;

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

class _OfferApi implements VoiceContinuityApi {
  const _OfferApi(this.offer);

  final VoiceContinuityOffer offer;

  @override
  Future<void> setConsent(bool enabled) async {}
  @override
  Future<VoiceContinuityOffer?> latest() async => offer;
  @override
  Future<void> deleteSaved() async {}
  @override
  Future<void> excludeLastCall() async {}
}

void main() {
  const outputDir = '../../.qa/ui-polish';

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

  testWidgets('capture Home, menu, composer and continuity choice', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final controller = LiveCallController(
      transportFactory: () => FakeLiveCallTransport(),
      microphone: FakeLiveCallMicrophone()..permission = true,
      audio: FakeLiveCallAudioSink(),
    );
    addTearDown(controller.dispose);
    final continuity = VoiceContinuitySettings(
      InMemoryVoiceContinuityStore(enabled: true),
      api: const _OfferApi(VoiceContinuityOffer(id: 'resume-demo')),
    );
    await continuity.load();

    final repaint = material.GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          liveCallEnabledProvider.overrideWith((ref) => true),
          liveCallControllerProvider.overrideWith((ref) => controller),
          voiceContinuitySettingsProvider.overrideWith((ref) => continuity),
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
    await save(tester, repaint, '01_home_new_mark_and_composer.png');

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    await save(tester, repaint, '02_top_menu_profile.png');

    await tester.tap(find.text('Prayer Journal').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back to Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer-action')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await save(tester, repaint, '03_continuity_choice.png');
  });
}
