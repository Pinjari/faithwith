import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/companion_screen.dart';
import 'package:christian_companion_app/features/crisis_reply_card.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:christian_companion_app/features/reply_bubble.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

void main() {
  const outputDir = '../../.qa/redesign';

  Future<void> saveScreenshot(
    WidgetTester tester,
    GlobalKey key,
    String filename,
  ) async {
    await tester.binding.runAsync(() async {
      final boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 1.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final bytes = byteData.buffer.asUint8List();
      final file = File('$outputDir/$filename');
      file.parent.createSync(recursive: true);
      await file.writeAsBytes(bytes);
    });
  }

  testWidgets('Capture redesign preview screenshots', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final repaintKey = GlobalKey();

    Future<void> pumpCall({
      required LiveCallController controller,
      Brightness brightness = Brightness.light,
      Size size = const Size(412, 892),
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            liveCallControllerProvider.overrideWith((ref) => controller),
            liveCallEnabledProvider.overrideWith((ref) => true),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: brightness == Brightness.dark
                ? CompanionTheme.dark()
                : CompanionTheme.light(),
            home: RepaintBoundary(
              key: repaintKey,
              child: const LiveCallScreen(autoStart: true),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 1. Connecting state
    var transport = FakeLiveCallTransport();
    var mic = FakeLiveCallMicrophone();
    var audio = FakeLiveCallAudioSink();
    var gate = Completer<void>();
    transport.connectGate = gate;
    var controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller);
    await saveScreenshot(tester, repaintKey, '01_call_connecting_light.png');

    // 2. Listening state (Light)
    gate.complete();
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    await saveScreenshot(tester, repaintKey, '02_call_listening_light.png');

    // 3. Listening state (Dark)
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller, brightness: Brightness.dark);
    await saveScreenshot(tester, repaintKey, '03_call_listening_dark.png');

    // 4. Hearing you with mic waveform and interim text (Light)
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller);
    transport.emit(
      const LiveCallUserSpeech(
        'Lord Jesus, help me find peace amidst this anxiety.',
      ),
    );
    await tester.pump();
    await saveScreenshot(
      tester,
      repaintKey,
      '04_call_hearing_interim_light.png',
    );

    // 5. Hearing you (Dark)
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller, brightness: Brightness.dark);
    transport.emit(
      const LiveCallUserSpeech('Speak, Lord, for your servant is listening.'),
    );
    await tester.pump();
    await saveScreenshot(tester, repaintKey, '05_call_hearing_dark.png');

    // 6. Thinking with shimmer (Light)
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller);
    transport.emit(
      const LiveCallUserSpeech(
        'How can I trust God when work is overwhelming?',
        finished: true,
      ),
    );
    await tester.pump();
    await saveScreenshot(
      tester,
      repaintKey,
      '06_call_thinking_shimmer_light.png',
    );

    // 7. Thinking with long wait honest copy (Light)
    await tester.pump(const Duration(milliseconds: 3600));
    await saveScreenshot(
      tester,
      repaintKey,
      '07_call_thinking_long_wait_light.png',
    );

    // 8. Speaking state with audible glow (Light)
    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3])));
    await tester.pump();
    audio.audible();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(tester, repaintKey, '08_call_speaking_glow_light.png');

    // 9. Speaking state with audible glow (Dark)
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller, brightness: Brightness.dark);
    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3])));
    await tester.pump();
    audio.audible();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(tester, repaintKey, '09_call_speaking_glow_dark.png');

    // 10. Interruption notice (Light)
    transport.emit(const LiveCallInterrupted());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(
      tester,
      repaintKey,
      '10_call_interrupted_notice_light.png',
    );

    // 11. Muted state
    await tester.tap(find.byKey(const Key('live-call-mute')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(tester, repaintKey, '11_call_muted_light.png');

    // 12. Failed state with message banner and retry
    controller.dispose();
    transport = FakeLiveCallTransport();
    transport.connectError = const LiveCallException(LiveCallFailure.network);
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(controller: controller);
    await saveScreenshot(tester, repaintKey, '12_call_failed_retry_light.png');

    // 13. Compact screen with large text
    controller.dispose();
    transport = FakeLiveCallTransport();
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpCall(
      controller: controller,
      size: const Size(360, 520),
      textScale: 1.3,
    );
    transport.emit(
      const LiveCallUserSpeech('Be still and know that I am God.'),
    );
    await tester.pump();
    await saveScreenshot(tester, repaintKey, '13_call_compact_screen.png');

    controller.dispose();

    // 14. Chat Screen (Light mode)
    final chatKey = GlobalKey();
    final workerApi = FakeWorkerApi();

    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          workerApiProvider.overrideWith((ref) => workerApi),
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
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: CompanionTheme.light(),
          home: Scaffold(
            body: RepaintBoundary(key: chatKey, child: const CompanionScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Send a message to show conversation with Scripture and Prayer
    await tester.enterText(
      find.byType(TextField),
      'I am feeling overwhelmed with work and uncertainty today. What does Scripture say?',
    );
    // The Call/Send control switches on the next frame.
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pumpAndSettle();

    await saveScreenshot(tester, chatKey, '14_chat_feed_light.png');

    // 15. Chat Screen (Dark mode)
    final darkChatKey = GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          workerApiProvider.overrideWith((ref) => workerApi),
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
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: CompanionTheme.dark(),
          home: Scaffold(
            body: RepaintBoundary(
              key: darkChatKey,
              child: const CompanionScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await saveScreenshot(tester, darkChatKey, '15_chat_feed_dark.png');

    // 16. Standalone Scripture Card & Reply with Prayer
    tester.view.physicalSize = const Size(412, 915);
    tester.platformDispatcher.textScaleFactorTestValue = 1.0;
    final bubbleKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: CompanionTheme.light(),
        home: Scaffold(
          backgroundColor: const Color(0xFFFAF7F0),
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: RepaintBoundary(
                key: bubbleKey,
                child: const ReplyBubble(
                  text: 'When anxiety presses in, God invites you to lay each worry down in prayer. His peace is not an absence of trouble, but His presence right beside you.',
                  details: {
                    'suggestedPrayer': 'Lord, quiet my restless heart today. When worries multiply within me, let Your comfort bring joy to my soul. Amen.',
                    'citations': [
                      {
                        'reference': 'Philippians 4:6-7',
                        'translation': 'BSB',
                        'excerpt': 'Be anxious for nothing, but in everything by prayer and supplication, with thanksgiving, let your requests be made known to God. And the peace of God, which surpasses all comprehension, will guard your hearts and your minds in Christ Jesus.',
                      },
                    ],
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await saveScreenshot(
      tester,
      bubbleKey,
      '16_chat_scripture_card_and_prayer.png',
    );

    // 17. Crisis Guidance Card
    final crisisKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: CompanionTheme.light(),
        home: Scaffold(
          backgroundColor: const Color(0xFFFAF7F0),
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: RepaintBoundary(
                key: crisisKey,
                child: const CrisisReplyCard(
                  guidance: 'I am so glad you reached out. Your life is deeply precious to God and to the people around you. You do not have to carry this heavy darkness alone.',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await saveScreenshot(tester, crisisKey, '17_crisis_guidance_card.png');

    // Capture sequence frames for GIF creation
    final animKey = GlobalKey();
    Future<void> pumpAnimCall(LiveCallController c) async {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            liveCallControllerProvider.overrideWith((ref) => c),
            liveCallEnabledProvider.overrideWith((ref) => true),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: CompanionTheme.light(),
            home: RepaintBoundary(
              key: animKey,
              child: const LiveCallScreen(autoStart: true),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Frame 1: Connecting
    transport = FakeLiveCallTransport();
    gate = Completer<void>();
    transport.connectGate = gate;
    controller = LiveCallController(
      transportFactory: () => transport,
      microphone: mic,
      audio: audio,
    );
    await pumpAnimCall(controller);
    await saveScreenshot(
      tester,
      animKey,
      'anim_frames/frame_01_connecting.png',
    );

    // Frame 2: Listening
    gate.complete();
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    await saveScreenshot(tester, animKey, 'anim_frames/frame_02_listening.png');

    // Frame 3: Hearing you onset
    transport.emit(const LiveCallUserSpeech('Lord teach me '));
    await tester.pump();
    await saveScreenshot(tester, animKey, 'anim_frames/frame_03_hearing.png');

    // Frame 4: Thinking shimmer
    transport.emit(const LiveCallUserSpeech('to pray.', finished: true));
    await tester.pump();
    await saveScreenshot(tester, animKey, 'anim_frames/frame_04_thinking.png');

    // Frame 5: Thinking long wait
    await tester.pump(const Duration(milliseconds: 3600));
    await saveScreenshot(
      tester,
      animKey,
      'anim_frames/frame_05_thinking_long_wait.png',
    );

    // Frame 6: Speaking glow
    transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3])));
    await tester.pump();
    audio.audible();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(tester, animKey, 'anim_frames/frame_06_speaking.png');

    // Frame 7: Interruption
    transport.emit(const LiveCallInterrupted());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await saveScreenshot(
      tester,
      animKey,
      'anim_frames/frame_07_interrupted.png',
    );

    // Frame 8: Resumed Hearing
    transport.emit(const LiveCallUserSpeech('Thank you Lord'));
    await tester.pump();
    await saveScreenshot(
      tester,
      animKey,
      'anim_frames/frame_08_hearing_resumed.png',
    );

    controller.dispose();
  });
}
