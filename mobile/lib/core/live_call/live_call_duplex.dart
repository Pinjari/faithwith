import 'dart:math' as math;
import 'dart:typed_data';

/// Decides which microphone frames may be sent while the companion is speaking.
///
/// A live reply is played through the speaker. On a device with a working
/// acoustic echo canceller the platform removes the companion's own voice from
/// the microphone and every frame is the user. On a device without one — the
/// Android emulator, some tablets and headsets — the microphone hears the
/// companion, and sending that audio makes the provider's voice detector treat
/// the reply as a barge-in, so the call interrupts itself.
///
/// When echo cancellation is unavailable the guard keeps a time-aligned copy of
/// what the speaker is playing and asks one question per window: *how much
/// microphone power is not explained by that playback?*
///
/// * **The reference is the audio actually playing.** Each model chunk is
///   resampled to the microphone rate and written into a ring buffer against the
///   playback cursor, so audio that is still queued is not counted as audible
///   and a burst of chunks cannot end the guard window while audio is playing.
/// * **The echo delay is measured, not assumed.** The speaker-to-microphone
///   delay (device buffering plus room) is the lag whose reference best explains
///   the microphone, measured from the reply itself and refreshed during the
///   call.
/// * **Double talk is a residual, not a volume.** Uncorrelated sounds add in
///   power, so the window's microphone power is fitted as
///   `path × referencePower + added`. The `path` term is the companion's own
///   echo — however loud the reply gets — and `added` is the user's voice. The
///   path is only learned from windows whose reference has a shape, and a voice
///   does not change that slope, so speech can never raise the bar that is meant
///   to detect it. (The previous version learned from the very frames it was
///   filtering, which is why it lost interruptions for the rest of a call.)
/// * **The withheld window is replayed.** Frames held back during the decision
///   window are forwarded first once speech is confirmed, so the user's first
///   words reach the provider instead of being lost to the decision delay.
///
/// Nothing here turns the microphone off during a reply: capture keeps running,
/// only frames that look like the companion's own echo are withheld. When echo
/// cancellation *is* available the guard is a pass-through.
class LiveCallDuplexGuard {
  LiveCallDuplexGuard({
    required this.echoCancellationAvailable,
    int Function()? clockMs,
    this.minLevel = 240,
    this.minReference = 120,
    this.speechRatio = 0.55,
    this.speechHold = const Duration(milliseconds: 300),
    this.latch = const Duration(milliseconds: 900),
    this.preRoll = const Duration(milliseconds: 400),
    this.maxDelay = const Duration(milliseconds: 320),
    this.delayStep = const Duration(milliseconds: 20),
    this.delayRefresh = const Duration(milliseconds: 400),
    this.maxScheduled = const Duration(seconds: 2),
  }) : _clockMs = clockMs ?? _monotonicClock();

  /// Sample rate of the model's playback (24 kHz, mono PCM16).
  static const outputSampleRate = 24000;

  /// Sample rate of the microphone input (16 kHz, mono PCM16).
  static const inputSampleRate = 16000;

  static const _samplesPerMs = inputSampleRate ~/ 1000;

  /// Two seconds of reference audio, sized as a power of two so ring indexing
  /// is a mask.
  static const _referenceCapacity = 32768;
  static const _referenceMask = _referenceCapacity - 1;

  /// A reference window flatter than this (relative variance) has no shape to
  /// fit, so the echo path measured from the last shaped passage is used.
  static const _flatVariance = 0.0025;

  final bool echoCancellationAvailable;

  /// Frames quieter than this are not speech and are not kept for replay.
  final int minLevel;

  /// Below this reference level the reply is silent, so nothing is echo.
  final int minReference;

  /// How loud the unexplained part of the microphone signal must be, relative
  /// to the expected echo, before it counts as the user speaking.
  final double speechRatio;

  /// Length of the comparison window, i.e. how long an excess must last.
  final Duration speechHold;

  /// How long a detected barge-in stays open so following words are not chopped.
  final Duration latch;

  /// How much already-withheld audio may be replayed once speech is confirmed.
  final Duration preRoll;

  /// Longest speaker-to-microphone delay searched for.
  final Duration maxDelay;

  /// Coarse step of the delay search.
  final Duration delayStep;

  /// How often the delay is re-measured while a reply plays.
  final Duration delayRefresh;

  /// Playback horizon. Audio queued further ahead than this is dropped by the
  /// native sink, so it must not be treated as audible here either.
  final Duration maxScheduled;

  final int Function() _clockMs;

  final Int16List _reference = Int16List(_referenceCapacity);
  final List<_Sample> _window = [];
  final List<_HeldFrame> _held = [];

  int _referenceHead = 0;
  int _referenceStartMs = 0;
  int _scheduledUntilMs = -1;
  int _scheduledAheadMs = 0;
  int _heldBytes = 0;
  int _delayMs = 0;
  double _path = 0;
  bool _delayKnown = false;
  int _nextDelaySearchMs = 0;
  int _latchedUntilMs = -1;
  int _frameMs = 10;
  int _admittedFrames = 0;
  int _filteredFrames = 0;
  int _replayedFrames = 0;
  int _bargeIns = 0;

  /// True when the platform cannot cancel the companion's echo, so frames are
  /// filtered during playback.
  bool get gating => !echoCancellationAvailable;

  /// Content-free counters for diagnostics and tests: frames forwarded to the
  /// provider, frames withheld as echo, how many forwarded frames came from the
  /// replayed withhold window, and how often the user was confirmed over a
  /// reply. A call that ends with more [bargeIns] than provider interruptions
  /// forwarded deliberate speech that the provider did not act on.
  int get admittedFrames => _admittedFrames;
  int get filteredFrames => _filteredFrames;
  int get replayedFrames => _replayedFrames;
  int get bargeIns => _bargeIns;

  /// Measured speaker-to-microphone delay in milliseconds. Diagnostics only.
  int get echoDelayMs => _delayMs;

  /// Whether the echo delay has been measured yet.
  bool get delayKnown => _delayKnown;

  /// How far ahead playback was queued, for diagnostics only.
  int get scheduledAheadMs => _scheduledAheadMs;

  /// Level of the companion's audio the microphone should be hearing now, for
  /// the local speech detector. Uses the measured echo delay when known; a zero
  /// delay is the conservative choice before then.
  int referenceRms(int frameSamples) {
    if (_referenceHead <= 0) return 0;
    return _referenceRms(_clockMs() - _delayMs, frameSamples);
  }

  /// Notes one chunk of model audio that is about to be played.
  ///
  /// The chunk is written into the reference ring at the playback cursor, so the
  /// reference follows what the speaker is playing rather than what has arrived.
  void playbackChunk(Uint8List pcm) {
    final samples = pcm.lengthInBytes ~/ 2;
    if (samples < 2) return;
    final now = _clockMs();
    final startMs = math.max(now, _scheduledUntilMs);
    // The native sink drops audio beyond two seconds of backlog; mirror that so
    // the reference never claims audio the device will not play.
    if (startMs - now >= maxScheduled.inMilliseconds) return;

    final empty = _referenceHead <= _referenceStartMs * _samplesPerMs;
    _padReferenceTo(startMs);
    _writeReference(pcm, samples);
    if (empty) _referenceStartMs = startMs;
    final durationMs = math.max(1, (samples * 1000) ~/ outputSampleRate);
    _scheduledUntilMs = startMs + durationMs;
    _scheduledAheadMs = math.max(_scheduledAheadMs, _scheduledUntilMs - now);
  }

  /// The microphone frames that may be forwarded to the provider for [pcm].
  ///
  /// Empty while the frame looks like the companion's own echo. A confirmed
  /// barge-in returns the withheld window first, then the frame itself.
  List<Uint8List> admit(Uint8List pcm) {
    if (!gating || pcm.isEmpty) {
      _admittedFrames++;
      return [pcm];
    }
    final now = _clockMs();

    if (now < _latchedUntilMs) {
      _admittedFrames++;
      return [pcm];
    }

    if (_referenceHead <= 0) {
      // No reply has ever played in this call, so nothing can be its echo.
      _window.clear();
      _clearHeld();
      _admittedFrames++;
      return [pcm];
    }

    final level = _rms(pcm);
    final frameSamples = pcm.lengthInBytes ~/ 2;
    final frameMs = math.max(1, frameSamples ~/ _samplesPerMs);
    _frameMs = frameMs;
    final referenceEndMs = now - _delayMs;

    if (referenceEndMs < _referenceStartMs + frameMs) {
      // A reply has only just started playing: nothing of it has reached the
      // microphone yet, so keep the guard on and hold the frame for replay.
      _withhold(pcm, now, level);
      return const [];
    }

    final reference = _referenceRms(referenceEndMs, frameSamples);
    if (reference < minReference) {
      // A silent stretch or the end of the reply: nothing heard now can be its
      // echo, so this frame is the user. Audio held for a turn that is over must
      // not be replayed into the next one.
      _window.clear();
      _clearHeld();
      _admittedFrames++;
      return [pcm];
    }

    _window.add(_Sample(now, level, reference, frameSamples));
    _trimWindow(now);

    _maybeMeasureDelay(now);
    if (!_windowFull(now)) {
      // Too little audio to tell echo from a voice; the hold buffer keeps these
      // frames so a confirmed barge-in still replays them.
      _withhold(pcm, now, level);
      return const [];
    }

    final fit = _fit();
    if (fit.samples < 3) {
      // Not enough classified audio in this window to decide; hold the frame so
      // a later confirmation can replay it.
      _withhold(pcm, now, level);
      return const [];
    }
    if (_path <= 0) {
      // No echo path has been measured yet, so there is no way to tell the
      // reply from a voice. Withhold, and let a window settle it.
      _withhold(pcm, now, level);
      return const [];
    }
    final micLevel = math.sqrt(fit.micPower);
    if (micLevel >= minLevel &&
        fit.addedPower >= math.pow(speechRatio * math.sqrt(fit.echoPower), 2)) {
      return _confirm(pcm, now);
    }

    _withhold(pcm, now, level);
    return const [];
  }

  /// Fits the window as `microphonePower = path × referencePower + added` and
  /// reports the parts. [addedPower] is what the reply does not explain.
  _Fit _fit() {
    var sumX = 0.0;
    var sumY = 0.0;
    var sumXX = 0.0;
    var count = 0;
    var minRatio = double.infinity;
    for (final sample in _window) {
      // A frame whose reference fell outside the buffer cannot be classified:
      // counting its whole level as "unexplained" would fake a barge-in.
      if (sample.reference < minReference) continue;
      final x = (sample.reference * sample.reference).toDouble();
      final y = (sample.mic * sample.mic).toDouble();
      sumX += x;
      sumY += y;
      sumXX += x * x;
      count++;
      final frameRatio = sample.mic / sample.reference;
      if (frameRatio < minRatio) minRatio = frameRatio;
    }
    if (count == 0) return const _Fit(0, 0, 0, false, 0);
    final meanX = sumX / count;
    final meanY = sumY / count;
    final varX = sumXX / count - meanX * meanX;
    final flat = varX <= _flatVariance * meanX * meanX || varX <= 0;

    var echoPower = _path * meanX;
    var addedPower = math.max(0.0, meanY - echoPower);

    // The echo path is the ratio between what is heard and what is playing. It
    // is measured from the first window it can be, then only refreshed from
    // windows that are themselves explained by the reply — so a voice, which is
    // what makes a window unexplained, can never move the estimate that is
    // supposed to detect it. (The old guard updated from the very frames it was
    // filtering, which is why speech silenced barge-in for the rest of a call.)
    if (meanX > 0) {
      final ratio = meanY / meanX;
      if (_path <= 0) {
        // First usable window: take the quietest frame as the echo sample, so a
        // voice that starts with the reply cannot set the path above itself.
        _path = minRatio.isFinite && minRatio > 0 ? minRatio : ratio;
      } else if (ratio < _path * 0.9) {
        // A materially quieter window is a better estimate of the path. Speech
        // only ever adds level, so this direction cannot be caused by a voice.
        _path = ratio;
      } else {
        final echoLike =
            addedPower < math.pow(speechRatio * math.sqrt(echoPower), 2);
        if (echoLike) _path = _path * 0.95 + ratio * 0.05;
      }
      echoPower = _path * meanX;
      addedPower = math.max(0.0, meanY - echoPower);
    }
    return _Fit(meanY, echoPower, addedPower, flat, count);
  }

  /// Re-measures the speaker-to-microphone delay by picking the lag whose
  /// reference power explains the most microphone power, so a device buffer or a
  /// new audio route cannot silently misalign the reference.
  void _maybeMeasureDelay(int now) {
    if (!_windowFull(now)) return;
    if (_window.length < 12 || _frameMs > maxDelay.inMilliseconds ~/ 8) {
      // A coarse capture stream (Android's `record` delivers 64 ms frames)
      // cannot resolve a delay finer than one frame, and a correlation over a
      // handful of points mis-picks. Leave the delay at zero — inside that
      // resolution — and look again shortly.
      _nextDelaySearchMs = now + 100;
      return;
    }
    if (now < _nextDelaySearchMs) return;
    _nextDelaySearchMs = now + delayRefresh.inMilliseconds;

    final frames = _window.length > 24
        ? _window.sublist(_window.length - 24)
        : _window;
    final step = math.max(1, delayStep.inMilliseconds);
    final maxLag = math.max(step, maxDelay.inMilliseconds);

    /// How much of the *variation* in microphone power tracks the reference
    /// power at [lagMs], from 0 (unrelated) to 1 (the same signal). Using
    /// correlation rather than explained power makes the search sensitive to the
    /// shape of the reply instead of to its average level, which is what tells
    /// one delay from another.
    double correlationAt(int lagMs) {
      var sumX = 0.0;
      var sumY = 0.0;
      var sumXX = 0.0;
      var sumYY = 0.0;
      var sumXY = 0.0;
      var count = 0;
      for (final sample in frames) {
        final reference = _referenceRms(
          sample.atMs - lagMs,
          sample.frameSamples,
        );
        if (reference <= 0) continue;
        final x = (reference * reference).toDouble();
        final y = (sample.mic * sample.mic).toDouble();
        sumX += x;
        sumY += y;
        sumXX += x * x;
        sumYY += y * y;
        sumXY += x * y;
        count++;
      }
      if (count < 4 || sumY <= 0) return 0;
      final meanX = sumX / count;
      final meanY = sumY / count;
      final varX = sumXX / count - meanX * meanX;
      final varY = sumYY / count - meanY * meanY;
      if (varX <= _flatVariance * meanX * meanX || varX <= 0) return 0;
      if (varY <= 0) return 0;
      final covariance = sumXY / count - meanX * meanY;
      final r = covariance / math.sqrt(varX * varY);
      return r * r;
    }

    final scores = <int, double>{};
    var excited = false;
    for (var lag = 0; lag <= maxLag; lag += step) {
      final score = correlationAt(lag);
      if (score <= 0) continue; // flat or empty reference at this lag
      excited = true;
      scores[lag] = score;
    }
    // A delayed copy is the shortest alignment that matches: when a longer lag
    // scores the same (a rhythmic passage can repeat in a short window), the
    // shorter one is the physical echo path.
    final coarse = _pickLeastLag(scores);
    var bestLag = coarse ?? -1;
    var bestScore = bestLag >= 0 ? scores[bestLag]! : 0.0;
    if (bestLag >= 0) {
      final fineStep = math.max(1, step ~/ 4);
      final fine = <int, double>{};
      for (var lag = bestLag - step; lag <= bestLag + step; lag += fineStep) {
        if (lag < 0 || lag > maxLag) continue;
        final score = correlationAt(lag);
        if (score <= 0) continue;
        fine[lag] = score;
      }
      final refined = _pickLeastLag(fine);
      if (refined != null && fine[refined]! >= bestScore * 0.98) {
        bestLag = refined;
        bestScore = fine[refined]!;
      }
    }
    // A weak best correlation means no delay explains the microphone: a flat
    // passage, or a microphone that does not hear the reply at all. Either way
    // there is nothing to align yet, so keep the previous estimate and look
    // again shortly. The decision below does not depend on the delay being
    // measured.
    if (!excited || bestLag < 0 || bestScore < 0.25) {
      _nextDelaySearchMs = now + 100;
      return;
    }
    _delayKnown = true;
    if (bestLag != _delayMs) {
      _delayMs = bestLag;
      _rebaseWindow();
    }
  }

  /// The shortest lag within 2% of the best score, so floating-point noise or a
  /// repeating passage cannot choose a longer delay than the real one.
  static int? _pickLeastLag(Map<int, double> scores) {
    if (scores.isEmpty) return null;
    final best = scores.values.reduce(math.max);
    final floor = best * 0.98;
    int? chosen;
    for (final entry in scores.entries) {
      if (entry.value < floor) continue;
      if (chosen == null || entry.key < chosen) chosen = entry.key;
    }
    return chosen;
  }

  /// Recomputes the window's reference levels after the delay estimate moves.
  void _rebaseWindow() {
    for (final sample in _window) {
      sample.reference = _referenceRms(
        sample.atMs - _delayMs,
        sample.frameSamples,
      );
    }
    // A longer delay can push the oldest frames out of the reference buffer;
    // they can no longer be classified, so drop them instead of counting their
    // whole level as unexplained.
    _window.removeWhere((sample) => sample.reference < minReference);
  }

  /// Comparison window length: the configured span, or enough of the device's
  /// own frames for a stable fit when capture frames are coarse (`record`
  /// delivers 64 ms frames on Android, so a 300 ms window would hold five
  /// points).
  int get _windowMs => math.max(speechHold.inMilliseconds, 8 * _frameMs);

  bool _windowFull(int now) =>
      _window.length > 2 && now - _window.first.atMs >= _windowMs;

  /// Drops frames from the window only once its *second* frame is outside the
  /// window, which guarantees the window can reach [speechHold] for any capture
  /// frame size. (Dropping as soon as the oldest frame left the window kept a
  /// 300 ms window at 256 ms with the 64 ms frames `record` delivers on Android,
  /// so the guard could never make a decision at all.)
  void _trimWindow(int now) {
    final windowMs = _windowMs;
    while (_window.length > 2 && now - _window[1].atMs >= windowMs) {
      _window.removeAt(0);
    }
  }

  List<Uint8List> _confirm(Uint8List pcm, int now) {
    _latchedUntilMs = now + latch.inMilliseconds;
    _window.clear();
    _bargeIns++;
    _admittedFrames++;
    final frames = <Uint8List>[for (final held in _held) held.pcm, pcm];
    _replayedFrames += _held.length;
    _clearHeld();
    return frames;
  }

  void _withhold(Uint8List pcm, int now, int level) {
    _filteredFrames++;
    if (level < minLevel) return;
    final windowMs = preRoll.inMilliseconds;
    if (windowMs <= 0) return;
    _held.add(_HeldFrame(pcm, now));
    _heldBytes += pcm.lengthInBytes;
    final maxBytes = inputSampleRate * 2 * windowMs ~/ 1000;
    while (_held.isNotEmpty &&
        (_heldBytes > maxBytes ||
            now - _held.first.atMs > windowMs ||
            _held.length > 96)) {
      _heldBytes -= _held.removeAt(0).pcm.lengthInBytes;
    }
  }

  void _clearHeld() {
    _held.clear();
    _heldBytes = 0;
  }

  /// Forgets the current playback window. Called when queued playback is
  /// flushed, because the flushed audio is no longer what the microphone will
  /// hear — held audio from the old turn must not be replayed into the new one.
  void flushPlayback() {
    _window.clear();
    _clearHeld();
    _latchedUntilMs = -1;
    _nextDelaySearchMs = 0;
    // Flushed audio will never be heard: it must not be treated as an echo
    // source for the new turn, and playback continues from now rather than from
    // the dropped backlog.
    _truncateReference(_clockMs());
    _scheduledUntilMs = -1;
  }

  /// Drops reference audio that was queued but never played.
  void _truncateReference(int atMs) {
    final target = atMs * _samplesPerMs;
    if (target < _referenceHead) _referenceHead = math.max(0, target);
  }

  /// Forgets everything. Called when a call ends.
  void reset() {
    flushPlayback();
    _referenceHead = 0;
    _referenceStartMs = 0;
    _reference.fillRange(0, _referenceCapacity, 0);
    _delayMs = 0;
    _delayKnown = false;
    _path = 0;
    _scheduledAheadMs = 0;
    _admittedFrames = 0;
    _filteredFrames = 0;
    _replayedFrames = 0;
    _bargeIns = 0;
  }

  /// Grows the reference with silence up to the playback cursor, so reference
  /// time and playback time stay identical.
  void _padReferenceTo(int atMs) {
    final target = atMs * _samplesPerMs;
    if (target <= _referenceHead) return;
    if (target - _referenceHead >= _referenceCapacity) {
      // The gap is longer than the ring holds; everything older is gone anyway.
      _reference.fillRange(0, _referenceCapacity, 0);
    } else {
      for (var sample = _referenceHead; sample < target; sample++) {
        _reference[sample & _referenceMask] = 0;
      }
    }
    _referenceHead = target;
  }

  /// Appends one chunk at 24 kHz into the 16 kHz reference ring.
  void _writeReference(Uint8List pcm, int samples) {
    final out = (samples * 2) ~/ 3;
    for (var j = 0; j < out; j++) {
      final position = 3 * j;
      final index = position >> 1;
      final first = _pcmAt(pcm, samples, index);
      final value = (position & 1) == 0
          ? first
          : (first + _pcmAt(pcm, samples, index + 1)) >> 1;
      _reference[_referenceHead & _referenceMask] = value;
      _referenceHead++;
    }
  }

  static int _pcmAt(Uint8List pcm, int samples, int index) {
    if (index < 0 || index >= samples) return 0;
    final offset = index * 2;
    var sample = pcm[offset] | (pcm[offset + 1] << 8);
    if (sample >= 0x8000) sample -= 0x10000;
    return sample;
  }

  /// Level of the reference audio that played [frameSamples] before [atMs].
  int _referenceRms(int atMs, int frameSamples) {
    if (frameSamples <= 0) return 0;
    final start = atMs * _samplesPerMs - frameSamples;
    final end = math.min(atMs * _samplesPerMs, _referenceHead);
    if (end <= start || end <= 0 || start >= _referenceHead) return 0;
    var from = math.max(start, _referenceHead - _referenceCapacity);
    if (from < 0) from = 0;
    if (end - from <= 0) return 0;
    var sum = 0;
    for (var sample = from; sample < end; sample++) {
      final value = _reference[sample & _referenceMask];
      sum += value * value;
    }
    return math.sqrt(sum / (end - from)).round();
  }

  /// Root-mean-square of mono PCM16 little-endian samples.
  static int _rms(Uint8List pcm) {
    final samples = pcm.lengthInBytes ~/ 2;
    if (samples == 0) return 0;
    var sum = 0;
    for (var i = 0; i < samples; i++) {
      final sample = _pcmAt(pcm, samples, i);
      sum += sample * sample;
    }
    return math.sqrt(sum / samples).round();
  }

  static int Function() _monotonicClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }
}

/// The power split of one comparison window: what was heard, what the reply
/// explains, and what is left over.
class _Fit {
  const _Fit(
    this.micPower,
    this.echoPower,
    this.addedPower,
    this.flat,
    this.samples,
  );

  final double micPower;
  final double echoPower;
  final double addedPower;

  /// True when the window's reference was too steady to fit, so the echo path
  /// came from the last passage that had a shape.
  final bool flat;

  /// How many window frames had a usable reference.
  final int samples;
}

/// One microphone frame inside the comparison window, with the level of the
/// reference that was playing at the same moment.
class _Sample {
  _Sample(this.atMs, this.mic, this.reference, this.frameSamples);

  final int atMs;
  final int mic;
  int reference;
  final int frameSamples;
}

/// A microphone frame withheld during playback, kept only long enough to be
/// replayed if the next frames confirm that the user was speaking.
class _HeldFrame {
  const _HeldFrame(this.pcm, this.atMs);

  final Uint8List pcm;
  final int atMs;
}
