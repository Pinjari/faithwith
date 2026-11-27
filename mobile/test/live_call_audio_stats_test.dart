import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_audio_stats.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List pcm(List<int> values) {
  final bytes = Uint8List(values.length * 2);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < values.length; i++) {
    data.setInt16(i * 2, values[i], Endian.little);
  }
  return bytes;
}

void main() {
  group('LiveCallAudioStats', () {
    test('peak and RMS are reported in dBFS', () {
      final stats = LiveCallAudioStats();
      // 24 samples at a quarter of full scale: peak = -12.04 dBFS,
      // RMS is also -12.04 dBFS for a constant signal.
      stats.add(pcm(List<int>.filled(24, 8192)), atMs: 0);

      expect(stats.chunks, 1);
      expect(stats.samples, 24);
      expect(stats.audioMs, 1);
      expect(stats.peakDbfs, closeTo(-12.04, 0.1));
      expect(stats.rmsDbfs, closeTo(-12.04, 0.1));
      expect(stats.clippedSamples, 0);
    });

    test('full-scale samples are counted as clipping', () {
      final stats = LiveCallAudioStats();
      stats.add(pcm([32767, -32768, 32000, 100]), atMs: 0);

      expect(stats.peakDbfs, closeTo(0, 0.01));
      expect(stats.clippedSamples, 2);
      expect(stats.nearFullScaleSamples, 3);
    });

    test('a real stream gap is counted, a burst is not', () {
      final stats = LiveCallAudioStats();
      // 100 ms of audio at t=0.
      stats.add(pcm(List<int>.filled(2400, 1000)), atMs: 0);
      // Next chunk arrives 600 ms later: 500 ms after the queued audio would
      // have run out.
      stats.add(pcm(List<int>.filled(2400, 1000)), atMs: 600);

      expect(stats.gaps, 1);
      expect(stats.maxGapMs, greaterThanOrEqualTo(400));
    });

    test('chunks arriving in a burst do not look like gaps', () {
      final stats = LiveCallAudioStats();
      // 500 ms chunk arrives at 0 and another 500 ms chunk arrives 100 ms later:
      // the second is queued behind the first, so audio never runs dry.
      stats.add(pcm(List<int>.filled(12000, 1000)), atMs: 0);
      stats.add(pcm(List<int>.filled(12000, 1000)), atMs: 100);
      // A third arrives at 900 ms, still inside the queued 1000 ms.
      stats.add(pcm(List<int>.filled(12000, 1000)), atMs: 900);

      expect(stats.gaps, 0);
      expect(stats.maxGapMs, 0);
    });

    test('an interruption records how recently audio arrived', () {
      final stats = LiveCallAudioStats();
      stats.add(pcm(List<int>.filled(2400, 1000)), atMs: 1000);
      stats.interruption(atMs: 1120);

      expect(stats.interruptions, 1);
      expect(stats.sinceLastChunkAtInterruptionMs, 120);
    });

    test('the summary is fixed-shape and content-free', () {
      final stats = LiveCallAudioStats();
      stats.add(pcm(List<int>.filled(2400, 1000)), atMs: 0);
      stats.turnComplete(atMs: 100);

      final line = stats.summary();
      expect(line, startsWith('live_call_audio: chunks=1'));
      expect(line, contains('peak_dbfs='));
      expect(line, contains('clipped=0'));
      expect(line, contains('turns=1'));
      expect(line, isNot(contains('1000')));
    });

    test('no audio reports that plainly', () {
      expect(
        LiveCallAudioStats().summary(),
        'live_call_audio: no audio received',
      );
    });
  });
}
