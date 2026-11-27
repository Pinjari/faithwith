import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:material_ui/material_ui.dart'
    show AnimationController, TickerProvider;

import 'onboarding_script.dart';
import 'onboarding_tokens.dart';

/// Thin seam over a local audio player so the narration timeline is testable
/// without an audio plugin (and so a build without bundled files never
/// constructs one at all).
abstract class NarrationPlayer {
  Future<void> play(
    String asset, {
    Duration at = Duration.zero,
    double volume = 1,
  });
  Future<void> setVolume(double volume);
  Future<void> pause();
  Future<void> resume();
  Future<void> seek(Duration at);
  Future<void> stop();
  Future<void> dispose();
}

/// `audioplayers` implementation. Assets live under `assets/audio/`.
class AudioPlayerNarration implements NarrationPlayer {
  AudioPlayer? _player;

  AudioPlayer get _instance => _player ??= AudioPlayer();

  static String _relative(String asset) =>
      asset.startsWith('assets/') ? asset.substring('assets/'.length) : asset;

  @override
  Future<void> play(
    String asset, {
    Duration at = Duration.zero,
    double volume = 1,
  }) async {
    final player = _instance;
    await player.setReleaseMode(ReleaseMode.stop);
    await player.setVolume(volume);
    await player.play(AssetSource(_relative(asset)), position: at);
  }

  @override
  Future<void> setVolume(double volume) => _instance.setVolume(volume);

  @override
  Future<void> pause() => _instance.pause();

  @override
  Future<void> resume() => _instance.resume();

  @override
  Future<void> seek(Duration at) => _instance.seek(at);

  @override
  Future<void> stop() => _instance.stop();

  @override
  Future<void> dispose() async {
    final player = _player;
    _player = null;
    if (player == null) return;
    try {
      await player.dispose();
    } catch (_) {
      // Already released.
    }
  }
}

/// Where the story looks for narration. Overridable so tests (and any preview
/// shell) can supply a fake player and bundle without touching a plugin.
final onboardingNarrationBundleProvider = Provider<AssetBundle>(
  (ref) => rootBundle,
  dependencies: [],
);

final onboardingNarrationPlayerFactoryProvider =
    Provider<NarrationPlayer Function()>(
      (ref) =>
          () => AudioPlayerNarration(),
      dependencies: [],
    );

/// Owns narration for the first-run story: one scene at a time, muted by
/// default until the user starts it, a gentle 300ms fade-in when played, and
/// immediate stop on Skip, Back, backgrounding, or completion.
///
/// Everything here is best-effort. A missing asset, a platform that cannot
/// play, or a player error downgrades the story to captions only instead of
/// blocking it. The flow always owns pacing; this class only follows it.
class OnboardingAudioController extends ChangeNotifier {
  OnboardingAudioController({
    required TickerProvider vsync,
    NarrationPlayer Function()? playerFactory,
    AssetBundle? bundle,
    bool soundEnabled = false,
    this.fadeIn = OnboardingMotion.fadeIn,
    this.fadeOut = OnboardingMotion.fadeOut,
  }) : _playerFactory = playerFactory ?? (() => AudioPlayerNarration()),
       _bundle = bundle ?? rootBundle,
       _soundEnabled = soundEnabled {
    _fade = AnimationController(vsync: vsync, duration: fadeIn, value: 0)
      ..addListener(_onFadeTick);
  }

  final NarrationPlayer Function() _playerFactory;
  final AssetBundle _bundle;
  final Duration fadeIn;
  final Duration fadeOut;

  late final AnimationController _fade;
  NarrationPlayer? _player;

  bool _soundEnabled;
  bool _available = false;
  bool _prepared = false;
  bool _playing = false;
  bool _disposed = false;
  int? _scene;
  int? _loadedScene;
  Duration _position = Duration.zero;

  /// Muted until the user starts narration; playback preference, not asset state.
  bool get soundEnabled => _soundEnabled;

  /// Whether all four narration files are actually bundled in this build.
  bool get narrationAvailable => _available;

  bool get isPlaying => _playing;

  /// The scene whose narration is loaded, if any.
  int? get scene => _scene;

  /// How far into the current scene's script the flow has moved. Used to
  /// resume in sync after unmuting.
  Duration get position => _position;

  @visibleForTesting
  double get volume => _fade.value;

  /// Checks every bundled narration file once. Callers may skip this; [enterScene]
  /// verifies lazily on the first real playback attempt.
  Future<void> prepare() async {
    if (_prepared || _disposed) return;
    _prepared = true;
    var complete = true;
    for (final script in onboardingScripts) {
      try {
        await _bundle.load(script.asset);
      } catch (_) {
        complete = false;
        break;
      }
    }
    _available = complete;
    if (!_disposed) notifyListeners();
  }

  /// Starts narration for [index] from the top, fading in over [fadeIn].
  ///
  /// Silent no-op when the user has muted, when assets are missing, or when a
  /// player error occurs — in every case the captions keep going.
  /// Ceiling for any single platform audio call. A stuck channel must never
  /// hold the story, the fade, or the completion write hostage.
  static const playerTimeout = Duration(seconds: 2);

  /// Runs one player action with a timeout; false means "not working".
  Future<bool> _run(
    Future<void> Function(NarrationPlayer player) action,
  ) async {
    final player = _player;
    if (player == null) return false;
    try {
      await action(player).timeout(playerTimeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> enterScene(int index) async {
    if (_disposed) return;
    _scene = index;
    _position = Duration.zero;
    _fade.stop();
    _fade.value = 0;
    await prepare();
    if (_disposed) return;
    if (!_soundEnabled || !_available) {
      _playing = false;
      if (_loadedScene != null) {
        _loadedScene = null;
        unawaited(_run((player) => player.stop()));
      }
      notifyListeners();
      return;
    }
    _playerOrCreate();
    final started = await _run(
      (player) => player.play(onboardingScripts[index].asset, volume: 0),
    );
    if (started) {
      _loadedScene = index;
      _playing = true;
      _fade.duration = fadeIn;
      _fade.forward(from: 0);
    } else {
      _available = false;
      _playing = false;
    }
    if (!_disposed) notifyListeners();
  }

  /// The flow reports its caption clock so unmuting can resume in sync.
  void notePosition(Duration position) => _position = position;

  /// Silences narration immediately (mute) or fades it back in at the current
  /// script position (unmute). Captions are never affected.
  Future<void> setSoundEnabled(bool enabled) async {
    if (_disposed || enabled == _soundEnabled) return;
    _soundEnabled = enabled;
    _fade.stop();
    if (!enabled) {
      // The fade value is the effective volume: muting drops it to silence
      // immediately, so `volume` never lies about what is audible. The platform
      // pause is best-effort and never awaited: mute must feel instant.
      _fade.value = 0;
      if (_playing) {
        _playing = false;
        unawaited(_run((player) => player.setVolume(0)));
        unawaited(_run((player) => player.pause()));
      }
    } else {
      await prepare();
      final scene = _scene;
      if (_disposed || !_soundEnabled || !_available || scene == null) {
        if (!_disposed) notifyListeners();
        return;
      }
      _playerOrCreate();
      final started = await _run((player) async {
        if (_loadedScene == scene) {
          await player.seek(_position);
          await player.setVolume(0);
          await player.resume();
        } else {
          await player.play(
            onboardingScripts[scene].asset,
            at: _position,
            volume: 0,
          );
        }
      });
      if (started) {
        _loadedScene = scene;
        _playing = true;
        _fade.duration = fadeIn;
        _fade.forward(from: 0);
      } else {
        _available = false;
        _playing = false;
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// Stops and mutes narration immediately (on Back, Skip, or backgrounding).
  void stopImmediately() {
    if (_disposed) return;
    _soundEnabled = false;
    _fade.stop();
    _fade.value = 0;
    final wasPlaying = _playing;
    _playing = false;
    _loadedScene = null;
    if (wasPlaying) {
      unawaited(_run((player) => player.setVolume(0)));
      unawaited(_run((player) => player.stop()));
    }
    notifyListeners();
  }

  /// Fades narration out over [duration] (300ms at the end of the story) and
  /// releases the player.
  Future<void> fadeOutAndStop([Duration? duration]) async {
    if (_disposed) return;
    final length = duration ?? fadeOut;
    _fade.stop();
    if (length == Duration.zero) {
      _fade.value = 0;
    } else {
      _fade.duration = length;
      try {
        await _fade.reverse(from: _fade.value);
      } catch (_) {
        // Interrupted by dispose.
      }
    }
    final wasPlaying = _playing;
    _playing = false;
    // Releasing the platform player is fire-and-forget: the story's ending is
    // never gated on an audio channel that may already be gone.
    if (wasPlaying) unawaited(_run((player) => player.stop()));
    if (!_disposed) notifyListeners();
  }

  void _onFadeTick() {
    final player = _player;
    if (player == null || _disposed) return;
    // Errors only mean the player is gone; the fade must not throw.
    player.setVolume(_fade.value).catchError((_) {});
  }

  NarrationPlayer _playerOrCreate() => _player ??= _playerFactory();

  @override
  void dispose() {
    _disposed = true;
    _fade.dispose();
    final player = _player;
    _player = null;
    if (player != null) {
      player.dispose().catchError((_) {});
    }
    super.dispose();
  }
}
