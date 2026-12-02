// Records the Profile voice previews from the real Gemini Live voices.
//
// For the lead, run on a machine with a Gemini API key (never commit it):
//
//   GEMINI_API_KEY=... ./.tooling/flutter/bin/dart run \
//     tool/generate_voice_previews.dart --out /tmp/voice-previews
//   # listen, then copy the six .wav files into tool/voice_previews_master/
//   # and encode them into assets/voices/*.m4a as assets/voices/README.md describes
//
// One Live session per voice, the same model the app's calls use
// (LIVE_CALL_MODEL default) and the same prebuilt voice id the Worker
// applies. The model is asked to say one fixed line; the recording is kept
// only if Gemini's own output transcription matches that line word for word,
// so a paraphrase is never shipped as a "preview". Output: WAV PCM16, 24 kHz
// mono (Gemini Live's native output, unchanged apart from trimming silence
// and peak normalization to about -3 dBFS). Nothing else is synthesized.
// Prints names, durations and sizes only; no key, token or URL.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const line = 'Peace be with you. I\'m here whenever you\'d like to talk.';
const voices = [
  'Sulafat',
  'Achernar',
  'Vindemiatrix',
  'Callirrhoe',
  'Aoede',
  'Charon',
];
const defaultModel = 'gemini-2.5-flash-native-audio-preview-12-2025';
const endpoint =
    'wss://generativelanguage.googleapis.com/ws/'
    'google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent';

Future<void> main(List<String> args) async {
  final key = Platform.environment['GEMINI_API_KEY'];
  if (key == null || key.isEmpty) {
    stderr.writeln('Set GEMINI_API_KEY in the environment.');
    exit(64);
  }
  String arg(String name, String fallback) {
    final at = args.indexOf(name);
    return at >= 0 && at + 1 < args.length ? args[at + 1] : fallback;
  }

  final out = Directory(arg('--out', 'build/voice-previews'))
    ..createSync(recursive: true);
  final model = arg('--model', defaultModel);
  final only = arg('--voice', '');
  var failures = 0;
  for (final voice in voices) {
    if (only.isNotEmpty && only != voice) continue;
    Uint8List? wav;
    for (var attempt = 1; attempt <= 3 && wav == null; attempt++) {
      try {
        wav = await _record(key, model, voice);
        if (wav == null) stdout.writeln('$voice: attempt $attempt mismatch');
      } catch (error) {
        stdout.writeln(
          '$voice: attempt $attempt failed (${error.runtimeType})',
        );
      }
    }
    if (wav == null) {
      failures++;
      continue;
    }
    final file = File('${out.path}/$voice.wav')..writeAsBytesSync(wav);
    final seconds = (wav.length - 44) / 48000;
    stdout.writeln(
      '$voice: ${seconds.toStringAsFixed(2)} s '
      '${wav.length} bytes -> ${file.path}',
    );
  }
  exit(failures == 0 ? 0 : 1);
}

/// One session: setup, one text turn, collect audio and its transcript.
/// Returns null when the transcript is not exactly the line.
Future<Uint8List?> _record(String key, String model, String voice) async {
  final socket = await WebSocket.connect(
    '$endpoint?key=${Uri.encodeQueryComponent(key)}',
  ).timeout(const Duration(seconds: 15));
  final pcm = BytesBuilder(copy: false);
  final transcript = StringBuffer();
  final done = Completer<void>();
  final ready = Completer<void>();
  final sub = socket.listen(
    (raw) {
      final text = raw is String ? raw : utf8.decode(raw as List<int>);
      final message = jsonDecode(text) as Map<String, dynamic>;
      if (message.containsKey('setupComplete') && !ready.isCompleted) {
        ready.complete();
      }
      final content = message['serverContent'] as Map<String, dynamic>?;
      if (content == null) return;
      final turn = content['modelTurn'] as Map<String, dynamic>?;
      for (final part in (turn?['parts'] as List?) ?? const []) {
        final data = (part as Map)['inlineData']?['data'];
        if (data is String) pcm.add(base64Decode(data));
      }
      final said = content['outputTranscription']?['text'];
      if (said is String) transcript.write(said);
      if (content['turnComplete'] == true && !done.isCompleted) {
        done.complete();
      }
    },
    onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    },
    onDone: () {
      if (!done.isCompleted) done.completeError(StateError('closed'));
    },
  );
  try {
    socket.add(
      jsonEncode({
        'setup': {
          'model': 'models/$model',
          'generationConfig': {
            'responseModalities': ['AUDIO'],
            'speechConfig': {
              'voiceConfig': {
                'prebuiltVoiceConfig': {'voiceName': voice},
              },
            },
          },
          'systemInstruction': {
            'parts': [
              {
                'text':
                    'You read text aloud. Say exactly the sentence you are '
                    'given, warmly and calmly, with nothing before or after.',
              },
            ],
          },
          'outputAudioTranscription': <String, dynamic>{},
        },
      }),
    );
    await ready.future.timeout(const Duration(seconds: 15));
    socket.add(
      jsonEncode({
        'clientContent': {
          'turns': [
            {
              'role': 'user',
              'parts': [
                {'text': 'Say exactly: "$line"'},
              ],
            },
          ],
          'turnComplete': true,
        },
      }),
    );
    await done.future.timeout(const Duration(seconds: 30));
  } finally {
    await sub.cancel();
    await socket.close();
  }
  if (_words(transcript.toString()) != _words(line)) return null;
  final samples = _trimAndNormalize(pcm.takeBytes());
  if (samples.length < 24000 * 2 || samples.length > 24000 * 7) return null;
  return _wav(samples);
}

String _words(String text) => text
    .toLowerCase()
    .replaceAll(RegExp('[’\']'), '')
    .split(RegExp(r'[^a-z]+'))
    .where((w) => w.isNotEmpty)
    .join(' ');

Int16List _trimAndNormalize(Uint8List bytes) {
  final input = Int16List.view(
    bytes.buffer,
    bytes.offsetInBytes,
    bytes.lengthInBytes ~/ 2,
  );
  const threshold = 300;
  var start = 0;
  var end = input.length;
  while (start < end && input[start].abs() < threshold) {
    start++;
  }
  while (end > start && input[end - 1].abs() < threshold) {
    end--;
  }
  const pad = 2400; // 100 ms at 24 kHz
  start = math.max(0, start - pad);
  end = math.min(input.length, end + pad);
  var peak = 1;
  for (var i = start; i < end; i++) {
    peak = math.max(peak, input[i].abs());
  }
  final gain = (32767 * 0.708) / peak; // about -3 dBFS
  final out = Int16List(end - start);
  for (var i = start; i < end; i++) {
    out[i - start] = (input[i] * gain).round().clamp(-32768, 32767);
  }
  return out;
}

Uint8List _wav(Int16List samples) {
  final data = samples.buffer.asUint8List(
    samples.offsetInBytes,
    samples.lengthInBytes,
  );
  final header = ByteData(44)
    ..setUint32(0, 0x52494646) // RIFF
    ..setUint32(4, 36 + data.length, Endian.little)
    ..setUint32(8, 0x57415645) // WAVE
    ..setUint32(12, 0x666d7420) // fmt
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little) // PCM
    ..setUint16(22, 1, Endian.little) // mono
    ..setUint32(24, 24000, Endian.little)
    ..setUint32(28, 48000, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461) // data
    ..setUint32(40, data.length, Endian.little);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(data))
      .takeBytes();
}
