// Explicit speech start/end (manual activity). MOCKED: fake transport,
// microphone and sink with an injected clock for the controller, and a
// loopback WebSocket / HTTP server for the wire format. No Gemini, no device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

void main() {
  late FakeLiveCallTransport transport;
  late FakeLiveCallMicrophone microphone;
  late FakeLiveCallAudioSink audio;
  var now = 0;

  LiveCallController build({bool manual = true}) {
    now = 0;
    transport = FakeLiveCallTransport()..manualActivity = manual;
    microphone = FakeLiveCallMicrophone()..echoCancellation = true;
    audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
    return LiveCallController(
      transportFactory: () => transport,
      microphone: microphone,
      audio: audio,
      connectTimeout: const Duration(seconds: 1),
      clockMs: () => now,
    );
  }

  /// Frames carry their capture time in the first two bytes when silent, so
  /// the wire order of real audio can be checked.
  Uint8List frame(int amplitude) {
    final out = Uint8List(2048);
    for (var i = 0; i < 1024; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  final emitted = <Uint8List>[];

  Future<void> speak(int from, int to, {int level = 900}) async {
    for (var t = from; t < to; t += 64) {
      now = t;
      final f = frame(level);
      emitted.add(f);
      microphone.emit(f);
      await pumpEventQueue();
    }
  }

  Future<void> silence(int from, int to, {int level = 0}) async {
    for (var t = from; t <= to; t += 64) {
      now = t;
      microphone.emit(frame(level));
      await pumpEventQueue();
    }
  }

  Future<void> reply(int marker, int turnId) async {
    transport.emit(
      LiveCallAudio(Uint8List.fromList([marker, 0]), turnId: turnId),
    );
    await pumpEventQueue();
  }

  List<int> played() => audio.played.map((c) => c.first).toList();

  setUp(emitted.clear);

  group('manual mode wire order', () {
    test('start, then the pre-roll with the first words, then streamed '
        'speech, then exactly one end after the debounce', () async {
      final controller = build();
      await controller.start();
      expect(controller.manualActivity, isTrue);

      await silence(0, 900);
      expect(transport.wire, isEmpty, reason: 'no audio outside a turn');

      emitted.clear();
      await speak(1000, 2000);
      expect(transport.wire.first, 'start');
      // Every speech frame, including the ones captured before speech was
      // confirmed, reached the provider after the start.
      final speechSent = transport.sent
          .where((f) => f.length == 2048 && f[0] != 0)
          .length;
      expect(speechSent, emitted.length);
      expect(transport.wire.where((w) => w == 'start'), hasLength(1));
      expect(transport.wire.contains('end'), isFalse);

      await silence(2000, 2900);
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      expect(transport.wire.last, 'end', reason: 'nothing after the end');
      final sentAtEnd = transport.sent.length;

      await silence(2900, 3600);
      expect(transport.sent.length, sentAtEnd);
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      expect(controller.debugTiming['activity_start_ms'], greaterThan(0));
      expect(controller.debugTiming['activity_end_ms'], greaterThan(900));
    });

    test('a natural mid-sentence pause stays one turn', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2200); // 400 ms pause, under the 700 ms debounce
      await speak(2264, 3000);
      await silence(3000, 3900);
      expect(transport.wire.where((w) => w == 'start'), hasLength(1));
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      expect(controller.debugActivityOpen, isFalse);
    });

    test(
      'speaker bleed during playback opens no turn and sends no audio',
      () async {
        final controller = build();
        await controller.start();
        await reply(1, 0);
        audio.audible();
        await silence(1000, 3000, level: 250);
        expect(transport.wire, isEmpty);
        expect(audio.clears, 0);
      },
    );

    test(
      'cached reply blocks speaker feedback until the audio drains',
      () async {
        final controller = build();
        addTearDown(controller.dispose);
        await controller.start();
        transport.emit(
          const LiveCallModelSpeech(
            'Paul encourages prayer with thanksgiving.',
            verifiedCitation: 'Philippians 4:6-7 (BSB)',
            turnId: 0,
          ),
        );
        await reply(1, 0);
        audio.audible();
        await speak(1000, 2700, level: 4500);
        expect(transport.wire, isEmpty);
        transport.emit(const LiveCallTurnComplete(turnId: 0));
        await pumpEventQueue();
        audio.drain(controller.debugPlaybackTurnId);
        await silence(2700, 2892, level: 4500);
        expect(transport.wire, isEmpty);
        await speak(3000, 3950);
        expect(transport.wire.where((event) => event == 'start'), hasLength(1));
      },
    );
  });

  group('automatic mode', () {
    test('no speech signals; audio streams continuously', () async {
      final controller = build(manual: false);
      await controller.start();
      expect(controller.manualActivity, isFalse);
      await silence(0, 500);
      await speak(600, 1400);
      await silence(1400, 2300);
      expect(transport.wire.contains('start'), isFalse);
      expect(transport.wire.contains('end'), isFalse);
      expect(transport.wire.every((w) => w == 'audio'), isTrue);
      expect(transport.sent.length, greaterThan(20));
    });
  });

  group('interruption in manual mode', () {
    test('early: start goes out before the old audio is cleared, late '
        'cancelled audio is dropped and one replacement plays', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2600);
      now = 3000;
      await reply(1, 0);
      now = 3100;
      audio.audible();
      final before = transport.wire.length;
      await speak(3120, 3700);
      expect(transport.wire[before], 'start');
      expect(audio.clears, 1);
      expect(
        controller.debugTiming['activity_start_target_turn'],
        0,
        reason: 'the window targets the turn that was playing',
      );
      // Gemini acknowledges by interrupting its old turn.
      now = 3800;
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await pumpEventQueue();
      expect(controller.debugCallSummary['acks_matched'], 1);
      // A repeated acknowledgement is counted on its own; it is not a send.
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await pumpEventQueue();
      expect(controller.debugCallSummary['acks_duplicate'], 1);
      expect(transport.wire.where((w) => w == 'start'), hasLength(2));
      await reply(9, 0);
      expect(played(), isEmpty);
      await silence(3800, 4600);
      now = 5000;
      await reply(2, 1);
      await reply(2, 1);
      expect(played(), [2, 2]);
      expect(
        controller.debugTiming['interrupt_ack_ms'],
        greaterThanOrEqualTo(0),
      );
      expect(transport.wire.where((w) => w == 'start'), hasLength(2));
      expect(transport.wire.where((w) => w == 'end'), hasLength(2));
    });

    test('midway through a long reply, including a silent (not yet audible) '
        'reply', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      // Queued but never audible: still cut on confirmed speech.
      await silence(500, 900, level: 40);
      await speak(1000, 1600);
      expect(audio.clears, 1);
      expect(controller.speaking, isFalse);
      expect(transport.wire.first, 'start');
      expect(controller.debugTiming['activity_start_target_turn'], 0);
      expect(transport.wire.where((w) => w == 'start'), hasLength(1));
    });
  });

  group('reopen after activityEnd', () {
    test('a brief blip after the end sends no activityStart and cancels no '
        'pending replacement', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2600);
      expect(transport.wire.where((w) => w == 'start'), hasLength(1));
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      final sentAtEnd = transport.sent.length;

      // 300 ms of voice: enough for the normal 160 ms speech hold, far less
      // than a deliberate repeated request after the window already closed.
      await speak(2600, 2960);
      await silence(2960, 3800);

      expect(
        transport.wire.where((w) => w == 'start'),
        hasLength(1),
        reason: 'a closed window must not reopen on a blip',
      );
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      expect(transport.wire.contains('cancel'), isFalse);
      expect(
        transport.sent.length,
        sentAtEnd,
        reason: 'blip audio is never sent outside the closed window',
      );
      expect(controller.debugTiming['reopened_windows'], 0);
      expect(controller.debugCallSummary['reopen_suppressed'], 1);

      // The answer that was already being prepared still arrives and is the
      // only replacement: no interruption acknowledgement, no cleared audio.
      now = 3900;
      await reply(7, 0);
      audio.audible();
      expect(played(), [7]);
      expect(audio.clears, 0);
      expect(controller.debugCallSummary['acks_matched'], 0);
      await controller.end();
      controller.dispose();
    });

    test(
      'real speech after a natural pause stays in the same window',
      () async {
        final controller = build();
        await controller.start();
        await speak(1000, 1800);
        await silence(1800, 2200); // 400 ms, under the 700 ms end debounce
        await speak(2264, 3000);
        await silence(3000, 3900);
        expect(transport.wire.where((w) => w == 'start'), hasLength(1));
        expect(transport.wire.where((w) => w == 'end'), hasLength(1));
        expect(controller.debugTiming['reopened_windows'], 0);
        expect(controller.debugCallSummary['reopen_suppressed'], 0);
        await controller.end();
        controller.dispose();
      },
    );

    test('a genuine new request while the replacement is pending opens one '
        'window, targets its turn and gets exactly one answer', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1800);
      await silence(1800, 2600);
      expect(transport.wire.where((w) => w == 'start'), hasLength(1));

      // Deliberate 850 ms follow-up while turn 0 is still being prepared.
      await speak(2650, 3500);
      await silence(3500, 4300);
      expect(transport.wire.where((w) => w == 'start'), hasLength(2));
      expect(transport.wire.where((w) => w == 'end'), hasLength(2));
      expect(controller.debugTiming['activity_start_target_turn'], 0);
      expect(controller.debugTiming['reopened_windows'], 1);

      // Gemini cancels the pending turn; its late audio and words are bound to
      // turn 0 and must not play or join the new caption.
      now = 4400;
      transport.emit(const LiveCallInterrupted(turnId: 0));
      await pumpEventQueue();
      expect(controller.debugCallSummary['acks_matched'], 1);
      await reply(9, 0);
      transport.emit(const LiveCallModelSpeech('Old answer', turnId: 0));
      await pumpEventQueue();
      expect(played(), isEmpty);
      expect(controller.debugCallSummary['stale_words_dropped'], 1);

      now = 4700;
      await reply(2, 1);
      await reply(2, 1);
      transport.emit(const LiveCallModelSpeech('New answer', turnId: 1));
      await pumpEventQueue();
      expect(played(), [2, 2], reason: 'one replacement, not two');
      expect(
        [
          for (final l in controller.lines)
            if (!l.fromUser) l.text.trim(),
        ],
        ['New answer'],
      );
      expect(transport.wire.where((w) => w == 'start'), hasLength(2));
      await controller.end();
      controller.dispose();
    });
  });

  group('resets and typed input', () {
    test('mute closes the open turn once; typing while muted works and is '
        'never inside a voice turn', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1600);
      expect(controller.debugActivityOpen, isTrue);
      await controller.setMuted(true);
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
      expect(await controller.sendTypedMessage('Typed while muted'), isTrue);
      expect(transport.wire.last, 'text');
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
    });

    test(
      'typing while speaking closes the voice turn before the text',
      () async {
        final controller = build();
        await controller.start();
        await speak(1000, 1600);
        await controller.sendTypedMessage('Actually, this');
        final end = transport.wire.lastIndexOf('end');
        expect(end, greaterThan(0));
        expect(transport.wire.indexOf('text'), greaterThan(end));
      },
    );

    test('a route change closes the turn and starts detection fresh', () async {
      final controller = build();
      await controller.start();
      await speak(1000, 1600);
      audio.route('bluetooth');
      await pumpEventQueue();
      expect(transport.wire.last, 'end');
      expect(controller.debugActivityOpen, isFalse);
      await speak(2000, 2600);
      expect(transport.wire.where((w) => w == 'start'), hasLength(2));
    });

    test(
      'reconnect renegotiates: an automatic session sends no signals',
      () async {
        final controller = build();
        await controller.start();
        await speak(1000, 1600);
        final first = transport;
        transport = FakeLiveCallTransport();
        final second = transport;
        final c2 = LiveCallController(
          transportFactory: () => second,
          microphone: microphone,
          audio: audio,
          clockMs: () => now,
        );
        await controller.end();
        expect(first.wire.where((w) => w == 'start'), hasLength(1));
        await c2.start();
        await speak(3000, 3600);
        expect(second.wire.contains('start'), isFalse);
        expect(c2.manualActivity, isFalse);
        await c2.end();
      },
    );

    test('spoken stop still pauses in manual mode', () async {
      final controller = build();
      await controller.start();
      await reply(1, 0);
      audio.audible();
      await speak(1000, 1400);
      transport.emit(const LiveCallUserSpeech('stop', finished: true));
      await pumpEventQueue();
      await silence(1400, 2200);
      expect(controller.paused, isTrue);
      expect(transport.wire.where((w) => w == 'end'), hasLength(1));
    });
  });

  group('wire format and negotiation', () {
    test('server transport sends activityStart / activityEnd only on a '
        'manual session', () async {
      for (final manual in [true, false]) {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final received = <Map<String, dynamic>>[];
        final ready = Completer<WebSocket>();
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen((raw) => received.add(jsonDecode(raw as String)));
          if (!ready.isCompleted) ready.complete(socket);
        });
        final t = ServerLiveCallTransport(
          sessionFactory: () async => ServerLiveCallSession(
            token: 'in-memory',
            model: 'm',
            newSessionExpireTime: DateTime.utc(2030),
            expireTime: DateTime.utc(2030),
            manualActivity: manual,
          ),
          endpoint: 'ws://${server.address.address}:${server.port}',
        );
        final connecting = t.connect();
        final socket = await ready.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        socket.add(jsonEncode({'setupComplete': <String, dynamic>{}}));
        await connecting;
        expect(t.manualActivity, manual);
        await t.sendActivityStart();
        await t.sendAudio(Uint8List.fromList([1, 2]));
        await t.sendActivityEnd();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final input = [
          for (final m in received)
            if (m['realtimeInput'] case final Map<String, dynamic> r) r,
        ];
        if (manual) {
          expect(input[0], {'activityStart': <String, dynamic>{}});
          expect(
            (input[1]['audio'] as Map)['mimeType'],
            'audio/pcm;rate=16000',
          );
          expect(input[2], {'activityEnd': <String, dynamic>{}});
        } else {
          expect(input, hasLength(1));
          expect(input.single.keys, ['audio']);
        }
        await t.close();
        await server.close(force: true);
      }
    });

    test('the Worker request carries the flag and only an exact "manual" '
        'answer enables it', () async {
      final queries = <String>[];
      final answers = <Object?>['manual', null, 'automatic', 'MANUAL'];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var i = 0;
      server.listen((request) async {
        queries.add(request.uri.query);
        final answer = answers[i++];
        request.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'token': 'auth_tokens/x',
              'model': 'm',
              'newSessionExpireTime': '2030-01-01T00:00:00Z',
              'expireTime': '2030-01-01T00:05:00Z',
              'activityDetection': ?answer,
            }),
          );
        await request.response.close();
      });
      final api = WorkerApi(
        Dio(
          BaseOptions(
            baseUrl: 'http://${server.address.address}:${server.port}',
          ),
        ),
        () async => 'test-id-token',
      );
      final results = [
        for (var n = 0; n < 4; n++)
          await api.createLiveCallSession(requestManualActivity: n != 1),
      ];
      expect(queries, [
        'activityDetection=manual',
        '',
        'activityDetection=manual',
        'activityDetection=manual',
      ]);
      expect(results.map((r) => r.manualActivity), [true, false, false, false]);
      await server.close(force: true);
    });
  });
}
