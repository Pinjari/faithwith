import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Plays the fixed, authentic sample of one Live call voice in Settings.
///
/// Only bundled recordings of the real provider voice are played (see
/// `assets/voices/README.md`). A voice without a sample reports unavailable;
/// nothing is synthesized in its place, and the microphone and the Live Call
/// session are never touched.
abstract class VoicePreviewSource {
  /// Whether an authentic sample of [voiceId] is bundled.
  Future<bool> has(String voiceId);

  /// Plays [voiceId]'s sample from the start; [onDone] fires when it ends.
  Future<void> play(String voiceId, {void Function()? onDone});

  Future<void> stop();
}

String voicePreviewAsset(String voiceId) => 'assets/voices/$voiceId.m4a';

class AssetVoicePreviewSource implements VoicePreviewSource {
  AssetVoicePreviewSource({AssetBundle? bundle}) : _bundle = bundle;

  final AssetBundle? _bundle;
  AudioPlayer? _player;
  StreamSubscription<void>? _done;
  final Map<String, bool> _known = {};

  @override
  Future<bool> has(String voiceId) async {
    final cached = _known[voiceId];
    if (cached != null) return cached;
    try {
      final data = await (_bundle ?? rootBundle).load(
        voicePreviewAsset(voiceId),
      );
      return _known[voiceId] = data.lengthInBytes > 44;
    } catch (_) {
      return _known[voiceId] = false;
    }
  }

  @override
  Future<void> play(String voiceId, {void Function()? onDone}) async {
    await stop();
    final player = _player ??= AudioPlayer();
    await _done?.cancel();
    _done = player.onPlayerComplete.listen((_) => onDone?.call());
    // AssetSource paths are relative to `assets/`.
    await player.play(
      AssetSource(voicePreviewAsset(voiceId).substring('assets/'.length)),
    );
  }

  @override
  Future<void> stop() async {
    try {
      await _player?.stop();
    } catch (_) {}
  }
}

final voicePreviewSourceProvider = Provider<VoicePreviewSource>((ref) {
  final source = AssetVoicePreviewSource();
  ref.onDispose(() => unawaited(source.stop()));
  return source;
}, dependencies: const []);
