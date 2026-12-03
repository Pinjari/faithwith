// Per-reply playback start, manual acknowledgement attribution and the
// sustained-call summary. MOCKED: fake session, microphone and sink with an
// injected clock. The Android side of per-reply tracking is covered by the
// JVM test `ReplyStartTrackerTest` (android/app/src/test).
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

  LiveCallController build({bool manual = false}) {
    now = 0;
    transport = FakeLiveCallTransport()..manualActivity = manual;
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

  Future<void> reply(int marker, int turnId) async {
    transport.emit(
      LiveCallAudio(Uint8List.fromList([marker, 0]), turnId: turnId),
    );
    await flush();
  }

  Future<void> complete(LiveCallController c, int turnId) async {
    transport.emit(LiveCallTurnComplete(turnId: turnId));
    await flush();
    audio.drain(c.debugPlaybackTurnId);
    await flush();
  }

  group('playback start per reply', () {
    test(
      'speaker echo after drain does not open another microphone turn',
      () async {
        final c = build(manual: true);
        await c.start();
        await speak(1000, 1600);
        await silence(1600, 2500);
        now = 3000;
        await reply(1, 0);
        audio.audibleCurrent();
        await flush();
        await complete(c, 0);

        await speak(3001, 3200);
        expect(c.isLocalSpeech, isFalse);
        expect(c.debugCallSummary['activity_starts'], 1);

        await speak(3300, 4000);
        expect(c.isLocalSpeech, isTrue);
        expect(c.debugCallSummary['activity_starts'], 2);
        await c.end();
        c.dispose();
      },
    );

    test('three naturally draining replies on one track each announce their '
        'own start and each become audible on their own event', () async {
      final c = build();
      await c.start();
      final firstAudible = <int>[];
      for (var turn = 0; turn < 3; turn++) {
        final base = 1000 + turn * 5000;
        await speak(base, base + 700);
        await silence(base + 700, base + 1500);
        now = base + 2000;
        await reply(turn + 1, turn);
        expect(c.audibleSpeaking, isFalse, reason: 'queued is not heard');
        now = base + 2150;
        audio.audibleCurrent();
        await flush();
        expect(c.activity, LiveCallActivity.speaking);
        firstAudible.add(c.debugTiming['gap_first_reply_audio_to_audible_ms']!);
        await complete(c, turn);
        expect(c.speaking, isFalse);
      }
      expect(audio.replyStarts, hasLength(3));
      expect(audio.replyStarts.toSet(), hasLength(3), reason: 'distinct ids');
      expect(audio.clears, 0, reason: 'a reply boundary is not a flush');
      expect(firstAudible, [150, 150, 150]);
      expect(c.debugCallSummary['missing_playback_start'], 0);
    });

    test('a late start event from an interrupted reply never marks the '
        'replacement as heard', () async {
      final c = build();
      await c.start();
      await reply(1, 0);
      final cancelled = audio.replyStarts.last;
      await speak(1000, 1600); // cut before it was ever audible
      expect(audio.clears, 1);
      await silence(1600, 2400);
      now = 3000;
      await reply(2, 1);
      final replacement = audio.replyStarts.last;
      expect(replacement, isNot(cancelled));
      audio.audible(cancelled); // late callback from the flushed reply
      await flush();
      expect(c.audibleSpeaking, isFalse);
      expect(c.debugCallSummary['stale_audible_events'], 1);
      audio.audible(replacement);
      await flush();
      expect(c.audibleSpeaking, isTrue);
    });

    test(
      'back-to-back replies: the second reply reports its own start',
      () async {
        final c = build();
        await c.start();
        await speak(1000, 1600);
        await silence(1600, 2400);
        now = 3000;
        await reply(1, 0);
        audio.audibleCurrent();
        // Next provider turn arrives while the first still plays.
        await speak(4000, 4500, level: 0);
        transport.emit(const LiveCallTurnComplete(turnId: 0));
        await flush();
        await reply(2, 1);
        expect(audio.replyStarts, hasLength(2));
        audio.audible(audio.replyStarts.first); // old reply: stale
        expect(c.debugCallSummary['stale_audible_events'], 1);
      },
    );

    testWidgets('only a reply that really fails to start shows the silent '
        'route warning', (tester) async {
      flush = () => tester.pump();
      final c = build();
      await c.start();
      await tester.pump();
      // Healthy reply: starts, no warning.
      await reply(1, 0);
      audio.audibleCurrent();
      await tester.pump(const Duration(seconds: 4));
      expect(c.routeProblem, isFalse);
      await complete(c, 0);
      // Next reply never becomes audible: the warning appears for it.
      await reply(2, 1);
      await tester.pump(const Duration(seconds: 4));
      expect(c.routeProblem, isTrue);
      await c.end();
      c.dispose();
    });
  });

  group('manual acknowledgement attribution', () {
    test('pause and resumed speech: the acknowledgement stays paired with '
        'the start that caused it, never a negative duration', () async {
      final c = build(manual: true);
      await c.start();
      await speak(500, 1000);
      await silence(1000, 1800);
      now = 2000;
      await reply(1, 0);
      audio.audibleCurrent();
      // Window 1: barge-in over reply 0.
      await speak(3000, 3500);
      final w1Start = c.debugTiming['activity_start_ms']!;
      expect(w1Start, greaterThanOrEqualTo(0));
      await silence(3500, 4300); // pause → activityEnd
      // Resume within the window → window 2 for the same utterance.
      await speak(4400, 4900);
      expect(transport.wire.where((w) => w == 'start'), hasLength(3));
      // Gemini's acknowledgement for turn 0 arrives after window 2 started.
      now = 5000;
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await flush();
      final ack = c.debugTiming['interrupt_ack_ms']!;
      expect(ack, greaterThanOrEqualTo(0));
      // Paired with window 1 (it opened at ~3000+confirm): 5000 - start.
      expect(ack, greaterThan(1500));
      // Cancelled audio stays blocked.
      await reply(9, 0);
      expect(audio.played.map((p) => p.first), isNot(contains(9)));
    });

    test('late and duplicate acknowledgements are reported unknown, not '
        're-paired', () async {
      final c = build(manual: true);
      await c.start();
      await speak(500, 1000);
      await silence(1000, 1800);
      now = 2000;
      await reply(1, 0);
      audio.audibleCurrent();
      await speak(3000, 3500);
      now = 3900;
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await flush();
      final first = c.debugTiming['interrupt_ack_ms']!;
      expect(first, greaterThanOrEqualTo(0));
      // Duplicate for the same turn, and one for a turn no window targeted.
      transport.emit(const LiveCallInterrupted(turnId: 0));
      transport.emit(const LiveCallInterrupted(turnId: 7));
      await flush();
      expect(c.debugTiming['interrupt_ack_ms'], first);
      final summary = c.debugCallSummary;
      expect(summary['acks_matched'], 1);
      expect(summary['acks_duplicate'], 1);
      expect(summary['acks_unattributed'], 1);
    });

    test('two windows aimed at the same turn: the acknowledgement is '
        'ambiguous and reported unknown', () async {
      final c = build(manual: true);
      await c.start();
      // First request, nothing in flight: window 1 expects no ack.
      await speak(500, 1000);
      await silence(1000, 1800);
      // Resumed while Gemini is still preparing turn 0: window 2 targets 0.
      await speak(1900, 2400);
      await silence(2400, 3200);
      // Resumed again: window 3 also targets turn 0.
      await speak(3300, 3800);
      now = 3900;
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await flush();
      expect(c.debugTiming['interrupt_ack_ms'], -1);
      expect(c.debugCallSummary['acks_ambiguous'], 1);
    });
  });

  group('sustained call summary', () {
    testWidgets('turns 1-2 vs later turns, stalls and missing events are '
        'counted', (tester) async {
      flush = () => tester.pump();
      final c = build();
      await c.start();
      await tester.pump();
      for (var turn = 0; turn < 4; turn++) {
        final base = 1000 + turn * 6000;
        await speak(base, base + 700);
        await silence(base + 700, base + 1500);
        now = base + 1500 + 1000 * (turn + 1); // replies slow down
        await reply(turn + 1, turn);
        now += 120;
        audio.audibleCurrent();
        await tester.pump();
        await complete(c, turn);
      }
      // Fifth request: no reply at all → stall, then a sixth replaces it.
      await speak(30000, 30700);
      await silence(30700, 31500);
      await tester.pump(const Duration(seconds: 11));
      await speak(45000, 45700);
      final s = c.debugCallSummary;
      expect(s['turns'], 5);
      expect(s['audible'], 4);
      expect(s['no_reply'], 1);
      expect(s['stalls'], 1);
      expect(
        s['early_eos_to_first_audio_ms'],
        lessThan(s['late_eos_to_first_audio_ms']!),
      );
      expect(s['early_packet_to_audible_ms'], 120);
      expect(s['late_packet_to_audible_ms'], 120);
      expect(s['missing_playback_start'], 1);
      await c.end();
      c.dispose();
    });
  });
}
