import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The one place that decides which app audio may play right now.
///
/// Chat read-aloud, the voice-note preview, the Settings voice preview and a
/// Live Call all claim focus before they make a sound. A new claim stops the
/// previous owner first, so only one of them is ever audible. Content-free:
/// it holds owner names and stop callbacks, never audio or text.
class AudioFocusCoordinator {
  Object? _token;
  String? _owner;
  Future<void> Function()? _stop;

  /// Who holds focus now (`read-aloud`, `voice-note`, `voice-preview`,
  /// `live-call`), or null.
  String? get owner => _owner;

  /// Takes focus for [owner] and stops whoever held it. Returns a token for
  /// [release]; a later claim (even by the same owner) supersedes it.
  Future<Object> claim(String owner, Future<void> Function() stop) async {
    final previous = _stop;
    final token = Object();
    _token = token;
    _owner = owner;
    _stop = stop;
    if (previous != null) {
      try {
        await previous();
      } catch (_) {
        // A player that failed to stop must not block the next one.
      }
    }
    return token;
  }

  /// Gives focus back when playback ended on its own. A stale token (focus was
  /// already taken by someone else) changes nothing.
  void release(Object? token) {
    if (token == null || !identical(token, _token)) return;
    _token = null;
    _owner = null;
    _stop = null;
  }

  /// Stops whatever is playing (leaving a screen, starting the microphone).
  Future<void> stopAll() async {
    final stop = _stop;
    _token = null;
    _owner = null;
    _stop = null;
    if (stop == null) return;
    try {
      await stop();
    } catch (_) {}
  }
}

final audioFocusProvider = Provider<AudioFocusCoordinator>(
  (ref) => AudioFocusCoordinator(),
  dependencies: const [],
);
