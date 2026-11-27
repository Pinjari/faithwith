// Chat read-aloud and the shared audio focus. MOCKED: a fake speech engine;
// no device text-to-speech runs.
import 'dart:async';

import 'package:christian_companion_app/core/audio_focus.dart';
import 'package:christian_companion_app/core/read_aloud.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSpeechEngine implements SpeechEngine {
  bool works = true;
  final List<String> spoken = [];
  int stops = 0;
  void Function()? _finished;

  @override
  set onFinished(void Function()? callback) => _finished = callback;

  void finish() => _finished?.call();

  @override
  Future<bool> speak(String text) async {
    if (!works) return false;
    spoken.add(text);
    return true;
  }

  @override
  Future<void> stop() async => stops++;
}

void main() {
  late FakeSpeechEngine engine;
  late AudioFocusCoordinator focus;
  late ReadAloudController reader;

  setUp(() {
    engine = FakeSpeechEngine();
    focus = AudioFocusCoordinator();
    reader = ReadAloudController(engine: engine, focus: focus);
  });

  test('play, stop, and natural completion', () async {
    await reader.toggle('a', 'Peace be with you.');
    expect(reader.isPlaying('a'), isTrue);
    expect(engine.spoken, ['Peace be with you.']);
    expect(focus.owner, 'read-aloud');
    await reader.toggle('a', 'Peace be with you.');
    expect(reader.playingId, isNull);
    expect(engine.stops, 1);
    await reader.toggle('a', 'Again.');
    engine.finish();
    expect(reader.playingId, isNull);
    expect(focus.owner, isNull);
  });

  test('starting another reply stops the first; only one plays', () async {
    await reader.toggle('a', 'First.');
    await reader.toggle('b', 'Second.');
    expect(engine.stops, 1);
    expect(reader.isPlaying('a'), isFalse);
    expect(reader.isPlaying('b'), isTrue);
  });

  test('a voice preview or Live Call claiming focus stops reading', () async {
    await reader.toggle('a', 'First.');
    var previewStopped = 0;
    await focus.claim('voice-note', () async => previewStopped++);
    expect(reader.playingId, isNull);
    expect(engine.stops, 1);
    // And reading again stops the preview.
    await reader.toggle('a', 'First.');
    expect(previewStopped, 1);
    await focus.claim('live-call', () async {});
    expect(reader.playingId, isNull);
  });

  test('unavailable speech is reported, not silently ignored', () async {
    engine.works = false;
    await reader.toggle('a', 'Hello.');
    expect(reader.unavailable, isTrue);
    expect(reader.playingId, isNull);
    expect(focus.owner, isNull);
  });

  test('markdown symbols are not read out', () {
    expect(
      speakableText('**Grace** and _peace_\n- one\n- two'),
      'Grace and peace one two',
    );
  });

  test('a stale release never drops a newer owner', () async {
    final first = await focus.claim('voice-note', () async {});
    await focus.claim('read-aloud', () async {});
    focus.release(first);
    expect(focus.owner, 'read-aloud');
    unawaited(focus.stopAll());
    expect(focus.owner, isNull);
  });
}
