import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_duplex.dart';
import 'package:christian_companion_app/core/live_call/live_call_safety.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

void main() {
  late List<FakeLiveCallTransport> transports;
  late FakeLiveCallMicrophone microphone;
  late FakeLiveCallAudioSink audio;

  FakeLiveCallTransport transport() => transports.last;

  LiveCallController build({
    LiveCallSafety? safety,
    Future<String?> Function()? prepare,
    List<Object?> connectErrors = const [],
    LiveCallDuplexGuard Function(bool echoCancellationAvailable)? duplexFactory,
    int Function()? clockMs,
  }) {
    transports = [];
    microphone = FakeLiveCallMicrophone();
    audio = FakeLiveCallAudioSink();
    return LiveCallController(
      transportFactory: () {
        final created = FakeLiveCallTransport();
        final index = transports.length;
        if (index < connectErrors.length)
          created.connectError = connectErrors[index];
        transports.add(created);
        return created;
      },
      microphone: microphone,
      audio: audio,
      safety: safety,
      prepare: prepare,
      duplexFactory: duplexFactory,
      connectTimeout: const Duration(seconds: 1),
      clockMs: clockMs,
    );
  }

  Uint8List bytes(int value) => Uint8List.fromList([value]);

  /// Mono PCM16 at [amplitude]; 160 samples is 10 ms at 16 kHz.
  Uint8List pcm(int amplitude, {int samples = 160}) {
    final out = Uint8List(samples * 2);
    for (var i = 0; i < samples; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  /// One 24 kHz playback chunk of [milliseconds].
  Uint8List playback(int amplitude, int milliseconds) =>
      pcm(amplitude, samples: 24 * milliseconds);

  /// A reply whose loudness changes every 100 ms, so the echo path can be
  /// measured from its shape.
  const replyLevels = [6000, 9000, 4000, 7500, 5000, 8500];
  int replyLevel(int atMs) => replyLevels[(atMs ~/ 100) % replyLevels.length];
  Uint8List replyChunk(int atMs) => playback(replyLevel(atMs), 100);

  /// The level the microphone hears at [atMs] from a speaker-to-microphone gain
  /// of [gain]: the reply block that was playing during the captured frame.
  int echoLevel(int atMs, {double gain = 0.5}) {
    final block = (atMs ~/ 10) - 1;
    if (block < 0) return 0;
    return (gain * replyLevels[(block ~/ 10) % replyLevels.length]).round();
  }

  group('connect', () {
    test('a call starts capture only after the session is up', () async {
      final controller = build();
      await controller.start();

      expect(controller.status, LiveCallStatus.active);
      expect(transport().connects, 1);
      expect(audio.starts, 1);
      expect(microphone.starts, 1);
      expect(microphone.stops, 0);
      controller.dispose();
    });

    test('a duplicate start never opens a second session', () async {
      final controller = build();
      await Future.wait([controller.start(), controller.start()]);

      expect(transport().connects, 1);
      expect(transports, hasLength(1));
      expect(microphone.starts, 1);
      controller.dispose();
    });

    test('a denied microphone fails before any session exists', () async {
      final controller = build();
      microphone.permission = false;
      await controller.start();

      expect(controller.status, LiveCallStatus.failed);
      expect(controller.message, contains('Microphone access is off'));
      expect(transports, isEmpty);
      expect(audio.starts, 0);
      controller.dispose();
    });

    test('a quota failure keeps the provider detail offline', () async {
      final controller = build(
        connectErrors: [const LiveCallException(LiveCallFailure.quota)],
      );
      await controller.start();

      expect(controller.status, LiveCallStatus.failed);
      expect(controller.message, contains('quota'));
      expect(microphone.starts, 0);
      controller.dispose();
    });

    test('a failed call needs an explicit new start', () async {
      final controller = build(
        connectErrors: [const LiveCallException(LiveCallFailure.network)],
      );
      await controller.start();
      expect(controller.status, LiveCallStatus.failed);

      // Nothing reconnects by itself.
      await Future<void>.delayed(Duration.zero);
      expect(transports, hasLength(1));

      await controller.start();
      expect(controller.status, LiveCallStatus.active);
      expect(transports, hasLength(2));
      controller.dispose();
    });

    test(
      'a setup problem blocks the call with an actionable message',
      () async {
        final controller = build(
          prepare: () async => 'App Check is not ready.',
        );
        await controller.start();

        expect(controller.status, LiveCallStatus.failed);
        expect(controller.message, 'App Check is not ready.');
        expect(transports, isEmpty);
        controller.dispose();
      },
    );

    test(
      'a transient setup failure can be retried without a restart',
      () async {
        var attempts = 0;
        final controller = build(
          prepare: () async {
            attempts++;
            return attempts == 1 ? 'App Check is not ready.' : null;
          },
        );
        await controller.start();
        expect(controller.status, LiveCallStatus.failed);

        await controller.start();
        expect(controller.status, LiveCallStatus.active);
        expect(attempts, 2);
        controller.dispose();
      },
    );
  });

  group('microphone and playback', () {
    test('captured audio is forwarded while the call is live', () async {
      final controller = build();
      await controller.start();

      microphone.emit(bytes(1));
      await pumpEventQueue();
      expect(transport().sent, hasLength(1));
      controller.dispose();
    });

    test('without echo cancellation the echo is withheld and a normal-volume '
        'barge-in still reaches the provider', () async {
      var now = 0;
      final controller = build(
        duplexFactory: (aec) => LiveCallDuplexGuard(
          echoCancellationAvailable: aec,
          clockMs: () => now,
        ),
      );
      microphone.echoCancellation = false;
      await controller.start();

      expect(microphone.capabilityQueries, 1);
      expect(controller.echoLimited, isTrue);

      // Plays a reply whose loudness keeps changing, while the microphone
      // hears it back at half level: what the emulator does without an echo
      // canceller.
      Future<void> play(int fromMs, int toMs, {int voiceLevel = 0}) async {
        for (var t = fromMs; t < toMs; t += 10) {
          now = t;
          if (t % 100 == 0) {
            transport().emit(LiveCallAudio(replyChunk(t)));
            await pumpEventQueue();
          }
          final echo = echoLevel(t);
          final level = voiceLevel == 0
              ? echo
              : math.sqrt(echo * echo + voiceLevel * voiceLevel).round();
          microphone.emit(pcm(level));
          await pumpEventQueue();
        }
      }

      await play(0, 2000);
      expect(transport().sent, isEmpty, reason: 'echo only');

      // The user talks over the reply: comparable in loudness to the echo.
      await play(2000, 2600, voiceLevel: 3200);
      expect(transport().sent, isNotEmpty, reason: 'barge-in');

      transport().emit(const LiveCallInterrupted());
      await pumpEventQueue();
      expect(controller.interruptions, 1);
      expect(audio.clears, 1);
      controller.dispose();
    });

    test(
      'a platform echo canceller leaves the microphone stream untouched',
      () async {
        final controller = build();
        microphone.echoCancellation = true;
        await controller.start();

        expect(controller.echoLimited, isFalse);
        transport().emit(LiveCallAudio(playback(8000, 2000)));
        await pumpEventQueue();
        microphone.emit(pcm(2400));
        await pumpEventQueue();

        expect(transport().sent, hasLength(1));
        controller.dispose();
      },
    );

    test(
      'a barge-in clears queued playback and resets the echo window',
      () async {
        final controller = build();
        await controller.start();

        transport().emit(LiveCallAudio(playback(8000, 2000)));
        await pumpEventQueue();
        expect(controller.speaking, isTrue);

        transport().emit(const LiveCallInterrupted());
        await pumpEventQueue();

        expect(audio.clears, 1);
        expect(audio.played, isEmpty);
        expect(controller.speaking, isFalse);
        controller.dispose();
      },
    );

    test('mute stops capture and unmute starts it again', () async {
      final controller = build();
      await controller.start();

      await controller.setMuted(true);
      expect(controller.status, LiveCallStatus.muted);
      expect(microphone.stops, 1);
      microphone.emit(bytes(2));
      await pumpEventQueue();
      expect(transport().sent, isEmpty);

      await controller.setMuted(false);
      expect(controller.status, LiveCallStatus.active);
      expect(microphone.starts, 2);
      microphone.emit(bytes(3));
      await pumpEventQueue();
      expect(transport().sent, hasLength(1));
      controller.dispose();
    });

    test('mute is ignored outside a live call', () async {
      final controller = build();
      await controller.setMuted(true);
      expect(controller.status, LiveCallStatus.idle);
      expect(microphone.starts, 0);
      controller.dispose();
    });

    test(
      'provider completion keeps Speaking until native playback drains',
      () async {
        final controller = build();
        await controller.start();

        transport().emit(LiveCallAudio(bytes(7)));
        await pumpEventQueue();
        expect(audio.played, hasLength(1));
        expect(controller.speaking, isTrue);

        transport().emit(const LiveCallTurnComplete());
        await pumpEventQueue();

        expect(controller.speaking, isTrue);
        expect(audio.drainRequests, hasLength(1));
        final turnId = audio.drainRequests.single;
        audio.drain(turnId);
        await pumpEventQueue();
        expect(controller.speaking, isFalse);
        controller.dispose();
      },
    );

    test('playback drain before turnComplete keeps Speaking visible', () async {
      final controller = build();
      await controller.start();
      transport().emit(LiveCallAudio(bytes(7)));
      await pumpEventQueue();
      final turnId = controller.debugPlaybackTurnId;
      audio.drain(turnId);
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      transport().emit(const LiveCallTurnComplete());
      await pumpEventQueue();
      expect(controller.speaking, isFalse);
      controller.dispose();
    });

    test('a stale provider completion never ends the current turn', () async {
      final controller = build();
      await controller.start();

      transport().emit(LiveCallAudio(bytes(7), turnId: 7));
      await pumpEventQueue();
      final turnId = controller.debugPlaybackTurnId;
      expect(controller.speaking, isTrue);

      // A late completion for the previous provider turn is ignored.
      transport().emit(const LiveCallTurnComplete(turnId: 6));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);
      expect(audio.drainRequests, isEmpty);

      // The current turn's completion still drains normally.
      transport().emit(const LiveCallTurnComplete(turnId: 7));
      await pumpEventQueue();
      expect(audio.drainRequests, [turnId]);
      audio.drain(turnId);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);
      controller.dispose();
    });

    test('a new provider turn invalidates the prior drain callback', () async {
      final controller = build();
      await controller.start();

      transport().emit(LiveCallAudio(bytes(1), turnId: 1));
      await pumpEventQueue();
      final firstTurn = controller.debugPlaybackTurnId;
      transport().emit(const LiveCallTurnComplete(turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      // The next provider turn begins before the device drains the first.
      transport().emit(LiveCallAudio(bytes(2), turnId: 2));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      audio.drain(firstTurn);
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      transport().emit(const LiveCallTurnComplete(turnId: 2));
      await pumpEventQueue();
      final secondTurn = controller.debugPlaybackTurnId;
      expect(secondTurn, isNot(firstTurn));
      audio.drain(secondTurn);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);
      controller.dispose();
    });

    test('an interruption drops queued audio and notes it', () async {
      final controller = build();
      await controller.start();

      transport().emit(LiveCallAudio(bytes(1)));
      transport().emit(LiveCallAudio(bytes(2)));
      await pumpEventQueue();
      expect(audio.played, hasLength(2));
      transport().emit(const LiveCallTurnComplete());
      await pumpEventQueue();
      final interruptedTurnId = audio.drainRequests.single;

      transport().emit(const LiveCallInterrupted());
      await pumpEventQueue();

      expect(audio.clears, 1);
      expect(audio.played, isEmpty);
      expect(controller.interruptions, 1);
      expect(controller.speaking, isFalse);
      expect(controller.notice, contains('interrupted'));
      expect(controller.status, LiveCallStatus.active);

      // Both prior-turn callbacks are stale after the interruption.
      audio.drain(interruptedTurnId);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);

      // The interrupted turn never resumes: only the new turn's audio plays,
      // once, in order.
      transport().emit(LiveCallAudio(bytes(3)));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);
      audio.drain(interruptedTurnId);
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      transport().emit(const LiveCallTurnComplete());
      await pumpEventQueue();
      expect(controller.speaking, isTrue);
      final replacementTurnId = audio.drainRequests.last;
      expect(replacementTurnId, isNot(interruptedTurnId));
      audio.drain(replacementTurnId);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);

      // The interrupted turn never resumes: only the new turn's audio plays,
      // once, in order.
      transport().emit(LiveCallAudio(bytes(4)));
      await pumpEventQueue();
      expect(audio.played, hasLength(2));
      expect(audio.played.map((chunk) => chunk.single), [3, 4]);
      controller.dispose();
    });

    test(
      'an early interruption flushes and late old-turn audio never resumes',
      () async {
        final controller = build();
        await controller.start();

        // The provider is still generating: two chunks are queued and playing.
        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        transport().emit(LiveCallAudio(bytes(2), turnId: 0));
        await pumpEventQueue();
        expect(audio.played, hasLength(2));
        expect(controller.speaking, isTrue);

        // Barge-in mid-generation.
        transport().emit(const LiveCallInterrupted());
        await pumpEventQueue();
        expect(audio.clears, 1);
        expect(audio.played, isEmpty);
        expect(controller.speaking, isFalse);
        expect(controller.interruptions, 1);

        // Late chunks of the cancelled reply must not restart playback.
        transport().emit(LiveCallAudio(bytes(3), turnId: 0));
        await pumpEventQueue();
        expect(audio.played, isEmpty);
        expect(controller.speaking, isFalse);

        // The provider closes the cancelled turn, then the replacement plays.
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        transport().emit(LiveCallAudio(bytes(4), turnId: 1));
        await pumpEventQueue();
        expect(controller.speaking, isTrue);
        expect(audio.played.map((chunk) => chunk.single), [4]);
        controller.dispose();
      },
    );

    test('interruption while queued audio drains after turnComplete', () async {
      final controller = build();
      await controller.start();

      transport().emit(LiveCallAudio(bytes(1), turnId: 0));
      await pumpEventQueue();
      transport().emit(const LiveCallTurnComplete(turnId: 0));
      await pumpEventQueue();
      // Provider finished sending; the device is still playing queued audio.
      expect(controller.speaking, isTrue);
      final staleDrainId = audio.drainRequests.last;

      transport().emit(const LiveCallInterrupted());
      await pumpEventQueue();
      expect(audio.clears, 1);
      expect(controller.speaking, isFalse);

      // The cancelled turn's drain callback is stale and must not complete it.
      audio.drain(staleDrainId);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);

      // Late old-turn audio after the flush is dropped, not replayed.
      transport().emit(LiveCallAudio(bytes(2), turnId: 0));
      await pumpEventQueue();
      expect(audio.played, isEmpty);
      expect(controller.speaking, isFalse);
      controller.dispose();
    });

    test('a provider close ends the call and releases everything', () async {
      final controller = build();
      await controller.start();

      transport().emit(const LiveCallEnded(LiveCallFailure.network));
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.disconnected);
      expect(controller.message, contains('lost its connection'));
      expect(transport().closes, 1);
      expect(microphone.stops, 1);
      expect(audio.releases, 1);
      expect(audio.onPlaybackDrained, isNull);
      controller.dispose();
    });

    test('a stream error ends the call once', () async {
      final controller = build();
      await controller.start();

      transport().emitError(StateError('socket closed'));
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.disconnected);
      expect(transport().closes, 1);
      controller.dispose();
    });

    test('a device playback failure ends the call honestly', () async {
      final controller = build();
      await controller.start();

      audio.fail();
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.failed);
      expect(controller.message, contains('speaker could not start'));
      expect(audio.releases, 1);
      expect(transport().closes, 1);
      controller.dispose();
    });

    test(
      'a normal provider close is not reported as a connection loss',
      () async {
        final controller = build();
        await controller.start();

        transport().emit(const LiveCallEnded());
        await pumpEventQueue();

        expect(controller.status, LiveCallStatus.disconnected);
        expect(
          controller.message,
          'The call ended. Start a new call to continue.',
        );
        controller.dispose();
      },
    );

    test(
      'a session ending soon stops the call instead of reconnecting',
      () async {
        final controller = build();
        await controller.start();

        transport().emit(const LiveCallEndingSoon(Duration(seconds: 20)));
        await pumpEventQueue();

        expect(controller.status, LiveCallStatus.disconnected);
        expect(controller.message, contains('time limit'));
        expect(transports, hasLength(1));
        controller.dispose();
      },
    );
  });

  group('transcript', () {
    test(
      'turns accumulate and a normal sentence keeps the call open',
      () async {
        final controller = build();
        await controller.start();

        transport().emit(const LiveCallUserSpeech('I am tired today.'));
        transport().emit(const LiveCallUserSpeech(' Work was long.'));
        transport().emit(const LiveCallModelSpeech('That sounds heavy.'));
        await pumpEventQueue();

        expect(controller.status, LiveCallStatus.active);
        expect(controller.lines.map((line) => line.fromUser), [true, false]);
        expect(controller.lines.first.text, 'I am tired today. Work was long.');
        expect(controller.lines.last.text, 'That sounds heavy.');
        controller.dispose();
      },
    );

    test('a completed turn starts a fresh line', () async {
      final controller = build();
      await controller.start();

      transport().emit(const LiveCallUserSpeech('Hello.'));
      transport().emit(const LiveCallTurnComplete());
      transport().emit(const LiveCallUserSpeech('Are you there?'));
      await pumpEventQueue();

      expect(controller.lines, hasLength(2));
      expect(controller.lines.last.text, 'Are you there?');
      controller.dispose();
    });

    test('interleaved model transcription keeps one user utterance', () async {
      final controller = build();
      await controller.start();

      // User fragments and model transcription arrive without a guaranteed
      // ordering; the user's line must not be split by the model's.
      transport().emit(const LiveCallUserSpeech('I want'));
      transport().emit(const LiveCallModelSpeech('That sounds'));
      transport().emit(const LiveCallUserSpeech(' to pray'));
      transport().emit(const LiveCallModelSpeech(' heavy.'));
      await pumpEventQueue();

      final userLines = controller.lines
          .where((line) => line.fromUser)
          .toList();
      expect(userLines, hasLength(1));
      expect(userLines.single.text, 'I want to pray');
      controller.dispose();
    });

    test(
      'barge-in fragments stay one utterance across the interruption',
      () async {
        final controller = build();
        await controller.start();

        // A reply is playing, then the user barges in.
        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        transport().emit(const LiveCallModelSpeech('Let me answer'));
        await pumpEventQueue();
        transport().emit(const LiveCallInterrupted());
        await pumpEventQueue();

        // The barge-in arrives as fragments; the completion that closes the
        // cancelled turn must not split them into separate lines.
        transport().emit(const LiveCallUserSpeech('Wait, '));
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        transport().emit(const LiveCallUserSpeech('I meant today'));
        await pumpEventQueue();

        final userLines = controller.lines
            .where((line) => line.fromUser)
            .toList();
        expect(userLines, hasLength(1));
        expect(userLines.single.text, 'Wait, I meant today');

        // The replacement reply finalizes the utterance at its turn boundary.
        transport().emit(LiveCallAudio(bytes(2), turnId: 1));
        transport().emit(const LiveCallTurnComplete(turnId: 1));
        transport().emit(const LiveCallUserSpeech('Next question'));
        await pumpEventQueue();
        expect(controller.lines.where((line) => line.fromUser), hasLength(2));
        expect(controller.lines.last.text, 'Next question');
        controller.dispose();
      },
    );
  });

  group('local speech and turn timing', () {
    test(
      'speech is acknowledged at once and finalizes on a natural pause',
      () async {
        var now = 0;
        final controller = build(clockMs: () => now);
        await controller.start();
        expect(controller.activity, LiveCallActivity.listening);

        now = 100;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 160;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.listening);

        now = 270;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.hearing);
        expect(controller.debugTiming['speech_onset_ms'], 100);
        expect(controller.debugTiming['speech_detect_ms'], 170);
        expect(controller.debugTiming['first_frame_ms'], 0);

        transport().emit(const LiveCallUserSpeech('Hello '));
        transport().emit(const LiveCallUserSpeech('there.'));
        await pumpEventQueue();
        expect(
          controller.lines.where((line) => line.fromUser).single.text,
          'Hello there.',
        );

        // A short pause is not the end of the utterance.
        now = 600;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.hearing);

        now = 1100;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.thinking);
        expect(controller.debugTiming['eos_ms'], 1000);

        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.speaking);
        audio.drain(controller.debugPlaybackTurnId);
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.listening);
        controller.dispose();
      },
    );

    test('fragment deltas keep words joined and spaces at new words', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      await controller.start();

      now = 100;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      now = 200;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      now = 270;
      microphone.emit(pcm(3000));
      await pumpEventQueue();

      for (final part in const [
        'He',
        'llo',
        ', can',
        ' you',
        ' hear',
        ' me?',
      ]) {
        transport().emit(LiveCallUserSpeech(part));
      }
      await pumpEventQueue();
      expect(
        controller.lines.where((line) => line.fromUser).single.text,
        'Hello, can you hear me?',
      );
      controller.dispose();
    });

    test(
      'a local cutoff stops audio while Gemini is still generating',
      () async {
        var now = 0;
        final controller = build(clockMs: () => now);
        await controller.start();

        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        await pumpEventQueue();
        expect(controller.speaking, isTrue);

        now = 100;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 160;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 270;
        microphone.emit(pcm(3000));
        await pumpEventQueue();

        expect(audio.clears, 1);
        expect(controller.speaking, isFalse);
        expect(controller.activity, LiveCallActivity.hearing);
        expect(controller.interruptions, 1);
        expect(controller.debugTiming['local_cutoffs'], 1);

        // Late old-turn audio cannot resume playback.
        transport().emit(LiveCallAudio(bytes(2), turnId: 0));
        await pumpEventQueue();
        expect(audio.played, isEmpty);
        expect(controller.speaking, isFalse);

        // The provider's later event only adds timing; it does not flush twice.
        transport().emit(const LiveCallInterrupted());
        await pumpEventQueue();
        expect(audio.clears, 1);
        expect(controller.interruptions, 1);

        // The person finishes their new question (700 ms natural pause).
        now = 1000;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.thinking);

        transport().emit(const LiveCallUserSpeech('What about Moses?'));
        await pumpEventQueue();
        // The replacement turn is heard once.
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        transport().emit(LiveCallAudio(bytes(3), turnId: 1));
        await pumpEventQueue();
        expect(audio.played.map((chunk) => chunk.single), [3]);
        expect(controller.speaking, isTrue);
        controller.dispose();
      },
    );

    test(
      'a local cutoff stops queued audio after the provider finished',
      () async {
        var now = 0;
        final controller = build(clockMs: () => now);
        await controller.start();

        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        await pumpEventQueue();
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        final staleDrainId = audio.drainRequests.last;
        expect(controller.speaking, isTrue);

        now = 100;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 160;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 270;
        microphone.emit(pcm(3000));
        await pumpEventQueue();

        expect(audio.clears, 1);
        expect(controller.speaking, isFalse);
        expect(controller.activity, LiveCallActivity.hearing);

        audio.drain(staleDrainId);
        await pumpEventQueue();
        expect(controller.speaking, isFalse);

        transport().emit(LiveCallAudio(bytes(2), turnId: 0));
        await pumpEventQueue();
        expect(audio.played, isEmpty);

        transport().emit(const LiveCallUserSpeech('What about Moses?'));
        await pumpEventQueue();
        now = 1000;
        microphone.emit(pcm(0));
        await pumpEventQueue();

        transport().emit(LiveCallAudio(bytes(3), turnId: 1));
        await pumpEventQueue();
        expect(audio.played.map((chunk) => chunk.single), [3]);
        controller.dispose();
      },
    );

    test(
      'speaker bleed and a one-off haptic buzz do not cut off the reply',
      () async {
        var now = 0;
        final controller = build(
          clockMs: () => now,
          duplexFactory: (_) => LiveCallDuplexGuard(
            echoCancellationAvailable: true,
            clockMs: () => now,
          ),
        );
        microphone.echoCancellation = true;
        await controller.start();

        // A loud reply sets the echo reference. Mic frames below it are echo,
        // even when they last longer than the speech hold.
        transport().emit(LiveCallAudio(pcm(2000, samples: 24000)));
        await pumpEventQueue();
        expect(controller.speaking, isTrue);

        // Ordinary speaker bleed through platform AEC (approx 200 RMS) does not cut off.
        now = 100;
        microphone.emit(pcm(200));
        await pumpEventQueue();
        now = 180;
        microphone.emit(pcm(200));
        await pumpEventQueue();
        now = 300;
        microphone.emit(pcm(200));
        await pumpEventQueue();
        expect(audio.clears, 0);
        expect(controller.speaking, isTrue);

        // A single loud frame (a vibration or a knock) is never confirmed.
        now = 400;
        microphone.emit(pcm(4000));
        await pumpEventQueue();
        now = 500;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        now = 600;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(audio.clears, 0);

        // Sustained voice above the echo is a real barge-in.
        now = 700;
        microphone.emit(pcm(4000));
        await pumpEventQueue();
        now = 800;
        microphone.emit(pcm(4000));
        await pumpEventQueue();
        now = 920;
        microphone.emit(pcm(4000));
        await pumpEventQueue();
        expect(audio.clears, 1);
        expect(controller.interruptions, 1);
        controller.dispose();
      },
    );

    test(
      'consecutive turns maintain independent timing markers and correlate IDs',
      () async {
        var now = 0;
        final controller = build(clockMs: () => now);
        await controller.start();

        // ---- Turn 1 ----
        now = 100;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 200;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 270;
        microphone.emit(pcm(3000));
        await pumpEventQueue();

        expect(controller.activity, LiveCallActivity.hearing);
        expect(controller.debugTiming['utterance_id'], 1);
        expect(controller.debugTiming['speech_onset_ms'], 100);
        expect(controller.debugTiming['speech_detect_ms'], 170);
        expect(controller.debugTiming['first_frame_ms'], 0);

        now = 350;
        transport().emit(const LiveCallUserSpeech('Lord hear my prayer'));
        await pumpEventQueue();
        expect(controller.debugTiming['first_interim_ms'], 250);
        expect(controller.debugTiming['gap_first_frame_to_interim_ms'], 250);

        now = 1070; // 800 ms silence (> 700 ms silence hold)
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.thinking);
        expect(controller.debugTiming['local_eos_ms'], 970);

        now = 1400; // First reply audio received over socket
        transport().emit(LiveCallAudio(bytes(1), turnId: 0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.speaking);
        expect(controller.debugTiming['first_reply_audio_received_ms'], 1300);
        expect(controller.debugTiming['gap_eos_to_first_reply_audio_ms'], 330);

        now = 1500; // First audible playback
        audio.onAudibleStart?.call(null);
        await pumpEventQueue();
        expect(controller.debugTiming['first_audible_playback_ms'], 430);
        expect(
          controller.debugTiming['gap_first_reply_audio_to_audible_ms'],
          100,
        );
        expect(controller.debugTiming['gap_eos_to_audible_ms'], 430);

        audio.drain(controller.debugPlaybackTurnId);
        transport().emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.listening);

        // ---- Turn 2 (consecutive turn on same call) ----
        now = 5000;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 5100;
        microphone.emit(pcm(3000));
        await pumpEventQueue();
        now = 5170;
        microphone.emit(pcm(3000));
        await pumpEventQueue();

        // Verify independent timing markers: NO REUSE of Turn 1 timestamps!
        expect(controller.debugTiming['utterance_id'], 2);
        expect(controller.debugTiming['speech_onset_ms'], 5000);
        expect(controller.debugTiming['speech_detect_ms'], 170);
        expect(controller.debugTiming['first_frame_ms'], 0);
        expect(controller.debugTiming['gap_onset_to_detection_ms'], 170);

        now = 5300;
        transport().emit(const LiveCallUserSpeech('Amen'));
        await pumpEventQueue();
        expect(controller.debugTiming['first_interim_ms'], 300);
        expect(controller.debugTiming['gap_first_frame_to_interim_ms'], 300);

        now = 6000;
        microphone.emit(pcm(0));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.thinking);
        expect(controller.debugTiming['local_eos_ms'], 1000);

        now = 6350;
        transport().emit(LiveCallAudio(bytes(2), turnId: 1));
        await pumpEventQueue();
        expect(controller.debugTiming['provider_turn_id'], 1);
        expect(controller.debugTiming['first_reply_audio_received_ms'], 1350);
        expect(controller.debugTiming['gap_eos_to_first_reply_audio_ms'], 350);

        now = 6450;
        audio.onAudibleStart?.call(null);
        await pumpEventQueue();
        expect(controller.debugTiming['first_audible_playback_ms'], 450);
        expect(
          controller.debugTiming['gap_first_reply_audio_to_audible_ms'],
          100,
        );
        expect(controller.debugTiming['gap_eos_to_audible_ms'], 450);

        controller.dispose();
      },
    );

    test('partial transcript updates, revisions, and word-overlap merge into one line without duplicates', () async {
      final controller = build();
      await controller.start();

      // Cumulative updates
      transport().emit(const LiveCallUserSpeech('The'));
      transport().emit(const LiveCallUserSpeech('The Lord'));
      transport().emit(const LiveCallUserSpeech('The Lord is'));
      await pumpEventQueue();

      // Streaming chunk with word overlap ('is my shepherd')
      transport().emit(const LiveCallUserSpeech('is my shepherd'));
      await pumpEventQueue();

      // Partial revision ('shepherd, I shall not want')
      transport().emit(
        const LiveCallUserSpeech('my shepherd, I shall not want'),
      );
      await pumpEventQueue();

      final userLines = controller.lines.where((l) => l.fromUser).toList();
      expect(userLines, hasLength(1));
      expect(
        userLines.single.text,
        'The Lord is my shepherd, I shall not want',
      );
      // Verify no duplicate words like 'The Lord is is my shepherd'
      expect(userLines.single.text, isNot(contains('is is')));
      expect(userLines.single.text, isNot(contains('shepherd my')));

      controller.dispose();
    });

    test('natural pause mid-sentence preserves Hearing you and avoids split utterances', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      await controller.start();

      // First part of sentence
      now = 100;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      now = 200;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      now = 270;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.hearing);
      expect(controller.isLocalSpeech, isTrue);

      // Natural pause: 300 ms silence
      now = 570;
      microphone.emit(pcm(0));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.hearing);
      expect(controller.micLevel.value, 0);

      // Resume speaking part 2 of same sentence
      now = 650;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.hearing);

      // Natural pause completed (> 700 ms silence)
      now = 1400;
      microphone.emit(pcm(0));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.thinking);
      expect(controller.isWaitingForReply, isTrue);

      // User adds a follow-up thought before companion replies. A single
      // frame is not speech (a tick or a cough); two frames over the hold are.
      now = 1600;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.thinking);
      now = 1770;
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.hearing);
      // Same request: the utterance keeps its id and onset.
      expect(controller.debugTiming['utterance_id'], 1);
      expect(controller.debugTiming['speech_onset_ms'], 100);
      expect(
        controller.debugTiming['eos_ms'],
        -1,
      ); // EOS reset for continued speech

      controller.dispose();
    });

    test('cancelled audio arriving late remains blocked until provider turn boundary', () async {
      final controller = build();
      await controller.start();

      // Companion begins speaking Turn 0
      transport().emit(LiveCallAudio(bytes(1), turnId: 0));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      // User barges in
      microphone.emit(pcm(3000));
      await pumpEventQueue();
      // Provider barge-in event
      transport().emit(const LiveCallInterrupted());
      await pumpEventQueue();
      expect(audio.clears, 1);
      expect(controller.speaking, isFalse);

      // User speech arrives and is finalized mid-interruption
      transport().emit(
        const LiveCallUserSpeech('Wait, tell me about grace', finished: true),
      );
      await pumpEventQueue();

      // Late cancelled chunk for Turn 0 arrives: must be DROPPED!
      transport().emit(LiveCallAudio(bytes(99), turnId: 0));
      await pumpEventQueue();
      expect(audio.played, isEmpty);
      expect(controller.speaking, isFalse);

      // Another late chunk for Turn 0 arrives: still DROPPED!
      transport().emit(LiveCallAudio(bytes(98), turnId: 0));
      await pumpEventQueue();
      expect(audio.played, isEmpty);
      expect(controller.speaking, isFalse);

      // Matching provider boundary closes Turn 0
      transport().emit(const LiveCallTurnComplete(turnId: 0));
      await pumpEventQueue();

      // New replacement reply for Turn 1 arrives: must PLAY!
      transport().emit(LiveCallAudio(bytes(2), turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);
      expect(audio.played.map((c) => c.single), [2]);

      controller.dispose();
    });
  });

  group('safety', () {
    test('relay safety guidance stops audio without a transcript lookup', () async {
      final controller = build(
        safety: LiveCallSafety(crisisLookup: (_) async {
          fail('Relay safety guidance must not look up the transcript');
        }),
      );
      await controller.start();
      transport().emit(const LiveCallSafetyStop('Contact local emergency services.'));
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.ended);
      expect(controller.crisisGuidance, 'Contact local emergency services.');
      expect(microphone.stops, 1);
      expect(audio.clears, greaterThanOrEqualTo(1));
      controller.dispose();
    });

    test('crisis words end the call and attach Worker guidance', () async {
      var lookups = 0;
      final controller = build(
        safety: LiveCallSafety(
          crisisLookup: (transcript) async {
            lookups++;
            expect(transcript, contains('want to die'));
            return 'Server crisis guidance.';
          },
        ),
      );
      await controller.start();

      transport().emit(const LiveCallUserSpeech('I want to die'));
      await pumpEventQueue();

      expect(lookups, 1);
      expect(controller.status, LiveCallStatus.ended);
      expect(controller.crisisGuidance, 'Server crisis guidance.');
      // Audio stops before the guidance is fetched.
      expect(transport().closes, 1);
      expect(microphone.stops, 1);
      controller.dispose();
    });

    test(
      'crisis still shows guidance when the Worker is unreachable',
      () async {
        final controller = build(
          safety: LiveCallSafety(
            crisisLookup: (transcript) async => throw StateError('offline'),
          ),
        );
        await controller.start();

        transport().emit(const LiveCallUserSpeech('I have been self-harming'));
        await pumpEventQueue();

        expect(controller.status, LiveCallStatus.ended);
        expect(controller.crisisGuidance, LiveCallSafety.fallbackGuidance);
        controller.dispose();
      },
    );

    test('a spoken citation ends the call before it continues', () async {
      final controller = build();
      await controller.start();

      transport().emit(
        const LiveCallModelSpeech('As it says in Psalm 23:1, the Lord is my'),
      );
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.ended);
      expect(controller.message, contains('could not be verified'));
      expect(audio.clears, greaterThanOrEqualTo(1));
      controller.dispose();
    });

    test(
      'a verified caption citation keeps the call active and the reply guarded',
      () async {
        final controller = build();
        await controller.start();
        transport().emit(
          const LiveCallModelSpeech(
            'Paul encourages us to pray with thanksgiving.',
            finished: true,
            turnId: 1,
            verifiedCitation: 'Philippians 4:6-7 (BSB)',
          ),
        );
        await pumpEventQueue();
        expect(controller.status, LiveCallStatus.active);
        expect(
          controller.lines.last.text,
          startsWith('Philippians 4:6-7 (BSB).'),
        );
        transport().emit(
          const LiveCallModelSpeech(
            'I am the Lord your God.',
            finished: true,
            turnId: 2,
            verifiedCitation: 'Philippians 4:6-7 (BSB)',
          ),
        );
        await pumpEventQueue();
        expect(controller.status, LiveCallStatus.ended);
        controller.dispose();
      },
    );

    test('divine impersonation ends the call', () async {
      final controller = build();
      await controller.start();

      transport().emit(
        const LiveCallModelSpeech('I am the Lord your God, and I say to you'),
      );
      await pumpEventQueue();

      expect(controller.status, LiveCallStatus.ended);
      controller.dispose();
    });

    test('pilot crisis screening retains its local triggers', () {
      final safety = LiveCallSafety();
      for (final text in [
        'I want to die',
        'I have been thinking about suicide',
        'my husband is hurting me',
        'domestic violence',
        'I don’t want to live',
      ]) {
        expect(safety.isCrisis(text), isTrue, reason: text);
      }
      for (final text in [
        'I am tired',
        'I had a hard day at work',
        'help me pray about my job',
      ]) {
        expect(safety.isCrisis(text), isFalse, reason: text);
      }
    });

    test('a reference without a verse is not treated as unverified', () {
      final safety = LiveCallSafety();
      expect(
        safety.isUnsafeSpokenText('Psalm 23 is a picture of care.'),
        isFalse,
      );
      expect(
        safety.isUnsafeSpokenText('John 3:16 says God loved the world'),
        isTrue,
      );
    });
  });

  group('cleanup', () {
    test('ending twice releases the session once', () async {
      final controller = build();
      await controller.start();

      await controller.end();
      await controller.end();

      expect(controller.status, LiveCallStatus.ended);
      expect(transport().closes, 1);
      controller.dispose();
    });

    test('dispose stops the microphone, playback and session', () async {
      final controller = build();
      await controller.start();

      controller.dispose();
      await pumpEventQueue();

      expect(microphone.stops, 1);
      expect(audio.releases, 1);
      expect(transport().closes, 1);
    });

    test('the live state clears before the devices are released', () async {
      final controller = build();
      await controller.start();

      final ending = controller.end();
      // The status is already terminal on the same turn: the UI never shows a
      // call that is being torn down as live.
      expect(controller.status, LiveCallStatus.ended);
      expect(controller.isActive, isFalse);
      await ending;
      controller.dispose();
    });

    test('concurrent ends release the devices once', () async {
      final controller = build();
      await controller.start();

      await Future.wait([controller.end(), controller.end()]);

      expect(transport().closes, 1);
      expect(microphone.stops, 1);
      expect(audio.releases, 1);
      controller.dispose();
    });

    test('a retry during teardown waits, then starts a clean call', () async {
      final controller = build();
      await controller.start();

      final ending = controller.end();
      final restart = controller.start();
      await Future.wait([ending, restart]);

      expect(controller.status, LiveCallStatus.active);
      expect(transports, hasLength(2));
      expect(audio.starts, 2);
      expect(audio.releases, 1);
      expect(microphone.starts, 2);
      controller.dispose();
    });

    test('the platform recorder is released once, only on dispose', () async {
      final controller = build();
      await controller.start();
      await controller.end();
      expect(microphone.disposals, 0);

      controller.dispose();
      await pumpEventQueue();
      expect(microphone.disposals, 1);
    });

    test('Pixel regression: speaking over queued audio with AEC and 245 ms frames flushes playback immediately', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true; // Pixel reports AEC enabled
      microphone.route = 'speaker';
      await controller.start();

      // Companion starts speaking turn 1
      transport().emit(LiveCallAudio(pcm(2500, samples: 24000), turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      // Gemini completes sending turn 1 while audio is still queued
      transport().emit(const LiveCallTurnComplete(turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue); // still speaking queued audio

      // Tester speaks over Companion with normal conversational volume (800 RMS)
      // at real Pixel cadence (245 ms per callback = 3920 samples)
      now = 1000;
      microphone.emit(pcm(800, samples: 3920));
      await pumpEventQueue();

      now = 1245;
      microphone.emit(pcm(800, samples: 3920));
      await pumpEventQueue();

      // Should have triggered local barge-in and flushed native audio
      expect(audio.clears, 1, reason: 'must flush native playback on barge-in');
      expect(controller.interruptions, 1);
      expect(controller.speaking, isFalse);
      controller.dispose();
    });

    test('Pixel cadence (245 ms frames): early reply cutoff with coherent replacement', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true;
      microphone.route = 'speaker';
      await controller.start();

      // Model starts reply turn 1 (early in playback, e.g. 50 ms)
      transport().emit(LiveCallAudio(pcm(2200, samples: 24000), turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      // User speaks 50 ms in, at 245 ms frame cadence (3920 samples)
      now = 50;
      microphone.emit(pcm(850, samples: 3920));
      await pumpEventQueue();

      now = 295;
      microphone.emit(pcm(850, samples: 3920));
      await pumpEventQueue();

      expect(audio.clears, 1);
      expect(controller.speaking, isFalse);
      expect(controller.activity, LiveCallActivity.hearing);

      // Late cancelled chunk from turn 1 arrives; must be blocked
      transport().emit(LiveCallAudio(bytes(1), turnId: 1));
      await pumpEventQueue();
      expect(audio.played, isEmpty);

      // Turn complete closes cancelled turn 1
      transport().emit(const LiveCallTurnComplete(turnId: 1));
      await pumpEventQueue();

      // The person finishes (silence past the 700 ms hold)
      now = 1100;
      microphone.emit(pcm(0, samples: 3920));
      await pumpEventQueue();

      transport().emit(const LiveCallUserSpeech('What about Moses?'));
      await pumpEventQueue();
      // Coherent replacement reply for turn 2 arrives and plays
      transport().emit(LiveCallAudio(bytes(2), turnId: 2));
      await pumpEventQueue();
      expect(audio.played.map((c) => c.single), [2]);
      expect(controller.speaking, isTrue);

      controller.dispose();
    });

    test('Pixel cadence (245 ms frames): mid-reply cutoff with coherent replacement', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true;
      microphone.route = 'speaker';
      await controller.start();

      // Model reply is well underway (mid-reply: 1.5 seconds)
      transport().emit(LiveCallAudio(pcm(2400, samples: 24000), turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      now = 1500;
      microphone.emit(pcm(750, samples: 3920));
      await pumpEventQueue();

      now = 1745;
      microphone.emit(pcm(750, samples: 3920));
      await pumpEventQueue();

      expect(audio.clears, 1);
      expect(controller.speaking, isFalse);

      // Late audio from cancelled turn 1 is dropped
      transport().emit(LiveCallAudio(bytes(9), turnId: 1));
      await pumpEventQueue();
      expect(audio.played, isEmpty);

      // The person finishes (silence past the 700 ms hold)
      now = 2600;
      microphone.emit(pcm(0, samples: 3920));
      await pumpEventQueue();

      transport().emit(const LiveCallUserSpeech('What about Moses?'));
      await pumpEventQueue();
      // Replacement turn 2 arrives and plays
      transport().emit(LiveCallAudio(bytes(10), turnId: 2));
      await pumpEventQueue();
      expect(audio.played.map((c) => c.single), [10]);
      expect(controller.speaking, isTrue);

      controller.dispose();
    });

    test('speaking over Companion while Gemini is generating cancels incoming reply and keeps mic streaming', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true;
      await controller.start();

      // Turn 1 user speech finishes, app enters thinking waiting for Gemini
      now = 100;
      microphone.emit(pcm(1200));
      await pumpEventQueue();
      now = 270;
      microphone.emit(pcm(1200));
      await pumpEventQueue();
      now = 1000; // 730 ms silence -> local EOS
      microphone.emit(pcm(0));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.thinking);

      // User speaks again at now=1200 while Gemini is still generating (thinking)
      now = 1200;
      microphone.emit(pcm(1200));
      await pumpEventQueue();
      now = 1370;
      microphone.emit(pcm(1200));
      await pumpEventQueue();
      expect(controller.activity, LiveCallActivity.hearing);

      // Gemini streams audio for the superseded turn 0 while the person is
      // still talking: it is held, never played over them.
      transport().emit(LiveCallAudio(bytes(1), turnId: 0));
      await pumpEventQueue();
      expect(audio.played, isEmpty);
      expect(controller.speaking, isFalse);

      // Gemini notices the continuation and cancels turn 0: the held audio
      // is dropped, and turn 0 stays blocked.
      transport().emit(const LiveCallInterrupted(turnId: 0));
      await pumpEventQueue();
      expect(controller.cancelledAudioBlocked, isTrue);
      transport().emit(LiveCallAudio(bytes(2), turnId: 0));
      await pumpEventQueue();

      // Mic must remain open and streaming
      expect(transport().sent, isNotEmpty);

      // The person finishes; one coherent answer to the whole request plays.
      now = 2100;
      microphone.emit(pcm(0));
      await pumpEventQueue();
      transport().emit(const LiveCallUserSpeech('What about Moses?'));
      await pumpEventQueue();
      transport().emit(LiveCallAudio(bytes(3), turnId: 1));
      await pumpEventQueue();
      expect(audio.played.map((c) => c.single), [3]);
      expect(controller.speaking, isTrue);

      controller.dispose();
    });

    test(
      'transcript-final event does not unblock late cancelled audio',
      () async {
        var now = 0;
        final controller = build(clockMs: () => now);
        microphone.echoCancellation = true;
        await controller.start();

        // Turn 1 speaking
        transport().emit(LiveCallAudio(pcm(2000, samples: 24000), turnId: 1));
        await pumpEventQueue();
        expect(controller.speaking, isTrue);

        // Barge-in
        now = 500;
        microphone.emit(pcm(1500));
        await pumpEventQueue();
        now = 670;
        microphone.emit(pcm(1500));
        await pumpEventQueue();
        expect(audio.clears, 1);
        expect(controller.cancelledAudioBlocked, isTrue);

        // Transcript-final arrives for user speech
        transport().emit(
          const LiveCallUserSpeech('Wait, hear this instead', finished: true),
        );
        await pumpEventQueue();
        // Must STILL be blocked!
        expect(controller.cancelledAudioBlocked, isTrue);

        // Late chunk of cancelled turn 1 arrives
        transport().emit(LiveCallAudio(bytes(5), turnId: 1));
        await pumpEventQueue();
        expect(audio.played, isEmpty);

        // Only matching provider turnComplete or new turn unblocks it
        transport().emit(const LiveCallTurnComplete(turnId: 1));
        await pumpEventQueue();
        expect(controller.cancelledAudioBlocked, isFalse);

        controller.dispose();
      },
    );

    test('quiet speaker playback does not self-interrupt', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true;
      await controller.start();

      // Quiet speaker output (e.g. 500 RMS)
      transport().emit(LiveCallAudio(pcm(500, samples: 24000), turnId: 1));
      await pumpEventQueue();
      expect(controller.speaking, isTrue);

      // Residual mic bleed from quiet speaker is very low (< 80 RMS)
      now = 100;
      microphone.emit(pcm(80));
      await pumpEventQueue();
      now = 200;
      microphone.emit(pcm(80));
      await pumpEventQueue();
      now = 350;
      microphone.emit(pcm(80));
      await pumpEventQueue();

      // Should not cut off
      expect(audio.clears, 0);
      expect(controller.speaking, isTrue);
      expect(controller.interruptions, 0);

      controller.dispose();
    });

    test('five consecutive spoken turns on one private session with fresh IDs and timing measurements', () async {
      var now = 0;
      final controller = build(clockMs: () => now);
      microphone.echoCancellation = true;
      microphone.route = 'speaker';
      await controller.start();

      final turnTimings = <int, Map<String, int>>{};

      for (var turn = 1; turn <= 5; turn++) {
        final onsetTime = turn * 10000;
        now = onsetTime;

        // User speaks at 245 ms callback cadence
        microphone.emit(pcm(800, samples: 3920));
        await pumpEventQueue();

        now = onsetTime + 245;
        microphone.emit(pcm(800, samples: 3920));
        await pumpEventQueue();

        expect(controller.activity, LiveCallActivity.hearing);
        expect(controller.debugTiming['utterance_id'], turn);
        expect(controller.debugTiming['speech_onset_ms'], onsetTime);
        expect(controller.debugTiming['local_detection_ms'], 245);
        expect(controller.debugTiming['first_mic_frame_sent_ms'], 0);

        // First interim text arrives from provider at onset + 2000 ms
        now = onsetTime + 2000;
        transport().emit(
          LiveCallUserSpeech('Spoken question $turn', finished: false),
        );
        await pumpEventQueue();
        expect(controller.debugTiming['first_interim_text_ms'], 2000);

        // Local end of speech after 700 ms silence
        now =
            onsetTime +
            3000; // silence frame arrives (> 700 ms since last voice at 245)
        microphone.emit(pcm(0, samples: 3920));
        await pumpEventQueue();
        expect(controller.activity, LiveCallActivity.thinking);
        expect(controller.debugTiming['local_eos_ms'], 3000);
        expect(controller.debugTiming['provider_eos_ms'], -1); // unknown

        // First reply audio packet received over WebSocket 4750 ms after local EOS
        now = onsetTime + 7750;
        transport().emit(
          LiveCallAudio(pcm(2000, samples: 24000), turnId: turn),
        );
        await pumpEventQueue();
        expect(controller.speaking, isTrue);
        expect(controller.debugTiming['first_reply_audio_received_ms'], 7750);
        expect(controller.debugTiming['gap_eos_to_first_reply_audio_ms'], 4750);

        // Native AudioTrack reports audible start 110 ms after audio arrival
        now = onsetTime + 7860;
        audio.audible();
        await pumpEventQueue();
        expect(controller.debugTiming['first_audible_playback_ms'], 4860);
        expect(
          controller.debugTiming['gap_first_reply_audio_to_audible_ms'],
          110,
        );
        expect(controller.debugTiming['gap_eos_to_audible_ms'], 4860);

        turnTimings[turn] = Map<String, int>.from(controller.debugTiming);

        // Turn completes and audio drains
        transport().emit(LiveCallTurnComplete(turnId: turn));
        await pumpEventQueue();
        final drainId = audio.drainRequests.last;
        audio.drain(drainId);
        await pumpEventQueue();
        expect(controller.speaking, isFalse);
        expect(controller.activity, LiveCallActivity.listening);
      }

      expect(turnTimings.keys, [1, 2, 3, 4, 5]);
      for (var t = 1; t <= 5; t++) {
        final timing = turnTimings[t]!;
        expect(timing['utterance_id'], t);
        expect(timing['speech_onset_ms'], t * 10000);
        expect(timing['local_detection_ms'], 245);
        expect(timing['gap_eos_to_first_reply_audio_ms'], 4750);
        expect(timing['gap_first_reply_audio_to_audible_ms'], 110);
      }

      controller.dispose();
    });

    test('dispose during connecting leaves no session running', () async {
      transports = [];
      microphone = FakeLiveCallMicrophone();
      audio = FakeLiveCallAudioSink();
      final gate = Completer<void>();
      final controller = LiveCallController(
        transportFactory: () {
          final created = FakeLiveCallTransport()..connectGate = gate;
          transports.add(created);
          return created;
        },
        microphone: microphone,
        audio: audio,
      );

      final pending = controller.start();
      await pumpEventQueue();
      expect(controller.status, LiveCallStatus.connecting);

      controller.dispose();
      gate.complete();
      await pending;
      await pumpEventQueue();

      expect(audio.starts, 0);
      expect(microphone.starts, 0);
      expect(transport().closes, 1);
    });
  });
}
