import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Hard cap enforced by the controller timer (auto-stop).
const voiceNoteMaxDuration = Duration(seconds: 60);

/// Pre-upload size ceiling, matching the Worker's 5,000,000-byte limit.
const voiceNoteMaxBytes = 5000000;

const voiceNoteFileName = 'note.m4a';

enum VoiceNoteStatus { idle, recording, pending, uploading }

/// Returns a directory the controller may use for one recording.
typedef VoiceRecordingDirectory = Future<Directory> Function();

/// Timer seam so tests can drive the recording clock without real time.
typedef VoiceTickScheduler = Timer Function(
  Duration interval,
  void Function() onTick,
);

/// Thin seam over the `record` plugin so the state machine is testable.
abstract class VoiceNoteRecorder {
  Future<bool> hasPermission();
  Future<void> start(String path);
  Future<String?> stop();
  Future<void> dispose();
}

/// Plays the local draft before it is sent. Never uploads anything.
abstract class VoiceNotePlayer {
  /// Plays [path] from the start. Throws when the file cannot be played.
  Future<void> play(String path);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> dispose();

  /// Called when playback reaches the end of the draft.
  set onComplete(void Function()? callback);
}

/// The existing `audioplayers` dependency, playing a local file.
class AudioPlayerVoiceNotePlayer implements VoiceNotePlayer {
  AudioPlayer? _player;
  StreamSubscription<void>? _completion;
  void Function()? _onComplete;

  AudioPlayer get _instance {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    _completion = player.onPlayerComplete.listen((_) => _onComplete?.call());
    return _player = player;
  }

  @override
  set onComplete(void Function()? callback) => _onComplete = callback;

  @override
  Future<void> play(String path) async {
    final player = _instance;
    await player.setReleaseMode(ReleaseMode.stop);
    await player.play(DeviceFileSource(path));
  }

  @override
  Future<void> pause() async => _player?.pause();

  @override
  Future<void> resume() async => _player?.resume();

  @override
  Future<void> stop() async => _player?.stop();

  @override
  Future<void> dispose() async {
    final player = _player;
    _player = null;
    await _completion?.cancel();
    _completion = null;
    if (player == null) return;
    try {
      await player.dispose();
    } catch (_) {
      // Already released.
    }
  }
}

enum VoiceNotePlayback { stopped, playing, paused }

class DeviceVoiceNoteRecorder implements VoiceNoteRecorder {
  AudioRecorder? _audio;

  AudioRecorder get _instance => _audio ??= AudioRecorder();

  @override
  Future<bool> hasPermission() => _instance.hasPermission();

  @override
  Future<void> start(String path) => _instance.start(
    const RecordConfig(encoder: AudioEncoder.aacLc),
    path: path,
  );

  @override
  Future<String?> stop() => _instance.stop();

  @override
  Future<void> dispose() async {
    final audio = _audio;
    _audio = null;
    if (audio == null) return;
    try {
      await audio.dispose();
    } catch (_) {
      // Already released.
    }
  }
}

/// Record -> Stop (or auto-stop at the cap) -> pending -> explicit Send/Discard.
///
/// Nothing is uploaded until [send] runs. Temp files are deleted after a
/// successful send, on discard, on stop failure, and on dispose; a pending note
/// is kept only when an upload fails so the user can retry. The recorder is
/// always stopped and disposed, even if a stop call throws.
class VoiceNoteController extends ChangeNotifier {
  VoiceNoteController({
    required this.recorder,
    VoiceRecordingDirectory? recordingDirectory,
    Future<int> Function(String path)? fileSize,
    this.maxDuration = voiceNoteMaxDuration,
    this.tickInterval = const Duration(seconds: 1),
    VoiceTickScheduler? scheduler,
    VoiceNotePlayer? player,
  }) : player = player ?? AudioPlayerVoiceNotePlayer(),
       recordingDirectory = recordingDirectory ?? _defaultRecordingDirectory,
       fileSize = fileSize ?? _defaultFileSize,
       scheduler = scheduler ?? _periodic;

  static Future<Directory> _defaultRecordingDirectory() async =>
      (await getTemporaryDirectory()).createTemp('companion_voice_');

  static Future<int> _defaultFileSize(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return 0;
    }
  }

  static Timer _periodic(Duration interval, void Function() onTick) =>
      Timer.periodic(interval, (_) => onTick());

  final VoiceNoteRecorder recorder;

  /// Replays the pending draft locally before Send.
  final VoiceNotePlayer player;
  VoiceNotePlayback _playback = VoiceNotePlayback.stopped;
  String? _playbackError;

  VoiceNotePlayback get playback => _playback;
  bool get isPlaying => _playback == VoiceNotePlayback.playing;

  /// Content-free message when the draft could not be played; the draft
  /// itself is kept and can still be sent or discarded.
  String? get playbackError => _playbackError;

  /// Play, pause or resume the pending draft.
  Future<void> togglePlayback() async {
    final path = pendingPath;
    if (_disposed || path == null) return;
    switch (_playback) {
      case VoiceNotePlayback.playing:
        _playback = VoiceNotePlayback.paused;
        _notify();
        await _safely(player.pause);
      case VoiceNotePlayback.paused:
        _playback = VoiceNotePlayback.playing;
        _notify();
        await _safely(player.resume);
      case VoiceNotePlayback.stopped:
        await _playFromStart(path);
    }
  }

  /// Plays the pending draft again from the beginning.
  Future<void> replay() async {
    final path = pendingPath;
    if (_disposed || path == null) return;
    await _safely(player.stop);
    await _playFromStart(path);
  }

  Future<void> _playFromStart(String path) async {
    _playbackError = null;
    player.onComplete = _onPlaybackComplete;
    _playback = VoiceNotePlayback.playing;
    _notify();
    try {
      await player.play(path);
    } catch (_) {
      _playback = VoiceNotePlayback.stopped;
      _playbackError = 'Could not play this voice note. You can still send it.';
      _notify();
    }
  }

  void _onPlaybackComplete() {
    if (_disposed) return;
    _playback = VoiceNotePlayback.stopped;
    _notify();
  }

  /// Stops replay: on send, discard, a new recording, leaving the screen.
  Future<void> stopPlayback() async {
    if (_playback == VoiceNotePlayback.stopped) return;
    _playback = VoiceNotePlayback.stopped;
    _notify();
    await _safely(player.stop);
  }

  Future<void> _safely(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // A playback failure never affects the draft.
    }
  }

  final VoiceRecordingDirectory recordingDirectory;
  final Future<int> Function(String path) fileSize;
  final Duration maxDuration;
  final Duration tickInterval;
  final VoiceTickScheduler scheduler;

  VoiceNoteStatus _status = VoiceNoteStatus.idle;
  Duration _elapsed = Duration.zero;
  String? _path;
  Directory? _directory;
  Timer? _timer;
  String? _error;
  bool _working = false;
  bool _disposed = false;

  VoiceNoteStatus get status => _status;
  bool get isRecording => _status == VoiceNoteStatus.recording;
  bool get isUploading => _status == VoiceNoteStatus.uploading;
  bool get hasPending => _status == VoiceNoteStatus.pending;
  bool get canSend => _status == VoiceNoteStatus.pending && _path != null;
  Duration get elapsed => _elapsed;
  Duration get remaining {
    final left = maxDuration - _elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  String get elapsedLabel => formatVoiceDuration(_elapsed);
  String get remainingLabel => formatVoiceDuration(remaining);
  String? get errorMessage => _error;
  String? get pendingPath => canSend ? _path : null;

  Future<bool> start() async {
    if (_disposed || _working || _status != VoiceNoteStatus.idle) return false;
    await stopPlayback();
    _working = true;
    _error = null;
    var started = false;
    try {
      if (!await recorder.hasPermission()) {
        _error = 'Enable microphone access to record a voice note.';
        return false;
      }
      final directory = await recordingDirectory();
      _directory = directory;
      final path = '${directory.path}/$voiceNoteFileName';
      await recorder.start(path);
      started = true;
      if (_disposed) {
        await _releaseRecorder();
        await _resetIdle();
        return false;
      }
      _path = path;
      _elapsed = Duration.zero;
      _status = VoiceNoteStatus.recording;
      _timer = scheduler(tickInterval, _onTick);
      return true;
    } catch (_) {
      _error = 'Could not start the recorder. Try again.';
      if (started) await _releaseRecorder();
      await _resetIdle();
      return false;
    } finally {
      _working = false;
      _notify();
    }
  }

  Future<void> _releaseRecorder() async {
    try {
      await recorder.stop();
    } catch (_) {
      // Recorder never started or already stopped.
    }
  }

  void _onTick() {
    if (_status != VoiceNoteStatus.recording) return;
    _elapsed += tickInterval;
    _notify();
    if (_elapsed >= maxDuration) unawaited(stop());
  }

  /// Stops recording and moves to [VoiceNoteStatus.pending]; never throws.
  Future<void> stop() async {
    if (_disposed || _working || _status != VoiceNoteStatus.recording) return;
    _working = true;
    _error = null;
    String? path;
    try {
      path = await recorder.stop();
    } catch (_) {
      path = null;
    }
    // Cancel first: a tick landing during the size check must not re-enter stop().
    _timer?.cancel();
    _timer = null;
    _working = false;
    if (_disposed) {
      await _resetIdle();
      return;
    }
    if (path == null) {
      _error = 'Could not finish the recording. Try again.';
      await _resetIdle();
      return;
    }
    _path = path;
    if (await fileSize(path) > voiceNoteMaxBytes) {
      _error = 'Voice notes must be under 5 MB.';
      await _resetIdle();
      return;
    }
    if (_disposed) {
      await _resetIdle();
      return;
    }
    _timer?.cancel();
    _timer = null;
    _status = VoiceNoteStatus.pending;
    _notify();
  }

  /// Uploads the pending note. Only call after an explicit user action.
  Future<void> send(Future<void> Function(String path) upload) async {
    final path = _path;
    if (_disposed || path == null || _status != VoiceNoteStatus.pending) return;
    await stopPlayback();
    _error = null;
    _status = VoiceNoteStatus.uploading;
    _notify();
    try {
      await upload(path);
      await _resetIdle();
    } catch (_) {
      _status = VoiceNoteStatus.pending;
      _notify();
      rethrow;
    }
  }

  /// Drops the pending (or in-flight recording) note and its temp files.
  Future<void> discard() async {
    if (_disposed || _status == VoiceNoteStatus.uploading) return;
    await stopPlayback();
    if (_status == VoiceNoteStatus.recording) {
      _timer?.cancel();
      _timer = null;
      try {
        await recorder.stop();
      } catch (_) {
        // Nothing else to do: the temp directory is deleted below.
      }
    }
    _error = null;
    await _resetIdle();
  }

  Future<void> _resetIdle() async {
    _playback = VoiceNotePlayback.stopped;
    _playbackError = null;
    _timer?.cancel();
    _timer = null;
    _status = VoiceNoteStatus.idle;
    _elapsed = Duration.zero;
    _cleanup();
    _notify();
  }

  /// Synchronous deletion so temp files are always removed even during
  /// teardown, where awaiting I/O is not possible.
  void _cleanup() {
    final path = _path;
    final directory = _directory;
    _path = null;
    _directory = null;
    if (path != null) {
      try {
        final file = File(path);
        if (file.existsSync()) file.deleteSync();
      } catch (_) {
        // Temp file already gone or locked.
      }
    }
    if (directory != null) {
      try {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      } catch (_) {
        // Temp directory already gone or locked.
      }
    }
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    final wasRecording = _status == VoiceNoteStatus.recording;
    _status = VoiceNoteStatus.idle;
    _elapsed = Duration.zero;
    unawaited(_release(wasRecording));
    super.dispose();
  }

  Future<void> _release(bool wasRecording) async {
    await _safely(player.stop);
    await _safely(player.dispose);
    if (wasRecording) await _releaseRecorder();
    try {
      await recorder.dispose();
    } catch (_) {
      // Recorder handle already released.
    }
    _cleanup();
  }
}

String formatVoiceDuration(Duration duration) {
  final total = duration.isNegative ? 0 : duration.inSeconds;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Builds the per-screen controller; tests override this to inject fakes.
final voiceNoteControllerFactoryProvider =
    Provider<VoiceNoteController Function()>(
      (ref) =>
          () => VoiceNoteController(recorder: DeviceVoiceNoteRecorder()),
      dependencies: [],
    );
