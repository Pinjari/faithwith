// Per-reply actions (Like, Dislike, Copy, Share, Report) and the call screen's
// typed composer. Widget tests with fakes: no network, no real share sheet.
import 'dart:async';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/reply_feedback.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:christian_companion_app/features/reply_actions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_fakes.dart';

void main() {
  const citations = [
    ReplyCitation(
      reference: 'Philippians 4:6–7',
      translation: 'BSB',
      excerpt: 'Be anxious for nothing.',
    ),
  ];

  String? clipboard;
  setUp(() {
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
  });

  Future<void> pumpActions(
    WidgetTester tester, {
    Future<String> Function(ReplyReport report)? send,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [replyReportSenderProvider.overrideWith((ref) => send)],
        child: const MaterialApp(
          home: Scaffold(
            body: Center(
              child: ReplyActions(
                replyId: 'r1',
                text: 'Bring it to God in prayer.',
                source: ReplySource.chat,
                citations: citations,
              ),
            ),
          ),
        ),
      ),
    );
  }

  test('like and dislike are exclusive and reversible', () {
    var ratings = toggleReplyRating(const {}, 'a', ReplyRating.like);
    expect(ratings['a'], ReplyRating.like);
    ratings = toggleReplyRating(ratings, 'a', ReplyRating.dislike);
    expect(ratings['a'], ReplyRating.dislike);
    ratings = toggleReplyRating(ratings, 'a', ReplyRating.dislike);
    expect(ratings.containsKey('a'), isFalse);
  });

  test('share text is the reply and its verified citations only', () {
    expect(
      replyShareText(' Bring it to God. ', citations),
      'Bring it to God.\n\nPhilippians 4:6–7 (BSB)\n“Be anxious for nothing.”',
    );
    expect(
      ReplyCitation.fromDetails([
        {'reference': 'John 3:16', 'translation': 'BSB'},
        {'excerpt': 'no reference: not a verified card'},
      ]).map((c) => c.reference),
      ['John 3:16'],
    );
  });

  testWidgets('like then dislike switches the selection', (tester) async {
    await pumpActions(tester);
    await tester.tap(find.byKey(const Key('reply-like-r1')));
    await tester.pump();
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
    await tester.tap(find.byKey(const Key('reply-dislike-r1')));
    await tester.pump();
    expect(find.byIcon(Icons.thumb_up), findsNothing);
    expect(find.byIcon(Icons.thumb_down), findsOneWidget);
    await tester.tap(find.byKey(const Key('reply-dislike-r1')));
    await tester.pump();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
  });

  testWidgets('copy puts only the reply and citations on the clipboard', (
    tester,
  ) async {
    await pumpActions(tester);
    await tester.tap(find.byKey(const Key('reply-copy-r1')));
    await tester.pump();
    expect(clipboard, replyShareText('Bring it to God in prayer.', citations));
  });

  testWidgets('share without a share sheet copies instead and says so', (
    tester,
  ) async {
    // No share sheet available on this platform.
    final shared = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('christian_companion/share'),
      (call) async {
        shared.add(call.arguments);
        return false;
      },
    );
    await pumpActions(tester);
    await tester.tap(find.byKey(const Key('reply-share-r1')));
    await tester.pump();
    expect((shared.single as Map)['text'], contains('Philippians 4:6–7'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(clipboard, contains('Bring it to God in prayer.'));
    expect(find.textContaining('copied instead'), findsOneWidget);
  });

  testWidgets('report: reason, review, then success only after the service '
      'confirms', (tester) async {
    final gate = Completer<String>();
    ReplyReport? sent;
    await pumpActions(
      tester,
      send: (report) {
        sent = report;
        return gate.future;
      },
    );
    await tester.tap(find.byKey(const Key('reply-report-r1')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('report-review')))
          .onPressed,
      isNull,
      reason: 'a reason is required',
    );
    await tester.tap(find.byKey(const Key('report-reason-theology')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('report-review')));
    await tester.pumpAndSettle();
    expect(find.text('Bring it to God in prayer.'), findsOneWidget);
    expect(find.byKey(const Key('report-scope')), findsOneWidget);
    expect(find.textContaining('Philippians 4:6–7 (BSB)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('report-send')));
    await tester.pump();
    expect(find.byKey(const Key('report-sent')), findsNothing);
    expect(sent!.toJson(), {
      'source': 'chat',
      'reason': 'theology',
      'reply': 'Bring it to God in prayer.',
      'citations': [
        {'reference': 'Philippians 4:6–7', 'translation': 'BSB'},
      ],
    });
    gate.complete('rep_1');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('report-sent')), findsOneWidget);
  });

  testWidgets('report failure never claims success', (tester) async {
    await pumpActions(tester, send: (_) async => throw Exception('404'));
    await tester.tap(find.byKey(const Key('reply-report-r1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('report-reason-harmful')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('report-review')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('report-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('report-sent')), findsNothing);
    expect(find.byKey(const Key('report-error')), findsOneWidget);
  });

  group('live call screen', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallAudioSink audio;
    late LiveCallController controller;

    Future<void> open(WidgetTester tester) async {
      transport = FakeLiveCallTransport();
      audio = FakeLiveCallAudioSink();
      controller = LiveCallController(
        transportFactory: () => transport,
        microphone: FakeLiveCallMicrophone(),
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
      );
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveCallControllerProvider.overrideWith((ref) => controller),
            replyReportSenderProvider.overrideWith((ref) => null),
          ],
          child: const MaterialApp(home: LiveCallScreen(autoStart: true)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    testWidgets('typed message is sent while muted and joins the transcript', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('live-call-mute')));
      await tester.pump();
      expect(controller.muted, isTrue);
      await tester.tap(find.byKey(const Key('live-call-keyboard')));
      await tester.pump();
      expect(find.byKey(const Key('live-call-composer')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('live-call-composer')),
        'Typing while muted',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('live-call-composer-send')));
      await tester.pump();
      await tester.pump();
      expect(transport.texts, ['Typing while muted']);
      expect(find.text('Typing while muted'), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
      await controller.end();
    });

    testWidgets('a finalized spoken reply gets its actions; an unfinished one '
        'does not', (tester) async {
      await open(tester);
      transport.emit(const LiveCallModelSpeech('Peace be with you. '));
      await tester.pump();
      expect(find.byIcon(Icons.flag_outlined), findsNothing);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await tester.pump();
      await tester.pump();
      // Actions stay hidden until the person taps the finished reply.
      expect(find.byIcon(Icons.flag_outlined), findsNothing);
      await tester.tap(find.text('Peace be with you. '));
      await tester.pump();
      expect(find.byIcon(Icons.flag_outlined), findsOneWidget);
      await controller.end();
    });

    testWidgets('silent speaker route offers retry, not "use speaker"', (
      tester,
    ) async {
      await open(tester);
      audio.reportsAudibleStart = true;
      transport.emit(const LiveCallUserSpeech('hello', finished: true));
      await tester.pump();
      transport.emit(LiveCallAudio(Uint8List(4800), turnId: 0));
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(controller.routeProblem, isTrue);
      expect(find.byKey(const Key('live-call-use-speaker')), findsNothing);
      expect(find.byKey(const Key('live-call-retry-route')), findsOneWidget);
      await controller.end();
    });
  });
}
