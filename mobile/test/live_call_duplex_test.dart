import 'dart:math' as math;
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_duplex.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mono PCM16 at a constant amplitude.
///
/// The guard works on frame levels, so a constant level is an exact stand-in for
/// one 10 ms frame of any signal with that RMS.
Uint8List pcm(int amplitude, {int samples = 160}) {
  final bytes = Uint8List(samples * 2);
  for (var i = 0; i < samples; i++) {
    final value = amplitude < 0 ? 0x10000 + amplitude : amplitude;
    bytes[i * 2] = value & 0xFF;
    bytes[i * 2 + 1] = (value >> 8) & 0xFF;
  }
  return bytes;
}

/// A deterministic, speech-like playback envelope over 10 ms blocks: loud and
/// quiet syllables, varying without a short repeating cycle.
double envelope(int block) {
  return _envelope[block % _envelope.length];
}

final List<double> _envelope = () {
  final values = <double>[];
  var state = 12345;
  for (var i = 0; i < 1024; i++) {
    state = (state * 1103515245 + 12345) & 0x7FFFFFFF;
    values.add(0.12 + 0.85 * (((state >> 8) & 0xFFFF) / 0xFFFF));
  }
  return values;
}();

/// One room: a reply played through the speaker, an echo path to the
/// microphone, an optional user voice, and the guard under test.
///
/// The echo is the reply delayed by [delayMs] and scaled by [echoGain]; a voice
/// is an independent sound, so it adds in power, exactly as two uncorrelated
/// sounds do physically.
class _Room {
  _Room({
    this.delayMs = 60,
    this.noiseLevel = 0,
    this.flat = false,
    this.frameSamples = 160,
  }) {
    guard = LiveCallDuplexGuard(
      echoCancellationAvailable: false,
      clockMs: () => now,
    );
  }

  static const int peak = 8000;
  static const double echoGain = 0.5;
  static const int chunkMs = 100;

  final int delayMs;
  final int noiseLevel;

  /// A reply with no level variation at all.
  final bool flat;

  /// Microphone frame size. `record` delivers 2048-byte PCM16 frames on Android,
  /// i.e. 1024 samples / 64 ms; tests use 160 samples / 10 ms by default.
  final int frameSamples;

  int get frameMs => frameSamples ~/ 16;

  late final LiveCallDuplexGuard guard;
  int now = 0;
  final List<Uint8List> forwarded = [];
  final Map<Uint8List, int> sentAt = {};
  final Set<int> forwardedTicks = {};

  /// When the guard first confirmed the user over the reply.
  int? firstConfirmMs;

  /// The reply level the microphone hears in the frame captured at [atMs]: the
  /// frame covers the last [frameMs], and the audio it holds was played
  /// [delayMs] earlier, so the level is averaged over that same stretch.
  double echoAt(int atMs) {
    var sum = 0.0;
    var count = 0;
    for (var t = atMs - frameMs; t < atMs; t++) {
      count++;
      final block = (t - delayMs) ~/ 10;
      if (block < 0) continue;
      final level = echoGain * peak * (flat ? 1.0 : envelope(block));
      sum += level * level;
    }
    return count == 0 ? 0 : math.sqrt(sum / count);
  }

  /// Plays [totalMs] of a reply and feeds the microphone every 10 ms.
  ///
  /// [voiceFrom]/[voiceLevel] add a user voice from that moment with the given
  /// RMS level. [burst] delivers every chunk up front, so playback is far behind
  /// arrival — the case that used to end the guard window while audio was still
  /// playing.
  void playReply(
    int totalMs, {
    int? voiceFrom,
    int voiceLevel = 0,
    bool burst = false,
  }) {
    final chunks = <Uint8List>[];
    for (var start = 0; start < totalMs; start += chunkMs) {
      chunks.add(_chunk(start, math.min(chunkMs, totalMs - start)));
    }
    if (burst) {
      for (final chunk in chunks) {
        guard.playbackChunk(chunk);
      }
    }
    // Chunks arrive on their own schedule; frames need not divide the chunk
    // length (64 ms frames against 100 ms chunks).
    var delivered = 0;
    for (var t = 0; t < totalMs; t += frameMs) {
      now = t;
      while (!burst && delivered < chunks.length && delivered * chunkMs <= t) {
        guard.playbackChunk(chunks[delivered]);
        delivered++;
      }
      _tick(t, voiceFrom, voiceLevel);
    }
  }

  void _tick(int atMs, int? voiceFrom, int voiceLevel) {
    now = atMs;
    final echo = echoAt(atMs);
    var level = math.sqrt(echo * echo + noiseLevel * noiseLevel);
    if (voiceFrom != null && atMs >= voiceFrom) {
      final voice =
          voiceLevel * (0.6 + 0.4 * math.sin((atMs - voiceFrom) * 0.7).abs());
      level = math.sqrt(level * level + voice * voice);
    }
    final frame = pcm(level.round(), samples: frameSamples);
    sentAt[frame] = atMs;
    final out = guard.admit(frame);
    if (out.isEmpty) return;
    if (firstConfirmMs == null && sentAt[out.last] == atMs) {
      firstConfirmMs = atMs;
    }
    for (final forwardedFrame in out) {
      forwarded.add(forwardedFrame);
      forwardedTicks.add(sentAt[forwardedFrame] ?? -1);
    }
  }

  Uint8List _chunk(int startMs, int ms) {
    final blocks = ms ~/ 10;
    final bytes = Uint8List(blocks * 240 * 2);
    for (var b = 0; b < blocks; b++) {
      final amplitude = (peak * (flat ? 1.0 : envelope((startMs ~/ 10) + b)))
          .round();
      final value = amplitude & 0xFFFF;
      for (var s = 0; s < 240; s++) {
        final offset = ((b * 240) + s) * 2;
        bytes[offset] = value & 0xFF;
        bytes[offset + 1] = (value >> 8) & 0xFF;
      }
    }
    return bytes;
  }
}

void main() {
  test('a platform echo canceller makes the guard a pass-through', () {
    final guard = LiveCallDuplexGuard(
      echoCancellationAvailable: true,
      clockMs: () => 0,
    );
    expect(guard.gating, isFalse);
    expect(guard.admit(pcm(4000)), hasLength(1));
    expect(guard.admit(pcm(10)), hasLength(1));
    expect(guard.filteredFrames, 0);
  });

  test('a full reply with no user is never forwarded', () {
    final room = _Room();
    room.playReply(10000);

    expect(room.forwarded, isEmpty);
    expect(room.guard.bargeIns, 0);
    expect(room.guard.filteredFrames, greaterThan(900));
    expect(room.guard.admittedFrames, 0);
  });

  test('steady echo with room noise is still never forwarded', () {
    final room = _Room(noiseLevel: 80);
    room.playReply(8000);

    expect(room.forwarded, isEmpty);
    expect(room.guard.bargeIns, 0);
  });

  test('echo is withheld even when playback is a burst ahead of arrival', () {
    // 2 s of audio arrives at once; the speaker is still playing at 1.5 s. The
    // reference must follow playback, not arrival.
    final room = _Room();
    room.playReply(2000, burst: true);

    expect(room.forwarded, isEmpty);
    expect(room.guard.bargeIns, 0);
    expect(room.guard.scheduledAheadMs, greaterThan(1500));
  });

  test('a flat reply is treated as echo rather than as speech', () {
    final room = _Room(flat: true);
    room.playReply(2000);
    // A constant-level reply gives no level variation to fit, so the guard has
    // to fall back to "the reply explains what is heard" instead of dividing by
    // zero or inventing a voice.
    expect(room.forwarded, isEmpty);
    expect(room.guard.bargeIns, 0);
    expect(room.guard.filteredFrames, greaterThan(150));
  });

  test('the echo delay is measured from the reply', () {
    for (final delay in [0, 60, 140]) {
      final room = _Room(delayMs: delay);
      room.playReply(4000);
      expect(room.guard.delayKnown, isTrue, reason: 'delay=$delay');
      expect(
        room.guard.echoDelayMs,
        closeTo(delay, 25),
        reason: 'delay=$delay',
      );
    }
  });

  test('speech at the start of a reply reaches the provider with its first '
      'words', () {
    final room = _Room();
    room.playReply(4000, voiceFrom: 200, voiceLevel: 3200);

    expect(room.guard.bargeIns, greaterThanOrEqualTo(1));
    // The frame carrying the first word is forwarded, not swallowed by the
    // decision window.
    expect(room.forwardedTicks, contains(200));
    // ...and the reply is told to stop soon after the user starts. One decision
    // window (300 ms) plus a frame; the words themselves are not delayed.
    expect(room.firstConfirmMs! - 200, lessThanOrEqualTo(450));
  });

  test('normal-volume speech later in a reply is forwarded', () {
    final room = _Room();
    // A voice at 80% of the echo level would have been filtered by any
    // level-ratio threshold, and is exactly what a person talking over a reply
    // sounds like at the microphone.
    room.playReply(6000, voiceFrom: 3000, voiceLevel: 3200);

    expect(room.guard.bargeIns, greaterThanOrEqualTo(1));
    expect(room.forwardedTicks, contains(3000));
    expect(room.firstConfirmMs! - 3000, lessThanOrEqualTo(450));
    expect(room.forwarded.length, greaterThan(20));
  });

  test('a voice much louder than the echo is forwarded at once', () {
    final room = _Room();
    room.playReply(5000, voiceFrom: 2500, voiceLevel: 9000);

    expect(room.guard.bargeIns, greaterThanOrEqualTo(1));
    expect(room.forwardedTicks, contains(2500));
    expect(room.firstConfirmMs! - 2500, lessThanOrEqualTo(250));
  });

  test('a quiet sound below the threshold is not a barge-in', () {
    final room = _Room();
    // 20% of the echo level: not a voice over a reply, and must not interrupt.
    room.playReply(6000, voiceFrom: 2000, voiceLevel: 800);

    expect(room.forwarded, isEmpty);
    expect(room.guard.bargeIns, 0);
  });

  test('the user is still forwarded after a barge-in drains the latch', () {
    final room = _Room();
    room.playReply(6000, voiceFrom: 1000, voiceLevel: 3200);

    final confirmations = room.guard.bargeIns;
    // The latch closes after 900 ms; a user who keeps talking is confirmed
    // again instead of being filtered for the rest of the call.
    expect(confirmations, greaterThanOrEqualTo(2));
    expect(room.guard.replayedFrames, greaterThan(0));
  });

  test('flushing playback drops withheld audio instead of replaying it', () {
    final room = _Room();
    room.playReply(3000, voiceFrom: 500, voiceLevel: 3200);
    final replayedBefore = room.guard.replayedFrames;
    expect(room.guard.bargeIns, greaterThanOrEqualTo(1));

    room.guard.flushPlayback();
    expect(room.guard.replayedFrames, replayedBefore);

    // The user keeps talking after the flush: forwarded, but no stale audio from
    // the interrupted turn rides along with it.
    final forwardedBefore = room.forwarded.length;
    for (var i = 0; i < 40; i++) {
      room.now += 10;
      final frames = room.guard.admit(pcm(3200));
      expect(
        frames.length,
        lessThanOrEqualTo(1),
        reason: 'frame $i after flush',
      );
      room.forwarded.addAll(frames);
    }
    expect(room.forwarded.length, greaterThan(forwardedBefore));
    expect(room.guard.replayedFrames, replayedBefore);
  });

  test('the real 64 ms capture frame still suppresses echo and admits a '
      'barge-in', () {
    // record delivers 2048-byte PCM16 frames (1024 samples, 64 ms) on Android.
    final silent = _Room(frameSamples: 1024);
    silent.playReply(8000);
    expect(silent.forwarded, isEmpty, reason: 'echo only, 64 ms frames');
    expect(silent.guard.bargeIns, 0);

    final speaking = _Room(frameSamples: 1024);
    speaking.playReply(8000, voiceFrom: 3200, voiceLevel: 3200);
    expect(speaking.guard.bargeIns, greaterThanOrEqualTo(1));
    expect(speaking.forwardedTicks, contains(3200));
    // 64 ms frames: the window is 8 frames (512 ms), so detection is allowed
    // one window plus a frame.
    expect(speaking.firstConfirmMs! - 3200, lessThanOrEqualTo(700));
  });

  test('reset forgets the call', () {
    final room = _Room();
    room.playReply(3000, voiceFrom: 1500, voiceLevel: 3200);
    expect(room.guard.bargeIns, greaterThanOrEqualTo(1));

    room.guard.reset();
    expect(room.guard.bargeIns, 0);
    expect(room.guard.admittedFrames, 0);
    expect(room.guard.filteredFrames, 0);
    expect(room.guard.delayKnown, isFalse);
    expect(room.guard.admit(pcm(3200)), hasLength(1));
  });

  test('odd-length or empty chunks do not throw', () {
    final guard = LiveCallDuplexGuard(
      echoCancellationAvailable: false,
      clockMs: () => 0,
    );
    guard.playbackChunk(Uint8List(1));
    guard.playbackChunk(Uint8List(0));
    expect(guard.admit(Uint8List(0)), hasLength(1));
    expect(guard.admit(Uint8List.fromList([7, 8, 9])), isA<List<Uint8List>>());
  });
}
