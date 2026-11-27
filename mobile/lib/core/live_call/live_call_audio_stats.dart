import 'dart:math' as math;
import 'dart:typed_data';

import 'live_call_audio.dart';

/// Content-free signal statistics for the PCM the model sends.
///
/// This exists to answer one question honestly before any audio processing is
/// added: is a bad-sounding reply clipped, gapped, or cut off? It counts levels
/// and chunk timing only. No audio, transcript or identifier is retained, and
/// the summary is a fixed set of numbers.
///
/// Debug builds only; the values are printed once at the end of a call.
class LiveCallAudioStats {
  LiveCallAudioStats({
    this.sampleRate = liveCallOutputSampleRate,
    this.gapThresholdMs = 250,
  });

  final int sampleRate;

  /// A silence between chunks longer than this is a stream gap, not a natural
  /// pause inside the audio itself.
  final int gapThresholdMs;

  int chunks = 0;
  int samples = 0;
  int clippedSamples = 0;
  int nearFullScaleSamples = 0;
  int maxGapMs = 0;
  int gaps = 0;
  int turnCompletes = 0;
  int interruptions = 0;
  int? firstChunkAtMs;
  int? lastChunkAtMs;
  int? interruptionAtMs;

  double _sumSquares = 0;
  int _peak = 0;
  int _lastChunkEndMs = 0;
  int _lastChunkAtMs = 0;

  /// Total audio duration delivered, in milliseconds.
  int get audioMs => samples * 1000 ~/ sampleRate;

  /// Peak sample level in dBFS (0 is full scale; negative is headroom).
  double get peakDbfs {
    if (_peak <= 0) return -120;
    return 20 * math.log(_peak / 32768) / math.ln10;
  }

  /// RMS level in dBFS.
  double get rmsDbfs {
    if (samples == 0) return -120;
    final rms = math.sqrt(_sumSquares / samples);
    if (rms <= 0) return -120;
    return 20 * math.log(rms / 32768) / math.ln10;
  }

  /// Adds one 24 kHz mono PCM16 chunk. [atMs] is a monotonic arrival time.
  void add(Uint8List pcm, {required int atMs}) {
    if (pcm.lengthInBytes < 2) return;
    final data = ByteData.sublistView(pcm);
    final count = pcm.lengthInBytes ~/ 2;
    var peak = 0;
    var sum = 0.0;
    var clipped = 0;
    var nearFullScale = 0;
    for (var i = 0; i < count; i++) {
      final value = data.getInt16(i * 2, Endian.little);
      final magnitude = value.abs();
      if (magnitude > peak) peak = magnitude;
      if (magnitude >= 32767) clipped++;
      if (magnitude >= 32000) nearFullScale++;
      sum += value * value;
    }
    final chunkMs = count * 1000 / sampleRate;
    // Playback cursor: a burst of chunks arriving together does not create a
    // gap, because the later chunks are already queued. A gap is only when the
    // stream had nothing new by the time the previously queued audio would
    // have run dry.
    final gap = chunks == 0 ? 0 : atMs - _lastChunkEndMs;
    if (chunks > 0 && gap > gapThresholdMs) {
      gaps++;
      if (gap > maxGapMs) maxGapMs = gap;
    }
    final cursor = chunks == 0 ? atMs : math.max(_lastChunkEndMs, atMs);
    _lastChunkEndMs = cursor + chunkMs.round();
    chunks++;
    samples += count;
    _peak = math.max(_peak, peak);
    _sumSquares += sum;
    clippedSamples += clipped;
    nearFullScaleSamples += nearFullScale;
    firstChunkAtMs ??= atMs;
    lastChunkAtMs = atMs;
    _lastChunkAtMs = atMs;
  }

  /// Records the provider's barge-in signal.
  void interruption({required int atMs}) {
    interruptions++;
    interruptionAtMs ??= atMs;
  }

  /// Records a completed model turn.
  void turnComplete({required int atMs}) {
    turnCompletes++;
  }

  /// Milliseconds between the last audio chunk and the interruption. A very
  /// small value means a burst of audio was flushed; a large one means the
  /// stream had already stopped.
  int? get sinceLastChunkAtInterruptionMs {
    final interrupted = interruptionAtMs;
    if (interrupted == null || chunks == 0) return null;
    return interrupted - _lastChunkAtMs;
  }

  /// Fixed-shape, content-free summary. Safe to print in a debug log.
  String summary() {
    if (chunks == 0) return 'live_call_audio: no audio received';
    final since = sinceLastChunkAtInterruptionMs;
    return 'live_call_audio: chunks=$chunks audio_ms=$audioMs '
        'peak_dbfs=${peakDbfs.toStringAsFixed(1)} '
        'rms_dbfs=${rmsDbfs.toStringAsFixed(1)} '
        'clipped=$clippedSamples near_full_scale=$nearFullScaleSamples '
        'max_gap_ms=$maxGapMs gaps_over_${gapThresholdMs}ms=$gaps '
        'turns=$turnCompletes interruptions=$interruptions '
        'since_last_chunk_at_interrupt_ms=${since ?? -1}';
  }
}
