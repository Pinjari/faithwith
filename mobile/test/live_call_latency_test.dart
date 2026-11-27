// Regressions for the 2026-11-24 latency / interruption / routing / mixed
// input pass. Every result here is MOCKED: fake provider session, microphone
// and sink with an injected clock. They pin the client state machine and the
// client's own share of delay, not Gemini or Android audio timing.
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

void main() {
  late FakeLiveCallTransport transport;
  late FakeLiveCallMicrophone microphone;
  late FakeLiveCallAudioSink audio;
  var now = 0;
  Future<void> Function() flush = pumpEventQueue;
  setUp(() => flush = pumpEventQueue);

  LiveCallController build() {
    now = 0;
    transport = FakeLiveCallTransport();
    microphone = FakeLiveCallMicrophone()..echoCancellation = true;
    audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
    return LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      connectTimeout: const Duration(seconds: 1),
      clockMs: () => now,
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

  Future<void> speak(int from, int to, {int level = 900}) async {
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame(level));
      await flush();
    }
  }

  Future<void> silence(int from, int to, {int level = 0}) async {
    for (var t = from; t <= to; t += 64) {
      now = t;
      microphone.emit(frame(level));
      await flush();
    }
  }

  Uint8List chunk(int marker) => Uint8List.fromList([marker, 0]);
  List<int> played() => audio.played.map((c) => c.first).toList();

  Future<void> reply(int marker, int turnId) async {
    transport.emit(LiveCallAudio(chunk(marker), turnId: turnId));
    await flush();
  }

  group('turn kinds and latency attribution', () {
    test('fresh, follow-up and after-interrupt turns are labelled, and the '
        'cancelled reply that kept streaming is measured', () async {
      final controller = build();
      await controller.start();

      // Fresh request.
      await speak(1000, 2000);
      await silence(2000, 2800);
      expect(controller.activity, LiveCallActivity.thinking);
      now = 4000;
      await reply(1, 0);
      now = 4150;
      audio.audible();
      var timing = controller.debugTiming;
      expect(timing['turn_kind'], LiveCallTurnKind.fresh.index);
      expect(timing['client_hold_ms'], 0, reason: 'played on arrival');
      expect(timing['gap_first_reply_audio_to_audible_ms'], 150);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await flush();
      audio.drain(controller.debugPlaybackTurnId);
      await flush();
      expect(controller.speaking, isFalse);

      // Normal follow-up.
      await speak(6000, 7000);
      await silence(7000, 7800);
      expect(
        controller.debugTiming['turn_kind'],
        LiveCallTurnKind.followUp.index,
      );
      now = 9000;
      await reply(2, 1);
      now = 9100;
      audio.audible();

      // Follow-up spoken over the reply: the provider keeps streaming the
      // cancelled answer for a while, then closes it, then answers.
      await speak(10000, 11200);
      expect(audio.clears, 1);
      expect(
        controller.debugTiming['turn_kind'],
        LiveCallTurnKind.afterInterrupt.index,
      );
      now = 11300;
      transport.emit(LiveCallAudio(Uint8List(4800), turnId: 1)); // 100 ms
      transport.emit(LiveCallAudio(Uint8List(4800), turnId: 1));
      await flush();
      await silence(11300, 12000);
      now = 12500;
      transport.emit(const LiveCallTurnComplete(turnId: 1));
      await flush();
      timing = controller.debugTiming;
      expect(timing['stale_audio_ms'], 200);
      expect(timing['cancelled_turn_complete_ms'], 12500 - 10000);
      expect(played(), isNot(contains(0)), reason: 'stale audio never plays');
      now = 13000;
      await reply(3, 2);
      expect(played().last, 3, reason: 'replacement plays once');
    });

    test('a short follow-up after an interruption waits at most 900 ms on '
        'the client before its reply plays', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      audio.audible();
      // A short question over the reply, no transcript yet.
      await speak(1000, 1600);
      await silence(1600, 2400);
      final eos = controller.debugTiming['local_eos_ms']!;
      expect(eos, greaterThan(0));
      // Reply arrives 950 ms after the local end of speech: no longer held
      // (it used to wait until 2 s for a possible "stop").
      now = 1000 + eos + 950;
      await reply(2, 1);
      expect(played().last, 2);
      expect(controller.debugTiming['client_hold_ms'], 0);
    });
  });

  group('first-attempt interruption', () {
    test('first reply of a fresh call, cut at its first audible words: old '
        'audio stops, late chunks and late completion are ignored, exactly '
        'one replacement plays', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2600);
      now = 3000;
      await reply(1, 0);
      now = 3120;
      audio.audible();
      // Interrupt immediately.
      await speak(3130, 3700);
      expect(audio.clears, 1);
      expect(controller.activity, LiveCallActivity.hearing);
      // Late old-turn audio and its completion after the cutoff.
      await reply(9, 0);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await flush();
      expect(played(), isEmpty);
      await silence(3700, 4500);
      expect(controller.activity, LiveCallActivity.thinking);
      now = 5000;
      await reply(2, 1);
      await reply(2, 1);
      expect(played(), [2, 2]);
      expect(controller.interruptions, 1);
    });

    test('attenuated double-talk under a platform canceller cuts the reply '
        'once the residual is learned', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      audio.audible();
      // Reply plays; the canceller leaves a small residual.
      await silence(1000, 1600, level: 40);
      // The person speaks at a level the old fixed floor (300) missed.
      await speak(1700, 2100, level: 280);
      expect(audio.clears, 1, reason: 'cut on the first attempt');
      expect(controller.interruptions, 1);
    });

    test('steady speaker bleed during playback never cuts the reply', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      audio.audible();
      await silence(1000, 3000, level: 250);
      expect(audio.clears, 0);
      expect(controller.speaking, isTrue);
    });
  });

  group('typed messages on the call', () {
    test('typed during playback: reply stops, one turn, old audio dropped, '
        'one shared transcript', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      audio.audible();
      transport.emit(const LiveCallModelSpeech('A long answer '));
      await flush();

      now = 2000;
      final sent = await controller.sendTypedMessage('Pray for my sister');
      expect(sent, isTrue);
      expect(transport.texts, ['Pray for my sister']);
      expect(audio.clears, 1, reason: 'the playing reply stops at once');
      expect(controller.activity, LiveCallActivity.thinking);
      expect(controller.debugTiming['turn_kind'], LiveCallTurnKind.typed.index);
      final typed = controller.lines.where((l) => l.typed).toList();
      expect(typed, hasLength(1));
      expect(typed.single.text, 'Pray for my sister');

      // Late chunk of the cut reply, then the answer to the typed message.
      await reply(9, 0);
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await flush();
      now = 3000;
      await reply(2, 1);
      expect(played(), [2]);
      expect(controller.speaking, isTrue);
    });

    test('after a typed turn, early provider words and the local '
        'detector build one spoken line', () async {
      final controller = build();
      await controller.start();
      await controller.sendTypedMessage('hi');
      await reply(1, 0);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await flush();
      audio.drain(controller.debugPlaybackTurnId);
      await flush();
      now = 5000;
      transport.emit(const LiveCallUserSpeech('Thank'));
      await flush();
      await speak(5000, 5800);
      transport.emit(const LiveCallUserSpeech('Thank you, that helps.'));
      await silence(5800, 6600);
      expect(
        [
          for (final l in controller.lines)
            if (l.fromUser) l.text,
        ],
        ['hi', 'Thank you, that helps.'],
      );
    });

    test('the composer works while muted', () async {
      final controller = build();
      await controller.start();
      await controller.setMuted(true);
      expect(await controller.sendTypedMessage('Still here'), isTrue);
      expect(transport.texts, ['Still here']);
      expect(controller.muted, isTrue);
    });

    test('a failed send says so and does not wait for a reply', () async {
      final controller = build();
      await controller.start();
      transport.acceptText = false;
      expect(await controller.sendTypedMessage('Hello'), isFalse);
      expect(controller.notice, contains('could not be sent'));
      expect(controller.activity, LiveCallActivity.listening);
    });

    test('a typed crisis message ends the call with guidance', () async {
      final controller = build();
      await controller.start();
      await controller.sendTypedMessage('I want to kill myself');
      await flush();
      expect(controller.status, LiveCallStatus.ended);
      expect(controller.crisisGuidance, isNotNull);
      expect(transport.texts, isEmpty, reason: 'never sent to the model');
    });
  });

  group('stalled reply', () {
    testWidgets('no reply 10 s after the request shows a stalled state with '
        'ask again', (tester) async {
      flush = () => tester.pump();
      final controller = build();
      await controller.start();
      await tester.pump();
      await controller.sendTypedMessage('Are you there?');
      await tester.pump(const Duration(seconds: 9));
      expect(controller.replyStalled, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(controller.replyStalled, isTrue);
      controller.dismissStall();
      expect(controller.replyStalled, isFalse);
      expect(controller.activity, LiveCallActivity.listening);
      await controller.end();
      controller.dispose();
    });

    testWidgets('a reply clears the stalled state', (tester) async {
      flush = () => tester.pump();
      final controller = build();
      await controller.start();
      await tester.pump();
      await controller.sendTypedMessage('Are you there?');
      await tester.pump(const Duration(seconds: 11));
      expect(controller.replyStalled, isTrue);
      await reply(1, 0);
      expect(controller.replyStalled, isFalse);
      await controller.end();
      controller.dispose();
    });
  });

  group('audio route', () {
    test('an explicit speaker choice is kept when a headset connects, with a '
        'one-tap switch', () async {
      final controller = build();
      await controller.start();
      await controller.selectRoute('speaker');
      expect(audio.routePreferences, ['speaker']);
      audio.options(['bluetooth', 'speaker'], preference: 'speaker');
      await flush();
      expect(controller.outputRoute, 'speaker');
      expect(controller.headsetAvailableWhileOnSpeaker, isTrue);
      await controller.selectRoute('bluetooth');
      audio.options(
        ['bluetooth', 'speaker'],
        preference: 'bluetooth',
        input: 'bluetooth',
      );
      audio.route('bluetooth');
      await flush();
      expect(controller.outputRoute, 'bluetooth');
      expect(controller.inputRoute, 'bluetooth');
      expect(controller.headsetAvailableWhileOnSpeaker, isFalse);
    });

    test('a route change mid-reply keeps the call and transcript', () async {
      final controller = build();
      await controller.start();
      transport.emit(const LiveCallUserSpeech('Hello there'));
      await reply(1, 0);
      audio.audible();
      final lines = controller.lines.length;
      audio.route('bluetooth');
      audio.route('speaker');
      audio.route('bluetooth');
      await flush();
      expect(controller.isActive, isTrue);
      expect(controller.lines.length, lines);
      expect(controller.speaking, isTrue);
    });
  });
}
