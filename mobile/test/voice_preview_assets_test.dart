import 'dart:io';

import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice_preview.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every Live Talk voice ships a compressed AAC preview', () async {
    for (final voice in liveCallVoices) {
      final path = voicePreviewAsset(voice.id);
      expect(path, 'assets/voices/${voice.id}.m4a');
      final data = await rootBundle.load(path);
      expect(
        data.lengthInBytes,
        inInclusiveRange(8 * 1024, 60 * 1024),
        reason: path,
      );
      final box = data.buffer.asUint8List(data.offsetInBytes + 4, 4);
      expect(String.fromCharCodes(box), 'ftyp', reason: '$path is MP4/M4A');
    }
  });

  test('the asset source reports every preview as available', () async {
    final source = AssetVoicePreviewSource();
    for (final voice in liveCallVoices) {
      expect(await source.has(voice.id), isTrue, reason: voice.id);
    }
  });

  test('no uncompressed WAV previews are bundled', () {
    final wavs = Directory('assets/voices')
        .listSync()
        .where((entry) => entry.path.toLowerCase().endsWith('.wav'));
    expect(wavs, isEmpty);
  });
}
