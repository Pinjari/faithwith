// Regressions for the Live Call follow-up work: the first reply after an
// interruption, spoken Stop / Continue, stale audio, Bluetooth route
// transitions and haptics cancellation. Every result here is MOCKED: a fake
// provider session, microphone and audio sink with an injected clock. They pin
// the client state machine, not real Gemini timing or real Android routing.
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice_commands.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

class _CountingHaptics implements LiveCallHaptics {
  int cues = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> cue() async => cues++;
}

void main() {
  late FakeLiveCallTransport transport;
  late FakeLiveCallMicrophone microphone;
  late FakeLiveCallAudioSink audio;
  var now = 0;
  // `pumpEventQueue` never completes inside a widget test's fake clock; those
  // tests swap in `tester.pump`.
  Future<void> Function() flush = pumpEventQueue;
  setUp(() => flush = pumpEventQueue);

  LiveCallController build({LiveCallHapticsDriver? haptics}) {
    now = 0;
    transport = FakeLiveCallTransport();
    microphone = FakeLiveCallMicrophone()..echoCancellation = true;
    audio = FakeLiveCallAudioSink();
    return LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      haptics: haptics,
      connectTimeout: const Duration(seconds: 1),
      clockMs: () => now,
    );
  }

  /// 64 ms PCM16 frames, the Pixel capture cadence.
  Uint8List frame(int amplitude) {
    final out = Uint8List(2048);
    for (var i = 0; i < 1024; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  /// The person talks from [from] to [to] (exclusive) at 64 ms cadence.
  Future<void> speak(int from, int to, {int level = 900}) async {
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame(level));
      await flush();
    }
  }

  /// Silence from [from] up to and including [to].
  Future<void> silence(int from, int to) async {
    for (var t = from; t <= to; t += 64) {
      now = t;
      microphone.emit(frame(0));
      await flush();
    }
  }

  Uint8List chunk(int marker) => Uint8List.fromList([marker, 0]);

  List<int> played() => audio.played.map((c) => c.first).toList();

  Future<void> reply(int marker, int turnId) async {
    transport.emit(LiveCallAudio(chunk(marker), turnId: turnId));
    await flush();
  }

  Future<void> said(String text, {bool finished = false}) async {
    transport.emit(LiveCallUserSpeech(text, finished: finished));
    await flush();
  }

  group('turn tagging', () {
    test('an interruption without its own turnComplete never tags the '
        'replacement as the cancelled turn', () {
      final tagger = LiveCallTurnTagger();
      expect(tagger.content(), 0);
      expect(tagger.interrupted(), 0);
      // Gemini sends the replacement without closing the cancelled turn.
      expect(tagger.content(), 1);
      expect(tagger.turnComplete(), 1);
      expect(tagger.content(), 2);
    });

    test(
      'a turnComplete that closes the cancelled turn is attributed to it',
      () {
        final tagger = LiveCallTurnTagger();
        tagger.content();
        expect(tagger.interrupted(), 0);
        expect(tagger.turnComplete(), 0, reason: 'closes the cancelled turn');
        expect(tagger.content(), 1, reason: 'replacement keeps its new id');
        expect(tagger.turnComplete(), 1);
      },
    );

    test('repeated interrupted events cancel one turn once', () {
      final tagger = LiveCallTurnTagger();
      tagger.content();
      expect(tagger.interrupted(), 0);
      expect(tagger.interrupted(), 0);
      expect(tagger.content(), 1);
    });
  });

  group('first reply after an interruption', () {
    test('while Gemini is still generating: old audio stops at once, the '
        'replacement plays once, and the trace is coherent', () async {
      final controller = build();
      await controller.start();

      // Long answer to question 1 is streaming (turn 0, not complete).
      await reply(1, 0);
      expect(controller.speaking, isTrue);

      // The person asks a different question over it.
      await speak(1000, 2400);
      expect(audio.clears, 1, reason: 'local cutoff stopped playback');
      expect(controller.activity, LiveCallActivity.hearing);
      final cutoff = controller.debugTiming['local_cutoff_ms']!;
      expect(cutoff, inInclusiveRange(160, 260));

      // Gemini interrupts turn 0 and never sends its turnComplete; late audio
      // from before the interruption is still dropped.
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await reply(2, 0);
      expect(audio.played, isEmpty);

      now = 2600;
      await said('Actually, who was Moses?');
      await silence(2600, 3200);
      expect(controller.activity, LiveCallActivity.thinking);

      // Replacement reply (turn 1) arrives and is played.
      now = 4100;
      await reply(3, 1);
      await reply(4, 1);
      expect(played(), [3, 4]);
      now = 4220;
      audio.audible();
      await flush();
      expect(controller.activity, LiveCallActivity.speaking);

      final timing = controller.debugTiming;
      expect(timing['utterance_id'], 1);
      expect(timing['speech_onset_ms'], 1000);
      expect(timing['first_frame_sent_ms'], 0);
      expect(timing['first_interim_text_ms'], 1600);
      expect(timing['eos_count'], 1, reason: 'one end of speech, not repeated');
      expect(timing['first_reply_audio_received_ms'], 3100);
      expect(timing['gap_first_reply_audio_to_audible_ms'], 120);
      for (final entry in timing.entries) {
        // Signed by design: the words may arrive before the local pause.
        if (entry.key == 'transcript_after_eos_ms') continue;
        expect(entry.value, greaterThanOrEqualTo(-1), reason: entry.key);
      }
      expect(timing['transcript_after_eos_ms'], -448);
      controller.dispose();
    });

    test('while Android still plays queued audio after Gemini finished: '
        'the replacement is not mistaken for the old turn', () async {
      final controller = build();
      await controller.start();

      await reply(1, 0);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await flush();
      expect(controller.speaking, isTrue, reason: 'still draining');

      await speak(500, 1500);
      expect(audio.clears, 1);
      await said('Why did he do that?');
      await silence(1500, 2300);

      await reply(9, 0); // a straggler of the finished turn
      expect(audio.played, isEmpty);
      await reply(5, 1);
      expect(played(), [5]);
      controller.dispose();
    });

    test('a late provider interruption after the person finished does not '
        'send the call back to Hearing you', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      await speak(0, 900);
      await said('Tell me about Ruth');
      await silence(900, 1700);
      expect(controller.activity, LiveCallActivity.thinking);

      transport.emit(const LiveCallInterrupted(turnId: 0));
      await flush();
      expect(controller.activity, LiveCallActivity.thinking);
      controller.dispose();
    });

    test('a late transcript after end of speech keeps Thinking and logs one '
        'end of speech', () async {
      final controller = build();
      await controller.start();
      await speak(0, 1200);
      await silence(1200, 2000);
      expect(controller.activity, LiveCallActivity.thinking);

      now = 2600;
      await said('What does grace mean');
      await said('What does grace mean to you?', finished: true);
      expect(controller.activity, LiveCallActivity.thinking);
      expect(controller.debugTiming['eos_count'], 1);
      expect(controller.debugTiming['first_interim_text_ms'], 2600);
      expect(controller.debugTiming['provider_eos_ms'], 2600);

      await reply(1, 0);
      expect(played(), [1]);
      controller.dispose();
    });

    test('a mid-sentence pause before the first reply never drops that '
        'reply (first turn of the call)', () async {
      final controller = build();
      await controller.start();
      await speak(0, 900);
      await silence(900, 1700);
      expect(controller.activity, LiveCallActivity.thinking);
      // The person continues the same question.
      await speak(1800, 2600);
      expect(controller.activity, LiveCallActivity.hearing);
      expect(controller.debugTiming['utterance_id'], 1);
      await said('How do I forgive when it still hurts?');
      await silence(2600, 3400);

      // Gemini treated both halves as one request: turn 0 must play.
      await reply(7, 0);
      expect(played(), [7]);
      controller.dispose();
    });

    test('provider-only words report an unknown onset, never 0 ms', () async {
      final controller = build();
      await controller.start();
      now = 5000;
      await said('Hello');
      expect(controller.debugTiming['first_interim_text_ms'], -1);
      expect(controller.debugTiming['speech_onset_ms'], -1);
      controller.dispose();
    });

    test('five normal and interrupted turns keep independent timing', () async {
      final controller = build();
      await controller.start();
      var expectedId = 0;
      for (var turn = 0; turn < 5; turn++) {
        final base = 10000 * (turn + 1);
        expectedId++;
        await speak(base, base + 1000);
        now = base + 1400;
        await said('Question $turn');
        await silence(base + 1000, base + 1800);
        now = base + 3000;
        await reply(turn * 10, turn);
        audio.audible();
        await flush();
        final timing = controller.debugTiming;
        expect(timing['utterance_id'], expectedId);
        expect(timing['speech_onset_ms'], base);
        expect(timing['eos_count'], 1);
        expect(timing['gap_eos_to_first_reply_audio_ms'], greaterThan(0));
        if (turn.isOdd) {
          // Interrupt every other reply mid-playback.
          await speak(base + 3500, base + 3800);
          expect(controller.speaking, isFalse);
          // The barge-in is its own utterance with its own id.
          expectedId++;
          expect(controller.debugTiming['utterance_id'], expectedId);
          transport.emit(LiveCallInterrupted(turnId: turn));
          await flush();
          await silence(base + 3800, base + 4600);
        } else {
          transport.emit(LiveCallTurnComplete(turnId: turn));
          await flush();
          audio.drain(audio.drainRequests.last);
          await flush();
        }
      }
      expect(controller.debugTiming['utterance_id'], greaterThanOrEqualTo(5));
      controller.dispose();
    });
  });

  group('spoken stop and continue', () {
    test('classifier: standalone commands only', () {
      expect(classifyLiveCallCommand('Stop.'), LiveCallVoiceCommand.stop);
      expect(classifyLiveCallCommand('stop stop'), LiveCallVoiceCommand.stop);
      expect(classifyLiveCallCommand('Please stop'), LiveCallVoiceCommand.stop);
      expect(classifyLiveCallCommand('Continue'), LiveCallVoiceCommand.resume);
      expect(classifyLiveCallCommand('go on'), LiveCallVoiceCommand.resume);
      expect(
        classifyLiveCallCommand('How do I stop worrying?'),
        LiveCallVoiceCommand.none,
      );
      expect(
        classifyLiveCallCommand('Can we continue talking about Job?'),
        LiveCallVoiceCommand.none,
      );
      expect(classifyLiveCallCommand(''), LiveCallVoiceCommand.none);
      // "Wait" usually opens a question; its first fragment never pauses.
      expect(classifyLiveCallCommand('Wait'), LiveCallVoiceCommand.none);
    });

    Future<LiveCallController> speakingCall() async {
      final controller = build();
      await controller.start();
      transport.emit(
        const LiveCallModelSpeech(
          'Grace is a gift. It is not earned. It changes how we live.',
        ),
      );
      await reply(1, 0);
      now = 100;
      audio.audible();
      await flush();
      return controller;
    }

    test('Stop silences at once, shows Paused once recognized, keeps the '
        'call open, and drops the acknowledgement', () async {
      final controller = await speakingCall();
      await speak(2000, 2400);
      expect(audio.clears, 1, reason: 'cut on speech, before any transcript');
      await silence(2400, 3200);
      now = 3300;
      await said('Stop.');
      expect(controller.paused, isTrue);
      expect(controller.activity, LiveCallActivity.paused);
      expect(controller.status, LiveCallStatus.active);
      expect(controller.notice, contains('Paused'));
      expect(controller.pausedReply, isNotNull);

      // Gemini answers "stop" with an acknowledgement: never played.
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await reply(8, 1);
      transport.emit(const LiveCallTurnComplete(turnId: 1));
      await flush();
      expect(audio.played, isEmpty);
      expect(controller.activity, LiveCallActivity.paused);
      controller.dispose();
    });

    test('Stop then Continue (after a long pause) resumes once', () async {
      final controller = await speakingCall();
      await speak(2000, 2400);
      await said('stop');
      await silence(2400, 3200);
      expect(controller.paused, isTrue);
      await reply(8, 1); // acknowledgement, dropped
      transport.emit(const LiveCallTurnComplete(turnId: 1));
      await flush();

      // A long, quiet pause: the call stays paused and open.
      await silence(3300, 20000);
      expect(controller.paused, isTrue);
      expect(controller.status, LiveCallStatus.active);

      await speak(21000, 21600);
      await said('continue');
      await silence(21600, 22400);
      expect(controller.paused, isFalse);
      expect(controller.notice, contains('Continuing'));

      await reply(5, 2);
      await reply(6, 2);
      expect(played(), [
        5,
        6,
      ], reason: 'one continuation, cancelled PCM not replayed');
      controller.dispose();
    });

    test(
      'Stop then a different question answers it and clears the pause',
      () async {
        final controller = await speakingCall();
        await speak(2000, 2400);
        await said('stop');
        await silence(2400, 3200);
        expect(controller.paused, isTrue);

        await speak(5000, 6500);
        await said('What is the Sermon on the Mount?');
        await silence(6500, 7300);
        expect(controller.paused, isFalse);
        expect(controller.pausedReply, isNull);
        await reply(3, 1);
        expect(played(), [3]);
        controller.dispose();
      },
    );

    test('repeated Stop stays paused and plays nothing', () async {
      final controller = await speakingCall();
      await speak(2000, 2400);
      await said('stop');
      await silence(2400, 3200);
      await reply(8, 1);
      await speak(4000, 4400);
      await said('stop');
      await silence(4400, 5200);
      await reply(9, 2);
      expect(controller.paused, isTrue);
      expect(audio.played, isEmpty);
      controller.dispose();
    });

    test('Continue with nothing paused is ordinary speech', () async {
      final controller = build();
      await controller.start();
      await speak(0, 500);
      await said('continue');
      await silence(500, 1300);
      expect(controller.paused, isFalse);
      await reply(4, 0);
      expect(played(), [4]);
      controller.dispose();
    });

    test('"stop" inside a sentence is not a command', () async {
      final controller = await speakingCall();
      await speak(2000, 3600);
      await said('How do I stop being anxious');
      await silence(3600, 4400);
      expect(controller.paused, isFalse);
      await reply(4, 1);
      expect(played(), [4]);
      controller.dispose();
    });

    test('provisional fragments run a command once', () async {
      final controller = await speakingCall();
      await speak(2000, 2400);
      await silence(2400, 3200);
      await said('stop');
      await said('stop', finished: true);
      await said('Stop.');
      expect(controller.paused, isTrue);
      expect(
        controller.lines.where((l) => l.fromUser).length,
        1,
        reason: 'one user line for the command',
      );
      controller.dispose();
    });

    testWidgets('a short barge-in with a late transcript holds the reply '
        'briefly, then plays it if it was not a stop', (tester) async {
      flush = () => tester.pump();
      final controller = await speakingCall();
      await speak(2000, 2400);
      await silence(2400, 3200);
      await reply(4, 1);
      expect(audio.played, isEmpty, reason: 'could still be a "stop"');
      now = 3700;
      await said('Why?');
      expect(played(), [4]);
      controller.dispose();
    });
  });

  group('Bluetooth and audible playback', () {
    testWidgets('queued audio is never Speaking; a silent route offers the '
        'speaker', (tester) async {
      flush = () => tester.pump();
      final controller = build();
      audio.reportsAudibleStart = true;
      await controller.start();
      audio.route('bluetooth');
      await tester.pump();
      expect(controller.bluetoothActive, isTrue);

      await reply(1, 0);
      expect(controller.speaking, isTrue);
      expect(controller.activity, LiveCallActivity.thinking);
      expect(controller.audibleSpeaking, isFalse);

      await tester.pump(const Duration(seconds: 4));
      expect(controller.routeProblem, isTrue);

      await controller.useSpeaker();
      expect(audio.routePreferences, ['speaker']);
      expect(controller.routeProblem, isFalse);
      audio.route('speaker');
      audio.audible();
      await tester.pump();
      expect(controller.activity, LiveCallActivity.speaking);
      expect(controller.bluetoothActive, isFalse);
      controller.dispose();
    });

    testWidgets('a headset connecting mid-reply gets a fresh chance to play', (
      tester,
    ) async {
      flush = () => tester.pump();
      final controller = build();
      audio.reportsAudibleStart = true;
      await controller.start();
      audio.route('speaker');
      await reply(1, 0);
      await tester.pump(const Duration(seconds: 2));
      audio.route('bluetooth');
      await tester.pump(const Duration(seconds: 2));
      expect(controller.routeProblem, isFalse, reason: 'timer restarted');
      audio.audible();
      await tester.pump();
      expect(controller.activity, LiveCallActivity.speaking);
      await tester.pump(const Duration(seconds: 4));
      expect(controller.routeProblem, isFalse);

      // Interruption and Stop work the same on the headset route.
      await speak(9000, 9400);
      expect(audio.clears, 1);
      controller.dispose();
    });
  });

  group('haptics', () {
    test(
      'Stop ends cues at once and a stale audible signal never cues',
      () async {
        final cues = _CountingHaptics();
        final driver = LiveCallHapticsDriver(
          haptics: cues,
          preference: InMemoryLiveCallHapticsPreference(),
          policy: LiveCallHapticsPolicy(progressCueMs: [1], minGapMs: 0),
          playedMs: () async => 1,
        );
        await driver.load();
        final controller = build(haptics: driver);
        await controller.start();
        await reply(1, 0);
        audio.audible();
        await flush();
        expect(cues.cues, 1);

        await speak(2000, 2400);
        await said('stop');
        await silence(2400, 3200);
        expect(controller.paused, isTrue);
        await driver.pollOnce(5000);
        audio.audible();
        await flush();
        expect(cues.cues, 1, reason: 'nothing after the stop');
        controller.dispose();
      },
    );

    test('speech detection ignores a single haptic-length spike', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      now = 500;
      microphone.emit(frame(2500));
      await flush();
      await silence(564, 1000);
      expect(audio.clears, 0);
      expect(controller.speaking, isTrue);
      controller.dispose();
    });
  });
}
