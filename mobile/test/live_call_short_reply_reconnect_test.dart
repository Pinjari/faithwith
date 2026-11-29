import 'package:christian_companion_app/core/live_call/live_call_audio.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_fakes.dart';

class _MethodChannelNativeAudioHarness {
  _MethodChannelNativeAudioHarness(this.tester)
    : channel = const MethodChannel(liveAudioChannelName) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      _handleCall,
    );
  }

  final WidgetTester tester;
  final MethodChannel channel;

  final List<String> calls = [];
  final List<int> trackStarts = [];
  final List<int> begunReplies = [];
  final List<Uint8List> writtenChunks = [];
  final List<int> drainRequests = [];
  int clearCalls = 0;
  int releaseCalls = 0;

  // Models a fresh AudioTrack with a ~480 ms capacity (11520 frames) and a
  // lowered 20 ms start threshold (480 frames), plus drain priming.
  static const int _startThresholdFrames = 480;
  int _bufferedFrames = 0;
  int? _activeTurnId;
  bool _startedPlaying = false;
  bool stallHardware = false;

  Future<Object?> _handleCall(MethodCall call) async {
    calls.add(call.method);
    switch (call.method) {
      case 'start':
        final rate = (call.arguments as Map)['sampleRate'] as int;
        trackStarts.add(rate);
        _bufferedFrames = 0;
        _activeTurnId = null;
        _startedPlaying = false;
        return null;
      case 'beginReply':
        _activeTurnId = (call.arguments as Map)['turnId'] as int;
        begunReplies.add(_activeTurnId!);
        return null;
      case 'feed':
        final pcm = call.arguments as Uint8List;
        writtenChunks.add(pcm);
        _bufferedFrames += pcm.lengthInBytes ~/ 2;
        if (_bufferedFrames >= _startThresholdFrames) {
          _startedPlaying = true;
        }
        return null;
      case 'waitForPlaybackDrain':
        final turnId = (call.arguments as Map)['turnId'] as int;
        drainRequests.add(turnId);
        if (_bufferedFrames > 0 && _bufferedFrames < _startThresholdFrames) {
          _bufferedFrames = _startThresholdFrames;
          _startedPlaying = true;
        }
        return null;
      case 'clear':
        clearCalls++;
        _bufferedFrames = 0;
        _activeTurnId = null;
        _startedPlaying = false;
        return null;
      case 'release':
        releaseCalls++;
        _bufferedFrames = 0;
        _activeTurnId = null;
        _startedPlaying = false;
        return null;
      case 'playbackHealth':
        return <String, int>{
          'underruns': 0,
          'droppedChunks': 0,
          'queuedMs': 0,
          'capMs': 20000,
          'playedMs': 0,
          'stalls': 0,
          'flushMs': 0,
        };
      default:
        return null;
    }
  }

  Future<void> emitNativePlayback({
    required int turnId,
    int? playedMs,
    bool audible = true,
    bool drain = true,
  }) async {
    if (stallHardware || !_startedPlaying) return;
    if (audible) {
      await _sendToDart('speechAudible', {'turnId': turnId});
    }
    if (playedMs != null) {
      await _sendToDart('playbackProgress', {
        'turnId': turnId,
        'playedMs': playedMs,
      });
    }
    if (drain) {
      await _sendToDart('playbackDrained', {'turnId': turnId});
    }
  }

  Future<void> sendRawToDart(String method, Map<String, Object?> args) =>
      _sendToDart(method, args);

  Future<void> _sendToDart(String method, Map<String, Object?> args) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, args),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      liveAudioChannelName,
      data,
      (_) {},
    );
  }

  void dispose() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('short first reply on fresh track after reconnect', () {
    testWidgets(
      'short one-word reply after reconnect plays, drains, reveals caption, '
      'and does not show speaker silence warning',
      (tester) async {
        final harness = _MethodChannelNativeAudioHarness(tester);
        addTearDown(harness.dispose);

        var now = 0;
        final transports = <FakeLiveCallTransport>[];
        final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
        final sink = PlatformLiveCallAudioSink(channel: harness.channel);
        final controller = LiveCallController(
          transportFactory: () {
            final t = FakeLiveCallTransport()..manualActivity = true;
            transports.add(t);
            return t;
          },
          microphone: microphone,
          audio: sink,
          connectTimeout: const Duration(seconds: 1),
          clockMs: () => now,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(home: LiveCallScreen()),
          ),
        );
        await controller.start();
        await tester.pump();
        expect(harness.trackStarts, [24000]);

        // Session 1: longer initial reply plays, drains, and reveals caption.
        now = 1000;
        transports[0].emit(LiveCallAudio(Uint8List(38400), turnId: 0)); // 800 ms
        transports[0].emit(
          const LiveCallModelSpeech(
            'Grace and peace to you today.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        transports[0].emit(const LiveCallTurnComplete(turnId: 0));
        await tester.pump();
        await harness.emitNativePlayback(
          turnId: harness.begunReplies.last,
          playedMs: 800,
        );
        await tester.pump();
        expect(controller.speaking, isFalse);
        expect(
          controller.visibleLines.map((l) => l.text).toList(),
          ['Grace and peace to you today.'],
        );

        // Reconnect: releases old track and creates a fresh streaming track.
        await controller.reconnect();
        await tester.pump();
        expect(harness.releaseCalls, 1);
        expect(harness.trackStarts, [24000, 24000]);
        expect(transports, hasLength(2));

        // First reply on fresh track: short one-word reply (~240 ms = 11520 bytes < 480 ms capacity).
        now = 5000;
        transports[1].emit(LiveCallAudio(Uint8List(11520), turnId: 0));
        transports[1].emit(
          const LiveCallModelSpeech(
            'Amen.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        transports[1].emit(const LiveCallTurnComplete(turnId: 0));
        await tester.pump();

        // While queued before hardware starts, caption waits and speaking is true.
        expect(controller.speaking, isTrue);
        expect(
          controller.visibleLines.map((l) => l.text).toList(),
          ['Grace and peace to you today.'],
        );

        // Fresh track crosses start threshold and reports audible -> progress -> drained.
        now = 5040;
        await harness.emitNativePlayback(
          turnId: harness.begunReplies.last,
          playedMs: 240,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));

        expect(controller.routeProblem, isFalse);
        expect(controller.speaking, isFalse);
        expect(find.text('The speaker isn’t playing the reply.'), findsNothing);
        expect(
          controller.visibleLines.map((l) => l.text).toList(),
          ['Grace and peace to you today.', 'Amen.'],
        );
        expect(find.text('Amen.'), findsOneWidget);

        await controller.end();
        await tester.pump();
        controller.dispose();
      },
    );

    testWidgets(
      'stalled fresh track preserves real playback-start detection and warning',
      (tester) async {
        final harness = _MethodChannelNativeAudioHarness(tester)
          ..stallHardware = true;
        addTearDown(harness.dispose);

        var now = 0;
        final transports = <FakeLiveCallTransport>[];
        final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
        final controller = LiveCallController(
          transportFactory: () {
            final t = FakeLiveCallTransport();
            transports.add(t);
            return t;
          },
          microphone: microphone,
          audio: PlatformLiveCallAudioSink(channel: harness.channel),
          connectTimeout: const Duration(seconds: 1),
          clockMs: () => now,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(home: LiveCallScreen()),
          ),
        );
        await controller.start();
        await controller.reconnect();
        await tester.pump();

        now = 2000;
        transports.last.emit(LiveCallAudio(Uint8List(11520), turnId: 0));
        transports.last.emit(
          const LiveCallModelSpeech(
            'Amen.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        transports.last.emit(const LiveCallTurnComplete(turnId: 0));
        await tester.pump();

        // Hardware never reports audible start or drain -> warning shows and caption stays withheld.
        await tester.pump(const Duration(seconds: 4));
        expect(controller.routeProblem, isTrue);
        expect(find.text('The speaker isn’t playing the reply.'), findsOneWidget);
        expect(controller.visibleLines, isEmpty);

        await controller.end();
        await tester.pump();
        controller.dispose();
      },
    );

    testWidgets(
      'normal-length reply after reconnect streams word progress and drains cleanly',
      (tester) async {
        final harness = _MethodChannelNativeAudioHarness(tester);
        addTearDown(harness.dispose);

        var now = 0;
        final transports = <FakeLiveCallTransport>[];
        final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
        final controller = LiveCallController(
          transportFactory: () {
            final t = FakeLiveCallTransport();
            transports.add(t);
            return t;
          },
          microphone: microphone,
          audio: PlatformLiveCallAudioSink(channel: harness.channel),
          connectTimeout: const Duration(seconds: 1),
          clockMs: () => now,
        );

        await controller.start();
        await controller.reconnect();
        await tester.pump();

        // 2400 ms reply in two chunks on the fresh track.
        now = 1000;
        transports.last.emit(LiveCallAudio(Uint8List(57600), turnId: 0));
        transports.last.emit(LiveCallAudio(Uint8List(57600), turnId: 0));
        transports.last.emit(
          const LiveCallModelSpeech(
            'The Lord is near to every broken heart today.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        transports.last.emit(const LiveCallTurnComplete(turnId: 0));
        await tester.pump();
        expect(controller.visibleLines, isEmpty);

        final replyId = harness.begunReplies.last;
        now = 1080;
        await harness.emitNativePlayback(
          turnId: replyId,
          playedMs: 600,
          drain: false,
        );
        await tester.pump();
        final partial = controller.visibleLines.single.text;
        expect(partial, isNotEmpty);
        expect(
          partial.length,
          lessThan('The Lord is near to every broken heart today.'.length),
        );

        now = 3480;
        await harness.emitNativePlayback(
          turnId: replyId,
          playedMs: 2400,
          audible: false,
          drain: true,
        );
        await tester.pump();
        expect(controller.routeProblem, isFalse);
        expect(controller.speaking, isFalse);
        expect(
          controller.visibleLines.single.text,
          'The Lord is near to every broken heart today.',
        );

        await controller.end();
        await tester.pump();
        controller.dispose();
      },
    );

    testWidgets(
      'interruption before audible and across reconnect blocks canceled audio and captions',
      (tester) async {
        final harness = _MethodChannelNativeAudioHarness(tester);
        addTearDown(harness.dispose);

        var now = 0;
        final transports = <FakeLiveCallTransport>[];
        final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
        final controller = LiveCallController(
          transportFactory: () {
            final t = FakeLiveCallTransport()..manualActivity = true;
            transports.add(t);
            return t;
          },
          microphone: microphone,
          audio: PlatformLiveCallAudioSink(channel: harness.channel),
          connectTimeout: const Duration(seconds: 1),
          clockMs: () => now,
        );

        await controller.start();
        await tester.pump();

        // Session 1 reply arrives and is interrupted before becoming audible.
        now = 1000;
        transports[0].emit(LiveCallAudio(Uint8List(19200), turnId: 0));
        transports[0].emit(
          const LiveCallModelSpeech(
            'Canceled answer that must stay hidden.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        await tester.pump();
        final canceledTurnId = harness.begunReplies.last;

        // Provider interrupts turn 0; clear is invoked on native channel.
        transports[0].emit(const LiveCallInterrupted(turnId: 0));
        await tester.pump();
        expect(harness.clearCalls, 1);
        expect(controller.speaking, isFalse);
        expect(controller.visibleLines, isEmpty);

        // Late native callbacks or late chunks/words for canceled turn 0 are ignored.
        await harness.sendRawToDart('speechAudible', {'turnId': canceledTurnId});
        await harness.sendRawToDart('playbackDrained', {'turnId': canceledTurnId});
        transports[0].emit(LiveCallAudio(Uint8List(4800), turnId: 0));
        transports[0].emit(
          const LiveCallModelSpeech(
            'Late canceled words.',
            finished: true,
            turnId: 0,
          ),
        );
        await tester.pump();
        expect(controller.visibleLines, isEmpty);

        // Reconnect: new session with short first reply must stay clean.
        await controller.reconnect();
        await tester.pump();

        // Late callback from session 1 after reconnect must still be dropped.
        await harness.sendRawToDart('speechAudible', {'turnId': canceledTurnId});
        await harness.sendRawToDart('playbackDrained', {'turnId': canceledTurnId});
        await tester.pump();
        expect(controller.visibleLines, isEmpty);

        now = 4000;
        transports[1].emit(LiveCallAudio(Uint8List(9600), turnId: 0)); // 200 ms
        transports[1].emit(
          const LiveCallModelSpeech(
            'Peace.',
            finished: true,
            turnId: 0,
            replace: true,
          ),
        );
        transports[1].emit(const LiveCallTurnComplete(turnId: 0));
        await tester.pump();
        await harness.emitNativePlayback(
          turnId: harness.begunReplies.last,
          playedMs: 200,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));

        expect(controller.routeProblem, isFalse);
        expect(controller.speaking, isFalse);
        expect(controller.visibleLines.map((l) => l.text).toList(), ['Peace.']);
        expect(find.text('Canceled answer that must stay hidden.'), findsNothing);
        expect(find.text('The speaker isn’t playing the reply.'), findsNothing);

        await controller.end();
        await tester.pump();
        controller.dispose();
      },
    );
  });
}
