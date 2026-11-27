// Focused regressions for Live Call caption assembly and the user line that
// carries it. Gemini sends cumulative interim snapshots and finalized segment
// deltas on the same socket; a manual activity window can close and reopen
// inside one request. Every result here is MOCKED: a fake provider session,
// microphone and audio sink with an injected clock. No audio or transcript
// content is logged by the app.
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_caption.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

void main() {
  group('caption assembler', () {
    test('interim snapshots replace instead of appending', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addInterim('I want');
      c.addInterim('I want to pray');
      c.addInterim('I want to pray about');
      expect(c.text, 'I want to pray about');
      expect(c.count(CaptionChunkKind.snapshot), 3);
    });

    test('a final supersedes the interim words without duplicating them', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addInterim('I want to pray');
      c.addFinal('I want to pray about my job.', finished: true);
      expect(c.text, 'I want to pray about my job.');
      expect(c.count(CaptionChunkKind.snapshot), 2);
    });

    test('final deltas from two activity windows join once', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('I want to pray');
      // A new activity window starts a new word; the provider may omit the
      // leading space on its first delta.
      c.addFinal('about my job.', separated: true, finished: true);
      expect(c.text, 'I want to pray about my job.');
      expect(c.count(CaptionChunkKind.delta), 2);
    });

    test('mid-word deltas join without a space and split words at spaces', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('He');
      c.addFinal('llo');
      c.addFinal(', can');
      c.addFinal(' you');
      c.addFinal(' hear me?', finished: true);
      expect(c.text, 'Hello, can you hear me?');
      expect(c.count(CaptionChunkKind.delta), 5);
    });

    test('a trailing space on the previous delta still separates words', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Hello ');
      c.addFinal('there.', finished: true);
      expect(c.text, 'Hello there.');
    });

    test('a repeated final is not shown twice', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Stop.');
      c.addFinal('Stop.');
      c.addFinal('Stop', finished: true);
      expect(c.text, 'Stop.');
      expect(c.count(CaptionChunkKind.repeat), 2);
    });

    test('an overlap at the seam is folded in', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Please bring peace');
      c.addFinal('peace to my family.', finished: true);
      expect(c.text, 'Please bring peace to my family.');
    });

    test('a final correction replaces the revised tail', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('I want to pray about my job');
      c.addFinal('I want to pray about my work', finished: true);
      expect(c.text, 'I want to pray about my work');
      expect(c.count(CaptionChunkKind.correction), 1);
    });

    test('only genuine deltas append after a correction', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Help me with');
      c.addFinal('Help me with my anxiety.');
      c.addFinal('and my sleep.', finished: true);
      expect(c.text, 'Help me with my anxiety. and my sleep.');
    });

    test('spacing and punctuation stay readable', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Hello');
      c.addFinal(', world.');
      c.addFinal('How are you?', finished: true);
      expect(c.text, 'Hello, world. How are you?');
    });

    test('scripts without spaces are not broken by separators', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('你好');
      c.addFinal('世界。');
      expect(c.text, '你好世界。');
    });

    test('a Japanese continuation joins without a space', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addInterim('今日は');
      c.addFinal('今日は祈りたいです。', finished: true);
      expect(c.text, '今日は祈りたいです。');
    });

    test('a late correction of the interrupted question is stale', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Tell me about Ruth');
      c.markInterrupted();
      c.beginUtterance(staleSource: 'Tell me about Ruth');
      expect(c.addFinal('Tell me about Ruth.'), CaptionChunkKind.stale);
      expect(c.text, '');
      c.addFinal('What about Moses?', finished: true);
      expect(c.text, 'What about Moses?');
    });

    test('a genuinely new question with a different opening is accepted', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance(staleSource: 'What does the Bible say about anxiety');
      c.addFinal('What does the Bible say about money?', finished: true);
      // The opening words are shared, but the whole text is not a prefix of
      // the old question, so it is a new question, not a stale correction.
      expect(c.text, 'What does the Bible say about money?');
    });

    test('markDisconnected rejects words until the next utterance', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Tell me about Ruth');
      c.markDisconnected();
      expect(c.addFinal('Tell me about Ruth.'), CaptionChunkKind.stale);
      c.beginUtterance();
      c.addFinal('What about Moses?', finished: true);
      expect(c.text, 'What about Moses?');
    });

    test('genuine new request sharing an opening phrase is NOT rejected as stale', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('What does the Bible say about anxiety?', finished: true);
      c.beginUtterance(staleSource: c.text);

      // Same opening delta as the previous utterance; must NOT be marked stale!
      expect(c.addFinal('What does the'), CaptionChunkKind.delta);
      expect(
        c.addFinal(' Bible say about money?', finished: true),
        CaptionChunkKind.delta,
      );
      expect(c.text, 'What does the Bible say about money?');
      expect(c.count(CaptionChunkKind.stale), 0);
    });

    test('whitespace-only delta preserves word separation for the next chunk', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Lord');
      c.addFinal(' ');
      c.addFinal('help me.', finished: true);
      expect(c.text, 'Lord help me.');
    });

    test('space-separated repeated single words are preserved', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('Lord');
      c.addFinal(' Lord', finished: true);
      expect(c.text, 'Lord Lord');
    });

    test('CJK / non-spaced languages concatenate deltas cleanly', () {
      final c = LiveCallCaptionAssembler();
      c.beginUtterance();
      c.addFinal('平安');
      c.addFinal('與你同在', finished: true);
      expect(c.text, '平安與你同在');
    });
  });

  group('controller caption', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallMicrophone microphone;
    late FakeLiveCallAudioSink audio;
    var now = 0;

    LiveCallController build({bool manual = true}) {
      now = 0;
      transport = FakeLiveCallTransport()..manualActivity = manual;
      microphone = FakeLiveCallMicrophone()..echoCancellation = true;
      audio = FakeLiveCallAudioSink();
      return LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
        clockMs: () => now,
      );
    }

    Uint8List frame(int amplitude) {
      final out = Uint8List(2048);
      for (var i = 0; i < 1024; i++) {
        out[i * 2] = amplitude & 0xFF;
        out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
      }
      return out;
    }

    Future<void> speak(int from, int to, {int level = 900}) async {
      for (var t = from; t < to; t += 64) {
        now = t;
        microphone.emit(frame(level));
        await pumpEventQueue();
      }
    }

    Future<void> silence(int from, int to) async {
      for (var t = from; t <= to; t += 64) {
        now = t;
        microphone.emit(frame(0));
        await pumpEventQueue();
      }
    }

    Future<void> said(
      String text, {
      bool finished = false,
      bool interim = false,
    }) async {
      transport.emit(
        LiveCallUserSpeech(text, finished: finished, interim: interim),
      );
      await pumpEventQueue();
    }

    Future<void> reply(int marker, int turnId) async {
      transport.emit(
        LiveCallAudio(Uint8List.fromList([marker, 0]), turnId: turnId),
      );
      await pumpEventQueue();
    }

    List<String> userLines(LiveCallController c) => c.lines
        .where((line) => line.fromUser && !line.typed)
        .map((line) => line.text)
        .toList();

    test('a growing interim caption is one line and one row', () async {
      final c = build();
      await c.start();
      await said('Hello', interim: true);
      await said('Hello, can you', interim: true);
      await said('Hello, can you pray for me?', finished: true);
      expect(userLines(c), ['Hello, can you pray for me?']);
      expect(c.lines.where((l) => l.fromUser), hasLength(1));
      c.dispose();
    });

    test('natural-pause reopen keeps one row and one request', () async {
      final c = build();
      await c.start();
      await speak(0, 900);
      await said('I want to pray');
      await silence(900, 1660);
      await speak(1700, 2200);
      await said('about my job.', finished: true);
      expect(userLines(c), ['I want to pray about my job.']);
      expect(c.lines.where((l) => l.fromUser), hasLength(1));
      c.dispose();
    });

    test('a late transcript after the reply starts joins the correct line and is visible while speaking', () async {
      final c = build();
      await c.start();
      await reply(1, 0);
      await said('Tell me about Ruth', finished: true);
      final users = c.lines.where((l) => l.fromUser).toList();
      expect(users, hasLength(1));
      expect(users.single.text, 'Tell me about Ruth');
      expect(
        c.lines.first.fromUser,
        isTrue,
        reason: 'the person spoke before the reply',
      );
      // The words landed while the companion is audible; they must still be
      // offered as a live caption instead of waiting for the reply to end.
      expect(c.liveCaption, 'Tell me about Ruth');
      c.dispose();
    });

    test(
      'a late final correction updates the earlier line, not a second',
      () async {
        final c = build();
        await c.start();
        await said('Tell me about Ruth', finished: true);
        await reply(1, 0);
        transport.emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        expect(userLines(c), ['Tell me about Ruth']);
        await said('Tell me about Ruth and Naomi', finished: true);
        expect(userLines(c), ['Tell me about Ruth and Naomi']);
        expect(c.lines.where((l) => l.fromUser), hasLength(1));
        c.dispose();
      },
    );

    test(
      'stale words of an interrupted question do not join the new caption',
      () async {
        final c = build();
        await c.start();
        await said('Tell me about Ruth', finished: true);
        await reply(1, 0);
        await speak(0, 900);
        expect(c.interruptions, 1);
        await said('Tell me about Ruth.');
        expect(userLines(c), isNot(contains('Tell me about Ruth.')));
        await said('What about Moses?', finished: true);
        expect(userLines(c), contains('What about Moses?'));
        expect(userLines(c), isNot(contains('Tell me about Ruth.')));
        c.dispose();
      },
    );

    test('a genuine new utterance after a reply starts a second row', () async {
      final c = build();
      await c.start();
      await speak(0, 900);
      await said('Tell me about Ruth', finished: true);
      await silence(900, 1660);
      await reply(1, 0);
      transport.emit(const LiveCallTurnComplete(turnId: 0));
      await pumpEventQueue();
      await silence(1700, 4800);
      await speak(5000, 5900);
      await said('What about Moses?', finished: true);
      expect(userLines(c), ['Tell me about Ruth', 'What about Moses?']);
      c.dispose();
    });

    test(
      'waitingForFirstWords stays true after local EOS until valid words replace Hearing you',
      () async {
        final c = build();
        await c.start();
        await speak(0, 400);
        expect(c.isLocalSpeech, isTrue);
        expect(c.waitingForFirstWords, isTrue);

        // Local speech ends (silence > 700ms) while still waiting on provider transcript.
        await silence(400, 1200);
        expect(c.isLocalSpeech, isFalse);
        expect(c.waitingForFirstWords, isTrue);

        // First genuine transcript clears waitingForFirstWords and enters caption row.
        await said('Peace be');
        expect(c.waitingForFirstWords, isFalse);
        expect(c.liveCaption, 'Peace be');
        c.dispose();
      },
    );

    test(
      'new interrupted request sharing opening phrase with previous question keeps all opening deltas',
      () async {
        final c = build();
        await c.start();
        await speak(0, 400);
        await silence(400, 1200);
        await said('What does the Bible say about anxiety?', finished: true);
        await reply(1, 0);
        await speak(2000, 2400);
        expect(c.interruptions, 1);

        // First stale late echo is rejected, then a genuine new request sharing
        // "What does the" arrives in deltas and must all be preserved.
        await said('What does the Bible say about anxiety.');
        await said('What does the');
        await said(' Bible say about money?', finished: true);
        expect(userLines(c), [
          'What does the Bible say about anxiety?',
          'What does the Bible say about money?',
        ]);
        c.dispose();
      },
    );
  });
}
