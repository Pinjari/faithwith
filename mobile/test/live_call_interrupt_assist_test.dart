// Interruption while an answer is generating and while it is playing, with
// late events of the cancelled answer, and the flag-gated provider cancel
// experiment (LIVE_CALL_INTERRUPT_ASSIST). Every result here is MOCKED: a fake
// provider session, microphone and audio sink on an injected clock. They pin
// the client state machine and its wire messages, not real Gemini timing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

void main() {
  late FakeLiveCallTransport transport;
  late FakeLiveCallMicrophone microphone;
  late FakeLiveCallAudioSink audio;
  var now = 0;

  LiveCallController build({
    LiveCallInterruptAssist assist = LiveCallInterruptAssist.off,
    bool manual = false,
  }) {
    now = 0;
    transport = FakeLiveCallTransport()..manualActivity = manual;
    microphone = FakeLiveCallMicrophone()..echoCancellation = true;
    audio = FakeLiveCallAudioSink();
    return LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      connectTimeout: const Duration(seconds: 1),
      clockMs: () => now,
      interruptAssist: assist,
    );
  }

  Uint8List frame(int amplitude) {
    final out = Uint8List(2048);
    for (var i = 0; i < 1024; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  Future<void> speak(int from, int to) async {
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame(900));
      await pumpEventQueue();
    }
  }

  Future<void> silence(int from, int to) async {
    for (var t = from; t <= to; t += 64) {
      now = t;
      microphone.emit(frame(0));
      await pumpEventQueue();
    }
  }

  Uint8List chunk(int marker) => Uint8List.fromList([marker, 0]);
  List<int> played() => audio.played.map((c) => c.first).toList();
  List<String> control() =>
      transport.wire.where((w) => w != 'audio').toList(growable: false);

  Future<void> emit(LiveCallEvent event) async {
    transport.emit(event);
    await pumpEventQueue();
  }

  /// "Tell me a long answer about apples", answered on provider turn 0.
  Future<void> askAboutApples() async {
    await speak(1000, 1800);
    await emit(
      const LiveCallUserSpeech(
        'Tell me everything about apples',
        finished: true,
      ),
    );
    await silence(1800, 2600);
  }

  Future<void> moonReplyPlays({required int at}) async {
    now = at;
    await emit(LiveCallAudio(chunk(9), turnId: 1));
    await emit(const LiveCallModelSpeech('The moon has no air.', turnId: 1));
    audio.audibleCurrent();
    await pumpEventQueue();
    await emit(const LiveCallTurnComplete(turnId: 1));
    if (audio.drainRequests.isNotEmpty) audio.drain(audio.drainRequests.last);
    await pumpEventQueue();
  }

  void expectOneMoonReply(LiveCallController controller) {
    final texts = controller.lines.map((l) => l.text).toList();
    expect(texts.where((t) => t.contains('The moon has no air.')).length, 1);
    expect(texts.where((t) => t.contains('orchard')), isEmpty);
  }

  group('interrupting a long answer (assist off, the default)', () {
    test('while it plays: old audio stops at once, late audio, words and '
        'completion stay on the apple turn, exactly one moon reply', () async {
      final controller = build();
      await controller.start();
      await askAboutApples();
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await emit(const LiveCallModelSpeech('Apples grow in', turnId: 0));
      expect(controller.speaking, isTrue);

      await speak(4000, 5600); // "Give me one fact about the moon"
      expect(audio.clears, 1, reason: 'local cutoff flushes the speaker');
      expect(controller.speaking, isFalse);
      expect(controller.debugTiming['cutoff_ms'], lessThan(300));

      // Gemini keeps generating the apple answer before it notices.
      await emit(LiveCallAudio(chunk(2), turnId: 0));
      await emit(const LiveCallModelSpeech(' an orchard', turnId: 0));
      now = 9000;
      await emit(const LiveCallInterrupted(turnId: 0));
      await emit(
        const LiveCallUserSpeech(
          'Give me one fact about the moon',
          finished: true,
        ),
      );
      await silence(5600, 6400);
      // Late completion of the cancelled turn: it belongs to turn 0.
      await emit(const LiveCallTurnComplete(turnId: 0));
      await emit(LiveCallAudio(chunk(3), turnId: 0));
      expect(played(), isEmpty, reason: 'nothing from turn 0 plays again');

      await moonReplyPlays(at: 10000);
      expect(played(), [9]);
      expectOneMoonReply(controller);
      final timing = controller.debugTiming;
      expect(timing['provider_interrupt_ms'], greaterThan(0));
      expect(timing['gap_cutoff_to_provider_interrupt_ms'], greaterThan(0));
      expect(timing['first_reply_audio_received_ms'], greaterThan(0));
      expect(timing['assist_cancel_ms'], -1);
      expect(control(), isNot(contains('cancel')));
      controller.dispose();
    });

    test('while it is still generating: the apple answer never plays, '
        'exactly one moon reply', () async {
      final controller = build();
      await controller.start();
      await askAboutApples();
      expect(controller.activity, LiveCallActivity.thinking);

      await speak(5200, 6800);
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await emit(
        const LiveCallModelSpeech('Apples grow in an orchard', turnId: 0),
      );
      await emit(const LiveCallInterrupted(turnId: 0));
      await emit(
        const LiveCallUserSpeech(
          'Give me one fact about the moon',
          finished: true,
        ),
      );
      await silence(6800, 7600);
      await emit(LiveCallAudio(chunk(2), turnId: 0));
      expect(played(), isEmpty);

      await moonReplyPlays(at: 9000);
      expect(played(), [9]);
      expectOneMoonReply(controller);
      expect(control(), isNot(contains('cancel')));
      controller.dispose();
    });
  });

  group('LIVE_CALL_INTERRUPT_ASSIST (local experiment)', () {
    test('parses only the documented values', () {
      expect(
        parseLiveCallInterruptAssist('cancel'),
        LiveCallInterruptAssist.cancel,
      );
      expect(
        parseLiveCallInterruptAssist(' cancel_stream_end '),
        LiveCallInterruptAssist.cancelStreamEnd,
      );
      expect(parseLiveCallInterruptAssist(''), LiveCallInterruptAssist.off);
      expect(parseLiveCallInterruptAssist('yes'), LiveCallInterruptAssist.off);
    });

    test('cancel: one provider cancel at the local cutoff of a reply still '
        'being sent; the moon reply still plays once', () async {
      final controller = build(assist: LiveCallInterruptAssist.cancel);
      await controller.start();
      await askAboutApples();
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await speak(4000, 5600);
      expect(control().where((w) => w == 'cancel').length, 1);
      // The cancel leaves after the cutoff's own speech frames, never before.
      final cancelAt = transport.wire.indexOf('cancel');
      expect(transport.wire.sublist(0, cancelAt), contains('audio'));

      now = 5700;
      await emit(const LiveCallInterrupted(turnId: 0));
      await silence(5600, 6400);
      await emit(LiveCallAudio(chunk(2), turnId: 0));
      await moonReplyPlays(at: 7000);
      expect(played(), [9]);
      expectOneMoonReply(controller);
      final timing = controller.debugTiming;
      expect(timing['assist_cancel_ms'], greaterThanOrEqualTo(0));
      expect(
        timing['gap_assist_cancel_to_provider_interrupt_ms'],
        greaterThanOrEqualTo(0),
      );
      expect(timing['assist_stream_end_ms'], -1);
      expect(control(), isNot(contains('stream_end')));
      expect(controller.debugCallSummary['assist_cancels'], 1);
      controller.dispose();
    });

    test('cancel_stream_end: stream end once, at the local pause that ends '
        'the interrupting utterance', () async {
      final controller = build(assist: LiveCallInterruptAssist.cancelStreamEnd);
      await controller.start();
      await askAboutApples();
      expect(
        control(),
        isNot(contains('stream_end')),
        reason: 'an ordinary question gets no stream end',
      );
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await speak(4000, 5600);
      expect(control(), ['cancel']);
      await silence(5600, 6400);
      expect(control(), ['cancel', 'stream_end']);
      await moonReplyPlays(at: 7000);
      expect(played(), [9]);
      expect(controller.debugTiming['assist_stream_end_ms'], greaterThan(0));
      controller.dispose();
    });

    test('cancel while still generating (nothing played yet)', () async {
      final controller = build(assist: LiveCallInterruptAssist.cancel);
      await controller.start();
      await askAboutApples();
      await speak(5200, 6800);
      expect(control(), ['cancel']);
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await silence(6800, 7600);
      await moonReplyPlays(at: 8000);
      expect(played(), [9]);
      controller.dispose();
    });

    test('no cancel for queued playback after the provider finished, for a '
        'resumed pause, or on manual sessions', () async {
      var controller = build(assist: LiveCallInterruptAssist.cancel);
      await controller.start();
      await askAboutApples();
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await emit(const LiveCallTurnComplete(turnId: 0));
      await speak(4000, 5600);
      expect(audio.clears, 1);
      expect(control(), isNot(contains('cancel')));
      controller.dispose();

      // A natural pause and resume inside one request is not an interruption.
      controller = build(assist: LiveCallInterruptAssist.cancel);
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2600);
      await speak(3000, 3600);
      expect(control(), isNot(contains('cancel')));
      controller.dispose();

      controller = build(
        assist: LiveCallInterruptAssist.cancelStreamEnd,
        manual: true,
      );
      await controller.start();
      await askAboutApples();
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      await speak(4000, 5600);
      await silence(5600, 6400);
      expect(control(), isNot(contains('cancel')));
      expect(control(), isNot(contains('stream_end')));
      controller.dispose();
    });
  });

  test('server transport wire format for the experiment', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = <Map<String, dynamic>>[];
    final socketReady = Completer<WebSocket>();
    final setupReceived = Completer<void>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      if (!socketReady.isCompleted) socketReady.complete(socket);
      socket.listen((raw) {
        if (raw is! String) return;
        final message = jsonDecode(raw) as Map<String, dynamic>;
        received.add(message);
        if (message.containsKey('setup') && !setupReceived.isCompleted) {
          setupReceived.complete();
        }
      });
    });
    final transport = ServerLiveCallTransport(
      sessionFactory: () async => ServerLiveCallSession(
        token: 'in-memory-only',
        model: 'server-model',
        newSessionExpireTime: DateTime.utc(2030),
        expireTime: DateTime.utc(2030, 1, 1, 0, 5),
      ),
      endpoint: 'ws://${server.address.address}:${server.port}',
    );
    final connecting = transport.connect();
    final socket = await socketReady.future;
    await setupReceived.future;
    socket.add(jsonEncode({'setupComplete': <String, dynamic>{}}));
    await connecting;
    await transport.cancelGeneration();
    await transport.sendAudioStreamEnd();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(received.sublist(1), [
      {
        'clientContent': {'turnComplete': false},
      },
      {
        'realtimeInput': {'audioStreamEnd': true},
      },
    ]);
    await transport.close();
    await server.close(force: true);
  });
}
