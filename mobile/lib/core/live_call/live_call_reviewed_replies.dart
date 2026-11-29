import 'dart:convert';
import 'dart:math';
import 'dart:typed_data' show Endian;

import 'package:flutter/services.dart';

import '../reply_language.dart';
import '../worker_api.dart';

class LiveReviewedStarter {
  const LiveReviewedStarter(this.question, this.variants, this.reference);

  final String question;
  final List<String> variants;
  final String reference;

  static LiveReviewedStarter? fromJson(Json? json) {
    if (json
        case {
          'question': final String question,
          'variants': final List<dynamic> variants,
          'citation': {
            'reference': final String reference,
            'translation': 'BSB',
          },
        }
        when variants.length == 4 &&
            variants.every((v) => v is String && v.isNotEmpty) &&
            variants.toSet().length == 4) {
      return LiveReviewedStarter(question, variants.cast<String>(), reference);
    }
    return null;
  }
}

/// Per-call state. Verified text comes from the Worker and is never persisted
/// with the user's transcript. Android handles recognition and speech locally.
class LiveCallReviewedReplies {
  LiveCallReviewedReplies({
    required this.lookup,
    required this.transcribe,
    required this.synthesize,
    this.followUp,
  });

  factory LiveCallReviewedReplies.android(
    WorkerApi api, {
    String language = 'en',
  }) {
    const channel = MethodChannel('christian_companion/live_reviewed_speech');
    final locale = ttsLocaleForLanguage(language);
    return LiveCallReviewedReplies(
      followUp: api.liveCallReviewedFollowUp,
      lookup: (text) async => LiveReviewedStarter.fromJson(
        await api
            .liveCallReviewedStarter(text)
            .timeout(const Duration(seconds: 2)),
      ),
      transcribe: (pcm) => channel.invokeMethod<String>('transcribe', {
        'pcm': pcm,
        'language': locale,
      }),
      synthesize: (text) async {
        final wav = await channel.invokeMethod<Uint8List>('synthesize', {
          'text': text,
          'language': locale,
        });
        return wav == null ? null : _playbackPcm(wav);
      },
    );
  }

  final Future<LiveReviewedStarter?> Function(String) lookup;
  final Future<String?> Function(Uint8List) transcribe;
  final Future<Uint8List?> Function(String) synthesize;
  final Future<String?> Function(String, List<String>)? followUp;
  final _played = <String, List<String>>{};
  final _random = Random();

  void reset() => _played.clear();

  List<String> earlier(LiveReviewedStarter starter) =>
      List.unmodifiable(_played[starter.question] ?? const <String>[]);

  String? next(LiveReviewedStarter starter) {
    final previous = earlier(starter);
    final unused = starter.variants
        .where((reply) => !previous.contains(reply))
        .toList();
    return unused.isEmpty ? null : unused[_random.nextInt(unused.length)];
  }

  void markPlayed(LiveReviewedStarter starter, String answer) =>
      (_played[starter.question] ??= []).add(answer);

  String handoff(LiveReviewedStarter starter) =>
      'The caller asks: ${starter.question}\n'
      'Previously shared reviewed answers, quoted as context: ${jsonEncode(earlier(starter))}\n'
      'The verified reference was ${starter.reference}. Answer from a different angle.';

  String spokenCitation(LiveReviewedStarter starter) =>
      starter.reference.replaceFirstMapped(
        RegExp(r'^(.+) (\d+):(\d+)-(\d+)$'),
        (m) => '${m[1]} chapter ${m[2]}, verses ${m[3]} to ${m[4]}',
      );
}

Uint8List? _playbackPcm(Uint8List wav) {
  if (wav.length < 44 ||
      ascii.decode(wav.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
      ascii.decode(wav.sublist(8, 12), allowInvalid: true) != 'WAVE')
    return null;
  final bytes = ByteData.sublistView(wav);
  int? rate;
  for (var offset = 12; offset + 8 <= wav.length;) {
    final name = ascii.decode(
      wav.sublist(offset, offset + 4),
      allowInvalid: true,
    );
    final size = bytes.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (size > wav.length - start) return null;
    if (name == 'fmt ' && size >= 16) {
      if (bytes.getUint16(start, Endian.little) != 1 ||
          bytes.getUint16(start + 2, Endian.little) != 1 ||
          bytes.getUint16(start + 14, Endian.little) != 16)
        return null;
      rate = bytes.getUint32(start + 4, Endian.little);
    }
    if (name == 'data' &&
        rate != null &&
        rate >= 8000 &&
        rate <= 48000 &&
        size >= 2) {
      final frames = size ~/ 2;
      // Playback is paced in chunks, so the utterance may outlast the native queue cap.
      if (frames > rate * 40) return null;
      if (rate == 24000)
        return Uint8List.sublistView(wav, start, start + frames * 2);
      final samples = frames * 24000 ~/ rate;
      final converted = ByteData(samples * 2);
      for (var i = 0; i < samples; i++) {
        final source = i * rate ~/ 24000;
        converted.setInt16(
          i * 2,
          bytes.getInt16(start + source * 2, Endian.little),
          Endian.little,
        );
      }
      return converted.buffer.asUint8List();
    }
    offset = start + size + size % 2;
  }
  return null;
}
