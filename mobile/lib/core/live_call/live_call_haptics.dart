import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'live_call_audio.dart';

/// A very light cue that the companion's reply has become audible.
enum LiveCallHapticCue {
  /// One cue per model turn, when playback has actually started.
  speechStart,

  /// An optional, sparse cue during a long reply.
  speechProgress,
}

/// Platform haptics behind a tiny seam.
///
/// Flutter's [HapticFeedback] goes through `View.performHapticFeedback` on
/// Android, which already honours the user's system "touch feedback" setting
/// and does nothing when the device has no vibrator. No VIBRATE permission or
/// direct [Vibrator] access is needed, and the app never overrides the system
/// setting. Keeping the seam means tests can count cues without touching a
/// device.
abstract class LiveCallHaptics {
  /// Whether this platform can produce a haptic cue at all.
  Future<bool> isAvailable();

  /// Fires one very light, one-shot cue. Never throws.
  Future<void> cue();
}

/// [HapticFeedback.selectionClick] is the lightest system tick available, and
/// is intentionally used for every cue: the feature must be felt, never
/// noticed as a buzz.
class PlatformLiveCallHaptics implements LiveCallHaptics {
  const PlatformLiveCallHaptics({MethodChannel? channel}) : _channel = channel;

  final MethodChannel? _channel;
  static bool? _androidAvailable;

  @override
  Future<bool> isAvailable() async {
    if (kIsWeb) return false;
    if (defaultTargetPlatform != TargetPlatform.android) {
      return defaultTargetPlatform == TargetPlatform.iOS;
    }
    final cached = _androidAvailable;
    if (cached != null) return cached;
    var available = true;
    try {
      // Same channel as the call audio. When the platform does not implement
      // the query (older build, test harness), fall back to platform support;
      // the OS still honours its own touch-feedback setting.
      available =
          await (_channel ?? const MethodChannel(liveAudioChannelName))
              .invokeMethod<bool>('hapticsAvailable') ??
          true;
    } on MissingPluginException {
      available = true;
    } on PlatformException {
      available = true;
    }
    _androidAvailable = available;
    return available;
  }

  @override
  Future<void> cue() async {
    try {
      await HapticFeedback.selectionClick();
    } catch (_) {
      // A platform without haptics, or a denied system setting, is a no-op.
    }
  }
}

/// Remembers the user's on/off choice across launches.
abstract class LiveCallHapticsPreference {
  Future<bool> enabled();

  Future<void> setEnabled(bool value);
}

/// File-backed preference, using only the existing `path_provider` dependency.
///
/// The default is **on**: the cue is one soft tick at the start of a reply, not
/// a notification stream. Missing or unreadable storage degrades to that
/// default rather than blocking the call.
class FileLiveCallHapticsPreference implements LiveCallHapticsPreference {
  FileLiveCallHapticsPreference({
    this.fileName = 'live_call_haptics_enabled',
    Future<Directory?> Function()? directory,
  }) : _directory = directory;

  final String fileName;
  final Future<Directory?> Function()? _directory;

  bool _enabled = true;

  Future<File?> _file() async {
    try {
      // No `.timeout()` here: this load is fire-and-forget from the controller,
      // and a pending timeout timer makes widget tests fail their invariant
      // check. Platform storage either answers or throws; a stalled platform
      // channel simply leaves the default (on) in force.
      final directory = _directory != null
          ? await _directory()
          : await getApplicationSupportDirectory();
      if (directory == null) return null;
      if (!directory.existsSync()) directory.createSync(recursive: true);
      return File('${directory.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> enabled() async {
    final file = await _file();
    if (file == null) return _enabled;
    try {
      if (!file.existsSync()) return _enabled;
      final value = file.readAsStringSync().trim();
      if (value == '0') _enabled = false;
      if (value == '1') _enabled = true;
    } catch (_) {
      // Keep the last known value.
    }
    return _enabled;
  }

  @override
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      file.writeAsStringSync(value ? '1' : '0');
    } catch (_) {
      // The choice still applies to this launch.
    }
  }
}

/// In-memory preference for tests and the offline preview.
class InMemoryLiveCallHapticsPreference implements LiveCallHapticsPreference {
  InMemoryLiveCallHapticsPreference({bool enabled = true}) : _enabled = enabled;

  bool _enabled;

  @override
  Future<bool> enabled() async => _enabled;

  @override
  Future<void> setEnabled(bool value) async => _enabled = value;
}

/// Decides *when* a cue is allowed. Pure and clock-injected, so the cadence is
/// testable without a device or real time.
///
/// Rules:
/// * exactly one [LiveCallHapticCue.speechStart] per audible turn;
/// * at most [maxProgressCues] extra cues, at [progressCueMs] of **played**
///   audio, never closer than [minGapMs] apart;
/// * nothing at all while disabled or after [endTurn].
///
/// There is deliberately no "chunk" entry point. A queued chunk is not audible
/// speech, so it can never produce a cue.
class LiveCallHapticsPolicy {
  LiveCallHapticsPolicy({
    this.enabled = true,
    List<int> progressCueMs = const [20000, 45000],
    this.minGapMs = 15000,
    this.maxProgressCues = 2,
  }) : progressCueMs = List<int>.unmodifiable(progressCueMs);

  bool enabled;

  /// Audible milliseconds at which an optional progress cue may fire.
  final List<int> progressCueMs;

  /// Minimum spacing between any two cues in the same turn.
  final int minGapMs;

  /// Upper bound on the optional cues in one turn (the start cue is extra).
  final int maxProgressCues;

  bool _turnActive = false;
  bool _startFired = false;
  int _progressCues = 0;
  int _nextThreshold = 0;
  int _lastCueAtMs = 0;

  /// Whether a turn is currently accepting cues.
  bool get turnActive => _turnActive;

  /// Starts a new audible turn. Called from the sink's audible-start signal,
  /// never from a queued chunk.
  void beginTurn(int atMs) {
    _turnActive = true;
    _startFired = false;
    _progressCues = 0;
    _nextThreshold = 0;
    _lastCueAtMs = atMs;
  }

  /// One soft cue when speech becomes audible.
  LiveCallHapticCue? audibleStart(int atMs) {
    if (!enabled || !_turnActive || _startFired) return null;
    _startFired = true;
    _lastCueAtMs = atMs;
    return LiveCallHapticCue.speechStart;
  }

  /// Sparse cue for a long reply. [playedMs] is real playback progress from the
  /// device, not the number of bytes received.
  LiveCallHapticCue? progress(int atMs, int playedMs) {
    if (!enabled || !_turnActive) return null;
    if (_progressCues >= maxProgressCues ||
        _nextThreshold >= progressCueMs.length) {
      return null;
    }
    if (playedMs < progressCueMs[_nextThreshold]) return null;
    // Consume every threshold this poll crossed, so a burst of queued audio
    // cannot produce a burst of cues.
    while (_nextThreshold < progressCueMs.length &&
        playedMs >= progressCueMs[_nextThreshold]) {
      _nextThreshold++;
    }
    if (atMs - _lastCueAtMs < minGapMs) return null;
    _progressCues++;
    _lastCueAtMs = atMs;
    return LiveCallHapticCue.speechProgress;
  }

  /// The turn ended (turn complete, interruption or call end): no further cue.
  void endTurn() {
    _turnActive = false;
  }

  /// Disabling takes effect immediately for the rest of this call and persists
  /// for the next one through the driver.
  void setEnabled(bool value) {
    enabled = value;
    if (!value) endTurn();
  }
}

/// Wires the policy to the platform and to the **audible** playback progress.
///
/// The controller owns this object. It only forwards lifecycle events; all
/// cadence and gating live here, so an interrupted call, a disabled switch or a
/// queued-but-silent chunk cannot produce a cue.
class LiveCallHapticsDriver {
  LiveCallHapticsDriver({
    LiveCallHaptics haptics = const PlatformLiveCallHaptics(),
    LiveCallHapticsPreference? preference,
    LiveCallHapticsPolicy? policy,
    this.pollInterval = const Duration(seconds: 1),
    Future<int?> Function()? playedMs,
    Stopwatch? clock,
  }) : _haptics = haptics,
       _preference = preference ?? FileLiveCallHapticsPreference(),
       _policy = policy ?? LiveCallHapticsPolicy(),
       _playedMs = playedMs,
       _clock = clock ?? (Stopwatch()..start());

  final LiveCallHaptics _haptics;
  final LiveCallHapticsPreference _preference;
  final LiveCallHapticsPolicy _policy;
  final Future<int?> Function()? _playedMs;
  final Stopwatch _clock;
  final Duration pollInterval;

  bool _available = false;
  bool _loaded = false;
  bool _disposed = false;
  int _generation = 0;
  Timer? _timer;
  int _cuesFired = 0;

  // The platform's played counter covers the whole call. Progress cues are
  // about *this* reply, so the first sample of a turn becomes its baseline;
  // otherwise the second reply of a call would cue almost at once.
  int? _turnPlayedBaseMs;

  /// Whether the user wants cues. Defaults on until storage says otherwise.
  bool get enabled => _policy.enabled;

  /// Whether the device/platform can produce a cue.
  bool get available => _available;

  /// Whether a progress poll is currently scheduled.
  bool get polling => _timer != null;

  /// Number of cues actually sent, for tests and content-free diagnostics.
  int get cuesFired => _cuesFired;

  /// Loads the saved choice and platform capability once. Safe to call on every
  /// start; later calls refresh the saved preference so Settings changes apply
  /// to the next call.
  Future<void> load() async {
    if (_disposed) return;
    if (!_loaded) {
      _loaded = true;
      try {
        _available = await _haptics.isAvailable();
      } catch (_) {
        _available = false;
      }
    }
    if (_disposed) return;
    try {
      _policy.setEnabled(await _preference.enabled());
    } catch (_) {
      // Keep the default (on).
    }
  }

  /// Persists the switch. A disabled cue set stops any timer immediately.
  Future<void> setEnabled(bool value) async {
    _policy.setEnabled(value);
    if (!value) _stopTimer();
    try {
      await _preference.setEnabled(value);
    } catch (_) {
      // The in-memory choice still applies.
    }
  }

  /// Starts a fresh call. Clears any cue state from the previous one.
  void beginCall() {
    _generation++;
    _stopTimer();
    _policy.endTurn();
  }

  /// Called only from the audio sink's `onAudibleStart` callback: playback has
  /// actually left the device. A chunk being queued is never enough.
  void audibleStarted() {
    if (_disposed || !_available || !_policy.enabled) return;
    // The sink sends one audible-start per turn; ignore a duplicate signal
    // rather than restarting the cue budget for the same reply.
    if (_policy.turnActive) return;
    final at = _clock.elapsedMilliseconds;
    _policy.beginTurn(at);
    _turnPlayedBaseMs = null;
    _fire(_policy.audibleStart(at));
    if (_policy.enabled && _policy.progressCueMs.isNotEmpty) {
      _startTimer();
    }
  }

  /// Called on turn completion, interruption, provider close or call end.
  void endTurn() {
    _policy.endTurn();
    _stopTimer();
  }

  /// Ends the call: no future cue may fire, even if a poll is in flight.
  void endCall() {
    _generation++;
    endTurn();
  }

  /// One progress poll. The timer calls this; tests call it directly.
  Future<void> pollOnce(int playedMs) async {
    if (_disposed || !_available || !_policy.enabled) return;
    if (!_policy.turnActive) return;
    final cue = _policy.progress(_clock.elapsedMilliseconds, playedMs);
    if (cue == null) return;
    _fire(cue);
    if (!_policy.enabled ||
        _policy.progressCueMs.isEmpty ||
        _cuesFired >= 1 + _policy.maxProgressCues) {
      _stopTimer();
    }
  }

  void _startTimer() {
    if (_timer != null || _playedMs == null || _disposed) return;
    _timer = Timer.periodic(pollInterval, (_) => unawaited(_poll()));
  }

  Future<void> _poll() async {
    final playedMs = _playedMs;
    if (playedMs == null || _timer == null || _disposed) return;
    final generation = _generation;
    int? played;
    try {
      played = await playedMs();
    } catch (_) {
      return;
    }
    // The call may have ended, or the turn been interrupted, while the platform
    // query was in flight.
    if (_disposed || generation != _generation || _timer == null) return;
    if (played == null || played <= 0) return;
    // The first poll lands about one interval into the reply.
    final base = _turnPlayedBaseMs ??= math.max(
      0,
      played - pollInterval.inMilliseconds,
    );
    await pollOnce(played - base);
  }

  void _fire(LiveCallHapticCue? cue) {
    if (cue == null || _disposed) return;
    _cuesFired++;
    unawaited(_haptics.cue());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _stopTimer();
    _policy.endTurn();
  }
}

/// Shared haptics preference store, used by both Settings and Live Call.
final liveCallHapticsPreferenceProvider = Provider<LiveCallHapticsPreference>(
  (ref) => FileLiveCallHapticsPreference(),
  dependencies: const [],
);

/// Observable haptics setting so Settings and the active call screen stay in sync.
class LiveCallHapticsSettings extends ChangeNotifier {
  LiveCallHapticsSettings(this._preference);

  final LiveCallHapticsPreference _preference;
  bool _enabled = true;
  bool _loaded = false;

  bool get enabled => _enabled;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      _enabled = await _preference.enabled();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value && _loaded) return;
    _loaded = true;
    _enabled = value;
    notifyListeners();
    try {
      await _preference.setEnabled(value);
    } catch (_) {}
  }

  void syncFromCall(bool value) {
    _loaded = true;
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();
  }
}

final liveCallHapticsSettingsProvider =
    ChangeNotifierProvider<LiveCallHapticsSettings>((ref) {
      final settings = LiveCallHapticsSettings(
        ref.watch(liveCallHapticsPreferenceProvider),
      );
      unawaited(settings.load());
      return settings;
    }, dependencies: [liveCallHapticsPreferenceProvider]);
