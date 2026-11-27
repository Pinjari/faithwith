import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'audio_focus.dart';
import 'reply_language.dart';

/// Device text-to-speech, behind an interface so tests never touch a real
/// engine. This is the phone's own voice, not the Live Call voice.
abstract class SpeechEngine {
  /// Starts speaking; resolves false when the device cannot speak.
  Future<bool> speak(String text, {String? language});
  Future<void> stop();

  /// Called when speech finished on its own or failed. Not called for a
  /// [stop] the app asked for: the controller already reset its state, and a
  /// late cancel callback must never end the next reply's playback.
  set onFinished(void Function()? callback);
}

class FlutterTtsSpeechEngine implements SpeechEngine {
  FlutterTts? _tts;
  void Function()? _onFinished;

  FlutterTts get _engine {
    final existing = _tts;
    if (existing != null) return existing;
    final tts = FlutterTts();
    tts.setCompletionHandler(() => _onFinished?.call());
    tts.setErrorHandler((_) => _onFinished?.call());
    return _tts = tts;
  }

  @override
  set onFinished(void Function()? callback) => _onFinished = callback;

  @override
  Future<bool> speak(String text, {String? language}) async {
    try {
      final engine = _engine;
      await engine.awaitSpeakCompletion(false);
      await engine.setLanguage(ttsLocaleForLanguage(language));
      final result = await engine.speak(text);
      return result == 1 || result == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts?.stop();
    } catch (_) {}
  }
}

/// Plays one Chat reply aloud at a time.
///
/// Tied to a reply id, so the speaker button on that reply (and only that
/// one) shows Stop. Starting another reply stops the first; leaving Chat,
/// starting a voice-note preview or a Live Call stops it through the shared
/// [AudioFocusCoordinator]. No text is logged or stored.
class ReadAloudController extends ChangeNotifier {
  ReadAloudController({required SpeechEngine engine, required this.focus})
    : _engine = engine {
    _engine.onFinished = _finished;
  }

  final SpeechEngine _engine;
  final AudioFocusCoordinator focus;
  String? _playingId;
  Object? _focusToken;
  bool _unavailable = false;
  bool _disposed = false;

  /// The reply being read now, if any.
  String? get playingId => _playingId;

  /// The device has no usable speech engine (shown once, beside the button).
  bool get unavailable => _unavailable;

  bool isPlaying(String replyId) => _playingId == replyId;

  /// Play [text] for [replyId], or stop it when it is the one playing.
  Future<void> toggle(String replyId, String text, {String? language}) async {
    if (_disposed) return;
    if (_playingId == replyId) return stop();
    final spoken = speakableText(text);
    if (spoken.isEmpty) return;
    // Claiming focus stops the reply that was playing (this controller's own
    // stop) and any other app audio.
    _focusToken = await focus.claim('read-aloud', _stopEngine);
    if (_disposed) return;
    _playingId = replyId;
    _notify();
    final ok = await _engine.speak(spoken, language: language);
    if (_disposed) return;
    if (!ok) {
      _unavailable = true;
      _playingId = null;
      focus.release(_focusToken);
      _notify();
    } else if (_unavailable) {
      _unavailable = false;
      _notify();
    }
  }

  /// Stops reading (button, leaving Chat, sign-out).
  Future<void> stop() async {
    if (_playingId == null) return;
    focus.release(_focusToken);
    await _stopEngine();
  }

  Future<void> _stopEngine() async {
    _playingId = null;
    _notify();
    await _engine.stop();
  }

  void _finished() {
    if (_playingId == null) return;
    _playingId = null;
    focus.release(_focusToken);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_playingId != null) unawaited(_engine.stop());
    focus.release(_focusToken);
    super.dispose();
  }
}

/// Reply text as it should be spoken: markdown emphasis and list markers are
/// not read out as symbols.
String speakableText(String text) => text
    .replaceAll(RegExp(r'[*_`#>]+'), '')
    .replaceAll(RegExp(r'^\s*[-•]\s+', multiLine: true), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

final speechEngineProvider = Provider<SpeechEngine>(
  (ref) => FlutterTtsSpeechEngine(),
  dependencies: const [],
);

final readAloudProvider = ChangeNotifierProvider<ReadAloudController>(
  (ref) => ReadAloudController(
    engine: ref.watch(speechEngineProvider),
    focus: ref.watch(audioFocusProvider),
  ),
  dependencies: [speechEngineProvider, audioFocusProvider],
);
