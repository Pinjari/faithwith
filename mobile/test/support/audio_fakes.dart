import 'package:christian_companion_app/features/onboarding/onboarding_audio_controller.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart' show ByteData, CachingAssetBundle;

/// Records every call so fades, mutes, and resume points are observable.
class FakeNarrationPlayer implements NarrationPlayer {
  final List<String> played = [];
  final List<double> volumes = [];
  final List<Duration?> seeks = [];
  int pauses = 0;
  int resumes = 0;
  int stops = 0;
  int disposes = 0;
  Object? playError;

  @override
  Future<void> play(
    String asset, {
    Duration at = Duration.zero,
    double volume = 1,
  }) async {
    if (playError != null) throw playError!;
    played.add(asset);
    volumes.add(volume);
  }

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> resume() async => resumes++;

  @override
  Future<void> seek(Duration at) async => seeks.add(at);

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> dispose() async => disposes++;
}

/// Asset bundle that can pretend the four narration files are present or not.
class FakeNarrationBundle extends CachingAssetBundle {
  FakeNarrationBundle({this.available = true});

  final bool available;

  @override
  Future<ByteData> load(String key) async {
    if (!available) throw FlutterError('Missing asset: $key');
    return ByteData(4);
  }
}
