// Quiet speech, interim captions and reply attribution ("apple then moon").
// MOCKED: fake session, microphone and sink with an injected clock. They pin
// the client state machine, not Gemini's own detection or wording.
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
      await pumpEventQueue();
    }
  }

  /// Soft, voice-like speech: the level moves the way a quiet voice does.
  Future<void> whisper(int from, int to) async {
    var i = 0;
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame(const [170, 240, 205, 260, 185][i++ % 5]));
      await pumpEventQueue();
    }
  }

  Future<void> silence(int from, int to, {int level = 0}) async {
    for (var t = from; t <= to; t += 64) {
      now = t;
      microphone.emit(frame(level));
      await pumpEventQueue();
    }
  }

  Future<void> reply(int marker, int turnId) async {
    transport.emit(
      LiveCallAudio(Uint8List.fromList([marker, 0]), turnId: turnId),
    );
    await pumpEventQueue();
  }

  Future<void> words(String text, int turnId) async {
    transport.emit(LiveCallModelSpeech(text, turnId: turnId));
    await pumpEventQueue();
  }

  List<int> played() => audio.played.map((c) => c.first).toList();
  List<String> companionLines(LiveCallController c) => [
    for (final l in c.lines)
      if (!l.fromUser) l.text.trim(),
  ];

  group('quiet speech', () {
    test(
      'soft, sustained speech is detected (it used to be ignored)',
      () async {
        final c = build();
        await c.start();
        await silence(0, 600, level: 40);
        await whisper(700, 1300);
        expect(c.activity, LiveCallActivity.hearing);
        expect(c.debugCallSummary['soft_speech_confirmed'], 1);
        await silence(1300, 2100, level: 40);
        expect(c.activity, LiveCallActivity.thinking);
      },
    );

    test(
      'in manual mode the first soft words reach Gemini via the pre-roll',
      () async {
        final c = build(manual: true);
        await c.start();
        await silence(0, 600, level: 40);
        expect(transport.wire, isEmpty);
        await whisper(700, 1500);
        expect(transport.wire.first, 'start');
        final softSent = transport.sent
            .where((f) => f[0] != 40 && f[0] != 0)
            .length;
        expect(softSent, ((1500 - 700) / 64).ceil(), reason: 'no word lost');
        await silence(1500, 2300, level: 40);
        expect(transport.wire.last, 'end');
      },
    );

    test('a steady hum and a short soft blip never open a turn', () async {
      final c = build(manual: true);
      await c.start();
      await silence(0, 3000, level: 210); // constant hum
      await silence(3100, 3300, level: 40);
      await whisper(3400, 3600); // three frames only
      await silence(3600, 4400, level: 40);
      expect(transport.wire, isEmpty);
      expect(c.activity, LiveCallActivity.listening);
    });

    test(
      'soft speech does not cut a playing reply (echo protection)',
      () async {
        final c = build();
        await c.start();
        await reply(1, 0);
        audio.audibleCurrent();
        await silence(500, 900, level: 40);
        await whisper(1000, 2000);
        expect(audio.clears, 0);
      },
    );

    test('words the local detector missed are counted for tuning', () async {
      final c = build();
      await c.start();
      transport.emit(const LiveCallUserSpeech('hello', interim: true));
      await pumpEventQueue();
      expect(c.debugCallSummary['local_detect_missed'], 1);
    });
  });

  group('interim captions', () {
    test('interim words show at once, update in place, and the final '
        'transcription reconciles them', () async {
      final c = build();
      await c.start();
      await speak(1000, 1400);
      now = 1500;
      transport.emit(const LiveCallUserSpeech('what does', interim: true));
      await pumpEventQueue();
      expect(c.lines.single.text, 'what does');
      expect(c.debugTiming['first_interim_ms'], 500);
      transport.emit(
        const LiveCallUserSpeech('what does grace mean', interim: true),
      );
      await pumpEventQueue();
      expect(c.lines, hasLength(1), reason: 'one caption, updated in place');
      expect(c.lines.single.text, 'what does grace mean');
      // The final transcription corrects the interim words.
      transport.emit(
        const LiveCallUserSpeech('What does grace mean?', finished: true),
      );
      await pumpEventQueue();
      expect(c.lines.single.text, 'What does grace mean?');
      expect(c.debugCallSummary['interim_transcripts'], 2);
    });
  });

  group('mixed replies: apples, then the moon', () {
    test(
      'interrupted while the apple answer is still generating: the late '
      'apple audio and words are dropped, the moon answer plays once',
      () async {
        final c = build();
        await c.start();
        await speak(1000, 2500); // "Tell me everything about apples"
        await silence(2500, 3300);
        expect(c.activity, LiveCallActivity.thinking);
        // Gemini is slow; the person asks something else 3 s later.
        await speak(6300, 7000); // "Give me one fact about the moon"
        // The apple answer (turn 0) starts arriving while they still talk.
        await reply(1, 0);
        await words('Apples come in ', 0);
        await speak(7000, 7600);
        await reply(1, 0);
        await words('many varieties. ', 0);
        await silence(7600, 8400);
        // Gemini finishes the apple turn, then answers the moon (turn 1).
        transport.emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        now = 9000;
        await reply(2, 1);
        await words('The moon has no air. ', 1);
        await reply(2, 1);
        expect(played(), [2, 2]);
        expect(companionLines(c), ['The moon has no air.']);
      },
    );

    test('interrupted while the apple answer is playing: late apple words '
        'never join the moon caption', () async {
      final c = build();
      await c.start();
      await speak(1000, 2000);
      await silence(2000, 2800);
      now = 3000;
      await reply(1, 0);
      await words('Apples are ', 0);
      audio.audibleCurrent();
      await speak(4000, 5200); // barge-in
      expect(audio.clears, 1);
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await pumpEventQueue();
      await silence(5200, 6000);
      now = 6500;
      await reply(2, 1);
      // Output transcription lags: apple words arrive after the moon audio.
      await words('a kind of fruit. ', 0);
      await words('The moon orbits Earth. ', 1);
      transport.emit(const LiveCallTurnComplete(turnId: 0)); // late, ignored
      await pumpEventQueue();
      expect(played(), [2]);
      expect(c.speaking, isTrue);
      expect(companionLines(c).last, 'The moon orbits Earth.');
      expect(companionLines(c).last, isNot(contains('fruit')));
    });

    test(
      'late old-turn audio and words after the replacement starts are dropped',
      () async {
        final c = build();
        await c.start();
        // A general question with no reply yet.
        await speak(1000, 1800); // "Tell me about apples"
        await silence(1800, 2700);
        expect(c.activity, LiveCallActivity.thinking);

        // The provider is slow. The person asks something unrelated and
        // finishes before the old answer's first audio reaches the app.
        await speak(6000, 7000); // "Give me one fact about the moon"
        await silence(7000, 7900);
        now = 8000;

        // The provider starts the replacement turn (its transcript leads its
        // audio). The earlier, merely suspect turn is now known to be a
        // different reply, so late packets of it must be ignored.
        await words('The moon has no air. ', 1);
        await reply(6, 1);
        await reply(5, 0); // late audio of the apple answer
        await words('Apples are a fruit. ', 0);
        transport.emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        expect(played(), [6]);
        expect(companionLines(c), ['The moon has no air.']);
      },
    );

    test('an answer that first arrives after the person finished still '
        'plays (no silent call)', () async {
      final c = build();
      await c.start();
      await speak(1000, 1600);
      await silence(1600, 2400); // no reply for this one
      await speak(6000, 6800);
      await silence(6800, 7600);
      now = 8000;
      await reply(5, 0);
      expect(played(), [5]);
    });

    test(
      'ordinary follow-ups keep their context and their own lines',
      () async {
        final c = build();
        await c.start();
        for (var turn = 0; turn < 3; turn++) {
          final base = 1000 + turn * 6000;
          await speak(base, base + 700);
          await silence(base + 700, base + 1500);
          now = base + 2000;
          await reply(turn + 1, turn);
          await words('Answer $turn. ', turn);
          audio.audibleCurrent();
          transport.emit(LiveCallTurnComplete(turnId: turn));
          await pumpEventQueue();
          audio.drain(c.debugPlaybackTurnId);
          await pumpEventQueue();
        }
        expect(played(), [1, 2, 3]);
        expect(companionLines(c), ['Answer 0.', 'Answer 1.', 'Answer 2.']);
      },
    );

    test('typed while muted during generation: held old audio is dropped, '
        'the typed answer plays once', () async {
      final c = build();
      await c.start();
      await speak(1000, 1600);
      await speak(1600, 2000); // still talking: apple audio is held
      await reply(1, 0);
      await c.setMuted(true);
      expect(await c.sendTypedMessage('One fact about the moon'), isTrue);
      await reply(1, 0); // late apple chunk
      now = 4000;
      await reply(2, 1);
      expect(played(), [2]);
    });
  });
}
