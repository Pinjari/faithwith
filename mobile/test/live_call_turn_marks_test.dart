// Per-turn timing marks and late-caption/attribution regressions for the
// 2026-11-24 latency pass. Every result here is MOCKED: a fake provider
// session, microphone and audio sink driven by an injected clock. They pin the
// client state machine and its content-free marks, not real Gemini timing.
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

  LiveCallController build() {
    now = 0;
    transport = FakeLiveCallTransport();
    microphone = FakeLiveCallMicrophone()..echoCancellation = true;
    audio = FakeLiveCallAudioSink();
    return LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      connectTimeout: const Duration(seconds: 1),
      clockMs: () => now,
    );
  }

  /// 64 ms PCM16 frame at a steady level.
  Uint8List frame(int amplitude) {
    final out = Uint8List(2048);
    for (var i = 0; i < 1024; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  /// Soft speech: alternating levels, the way a quiet voice varies.
  Future<void> speakSoftly(int from, int to) async {
    var i = 0;
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame((i++).isEven ? 190 : 280));
      await pumpEventQueue();
    }
  }

  Future<void> speak(int from, int to, {int level = 900}) async {
    for (var t = from; t < to; t += 64) {
      now = t;
      microphone.emit(frame(level));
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

  Future<void> emit(LiveCallEvent event) async {
    transport.emit(event);
    await pumpEventQueue();
  }

  test(
    'local speech gives immediate orb feedback before any transcript',
    () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1001);
      expect(
        controller.micLevel.value,
        greaterThan(0),
        reason: 'the very first voiced frame moves the orb',
      );
      await speak(1064, 1300);
      expect(
        controller.activity,
        LiveCallActivity.hearing,
        reason: 'confirmed locally (~160 ms), no provider event needed',
      );
      expect(controller.hasInterimTranscript, isFalse);
      controller.dispose();
    },
  );

  test('quiet speech is confirmed and its send marks are recorded', () async {
    final controller = build();
    await controller.start();
    await speakSoftly(1000, 1700);
    expect(controller.isLocalSpeech, isTrue);
    await silence(1700, 2500);
    final timing = controller.debugTiming;
    expect(timing['local_detection_ms'], greaterThanOrEqualTo(0));
    expect(timing['bytes_sent'], greaterThan(0), reason: 'counts only');
    expect(timing['last_frame_sent_ms'], greaterThanOrEqualTo(0));
    expect(timing['mic_gap_max_ms'], 64, reason: 'steady capture cadence');
    expect(controller.debugCallSummary['soft_speech_confirmed'], 1);
    controller.dispose();
  });

  test('a natural pause inside one request stays one utterance', () async {
    final controller = build();
    await controller.start();
    await speak(1000, 1800);
    await silence(1800, 2200); // 400 ms pause: under the 700 ms hold
    await speak(2264, 3000);
    await silence(3000, 3800);
    expect(controller.debugTiming['utterance_id'], 1);
    expect(controller.debugTiming['eos_count'], 1);
    expect(controller.activity, LiveCallActivity.thinking);
    controller.dispose();
  });

  test('the replacement reply\'s words show the moment they arrive, even '
      'before its audio; the cancelled reply\'s late words never do', () async {
    final controller = build();
    await controller.start();
    await emit(LiveCallAudio(chunk(1), turnId: 0));
    await emit(const LiveCallModelSpeech('Psalm twenty three is', turnId: 0));
    expect(controller.speaking, isTrue);

    // Interruption during playback, a different topic.
    await speak(1000, 2000);
    expect(audio.clears, 1);
    await emit(const LiveCallInterrupted(turnId: 0));
    await emit(const LiveCallUserSpeech('Tell me about Ruth', finished: true));
    await silence(2000, 2800);

    // Late words of the cancelled reply: dropped, bound to turn 0.
    await emit(const LiveCallModelSpeech(' a shepherd psalm', turnId: 0));
    // Replacement words before any replacement audio: shown now.
    await emit(const LiveCallModelSpeech('Ruth was loyal', turnId: 1));
    final texts = controller.lines.map((l) => l.text).toList();
    expect(texts.last, 'Ruth was loyal');
    expect(texts.where((t) => t.contains('shepherd')), isEmpty);
    expect(texts.where((t) => t.contains('Ruth was loyal')).length, 1);

    // Exactly one answer plays: the replacement.
    await emit(LiveCallAudio(chunk(2), turnId: 0));
    await emit(LiveCallAudio(chunk(3), turnId: 1));
    expect(played(), [3]);
    expect(controller.debugCallSummary['stale_words_dropped'], 1);
    controller.dispose();
  });

  test(
    'interruption during generation: the superseded answer never plays, '
    'late words stay on their own turn, one answer to the new topic',
    () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await emit(const LiveCallUserSpeech('Who was David?', finished: true));
      await silence(1800, 2600);
      expect(controller.activity, LiveCallActivity.thinking);

      // A new question before any reply arrived, after the 2.5 s resume window.
      await speak(5200, 6000);
      // The old answer's audio arrives while they are still asking: dropped.
      await emit(LiveCallAudio(chunk(1), turnId: 0));
      expect(played(), isEmpty);
      await emit(const LiveCallModelSpeech('David was a king', turnId: 0));
      await emit(
        const LiveCallUserSpeech('What about Esther?', finished: true),
      );
      await silence(6000, 6800);

      await emit(LiveCallAudio(chunk(2), turnId: 1));
      await emit(const LiveCallModelSpeech('Esther was a queen', turnId: 1));
      expect(played(), [2]);
      final texts = controller.lines.map((l) => l.text).toList();
      expect(texts.where((t) => t.contains('David was a king')), isEmpty);
      expect(texts.where((t) => t.contains('Esther was a queen')).length, 1);
      expect(controller.debugCallSummary['pending_cancels'], 1);
      controller.dispose();
    },
  );

  test('transcript snapshot is reused until the transcript changes', () async {
    final controller = build();
    await controller.start();
    final first = controller.lines;
    expect(identical(first, controller.lines), isTrue);
    await emit(const LiveCallUserSpeech('Hello'));
    final second = controller.lines;
    expect(identical(first, second), isFalse);
    expect(second.single.text, 'Hello');
    expect(() => second.add(second.first), throwsUnsupportedError);
    controller.dispose();
  });

  test('call summary compares early and late turns per stage', () async {
    final controller = build();
    await controller.start();
    var at = 1000;
    for (var turn = 0; turn < 4; turn++) {
      await speak(at, at + 640);
      await emit(LiveCallUserSpeech('Question $turn', finished: true));
      await silence(at + 640, at + 1400);
      now = at + 1400 + 300 * (turn + 1); // reply gets slower each turn
      await emit(LiveCallAudio(chunk(turn + 1), turnId: turn));
      now += 50;
      audio.audibleCurrent();
      await pumpEventQueue();
      await emit(LiveCallTurnComplete(turnId: turn));
      audio.drain(audio.drainRequests.last);
      await pumpEventQueue();
      at += 4000;
    }
    final summary = controller.debugCallSummary;
    expect(summary['turns'], 4);
    expect(summary['audible'], 4);
    expect(
      summary['late_eos_to_first_audio_ms']!,
      greaterThan(summary['early_eos_to_first_audio_ms']!),
    );
    expect(summary.containsKey('early_first_transcript_ms'), isTrue);
    expect(summary.containsKey('late_client_hold_ms'), isTrue);
    expect(summary['early_mic_gap_max_ms'], 64);
    controller.dispose();
  });
}
