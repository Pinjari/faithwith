import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_reviewed_replies.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('a cited reply longer than the old WAV cap is accepted', (
    tester,
  ) async {
    const channel = MethodChannel('christian_companion/live_reviewed_speech');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final wav = ByteData(44 + 24000 * 2 * 22);
    for (final (offset, tag) in [
      (0, 'RIFF'),
      (8, 'WAVE'),
      (12, 'fmt '),
      (36, 'data'),
    ]) {
      for (var i = 0; i < tag.length; i++) {
        wav.setUint8(offset + i, tag.codeUnitAt(i));
      }
    }
    wav.setUint32(4, wav.lengthInBytes - 8, Endian.little);
    wav.setUint32(16, 16, Endian.little);
    wav.setUint16(20, 1, Endian.little);
    wav.setUint16(22, 1, Endian.little);
    wav.setUint32(24, 24000, Endian.little);
    wav.setUint16(34, 16, Endian.little);
    wav.setUint32(40, wav.lengthInBytes - 44, Endian.little);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => wav.buffer.asUint8List(),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final audio = await LiveCallReviewedReplies.android(FakeWorkerApi())
        .synthesize('Philippians chapter 4.');
    expect(audio, hasLength(24000 * 2 * 22));
  });

  test('manual voice turns use four local replies before sending context to Gemini', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final upstream = <Map<String, dynamic>>[];
    final sentHandoff = Completer<void>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        final message = jsonDecode(raw as String) as Map<String, dynamic>;
        if (message.containsKey('setup')) {
          socket.add(jsonEncode({'setupComplete': {}}));
        } else {
          upstream.add(message);
          if (message case {'realtimeInput': {'activityEnd': _}}) {
            sentHandoff.complete();
          }
        }
      });
    });
    const starter = LiveReviewedStarter(
      'What does the Bible say about worry and anxiety?',
      [
        'Reviewed answer one',
        'Reviewed answer two',
        'Reviewed answer three',
        'Reviewed answer four',
      ],
      'Philippians 4:6-7',
    );
    final spoken = <String>[];
    var sessions = 0;
    var sockets = 0;
    final transport = ServerLiveCallTransport(
      endpoint: 'ws://${server.address.address}:${server.port}',
      sessionFactory: () async => ServerLiveCallSession(
        token: 'test-${++sessions}',
        model: 'test-model',
        manualActivity: true,
        newSessionExpireTime: DateTime.now().add(
          Duration(seconds: sessions == 1 ? -1 : 60),
        ),
        expireTime: DateTime.now().add(const Duration(minutes: 5)),
      ),
      webSocketConnector:
          (
            url, {
            protocols,
            headers,
            compression = CompressionOptions.compressionDefault,
          }) {
            sockets++;
            expect(Uri.parse(url).queryParameters['access_token'], 'test-2');
            return WebSocket.connect(
              url,
              protocols: protocols,
              headers: headers,
              compression: compression,
            );
          },
      reviewedReplies: LiveCallReviewedReplies(
        lookup: (text) async => text == starter.question ? starter : null,
        transcribe: (_) async => starter.question,
        synthesize: (text) async {
          spoken.add(text);
          return Uint8List(32);
        },
      ),
    );
    addTearDown(transport.close);
    final received = <LiveCallEvent>[];
    final subscription = transport.events.listen(received.add);
    addTearDown(subscription.cancel);
    await transport.connect();
    for (var i = 0; i < 5; i++) {
      await transport.sendActivityStart();
      await transport.sendAudio(Uint8List(32));
      await transport.sendActivityEnd();
      if (i < 4) {
        expect(sockets, 0);
        expect(sessions, 1);
      }
    }
    await sentHandoff.future.timeout(const Duration(seconds: 1));
    expect(upstream, [
      {'realtimeInput': {'activityStart': {}}},
      {'realtimeInput': {'text': isA<String>()}},
      {'realtimeInput': {'activityEnd': {}}},
    ]);
    final text = upstream[1]['realtimeInput']['text'] as String;
    expect(sockets, 1);
    expect(sessions, 2);
    expect(
      spoken.toSet(),
      starter.variants
          .map((v) => 'Philippians chapter 4, verses 6 to 7. $v')
          .toSet(),
    );
    expect(received.whereType<LiveCallAudio>(), hasLength(4));
    expect(received.whereType<LiveCallTurnComplete>(), hasLength(4));
    expect(text, contains(starter.question));
    final captions = received.whereType<LiveCallModelSpeech>().toList();
    expect(
      captions.map((e) => e.verifiedCitation),
      everyElement('Philippians 4:6-7 (BSB)'),
    );
    expect(text, contains(jsonEncode(captions.map((e) => e.text).toList())));
  });

  test(
    'reviewed calls need no voice token and play a Gemini text follow-up',
    () async {
      const starter = LiveReviewedStarter(
        'What does the Bible say about worry and anxiety?',
        ['First', 'Second', 'Third', 'Fourth'],
        'Philippians 4:6-7',
      );
      const followUp = 'Which part of the worry feels hardest to let go of?';
      final earlier = <String>[];
      final captions = <LiveCallModelSpeech>[];
      final audio = <LiveCallAudio>[];
      final played = Completer<void>();
      final unavailable = Completer<void>();
      var followUpCalls = 0;
      var completed = 0;
      var sessionRequests = 0;
      final transport = ServerLiveCallTransport(
        reviewedAvailability: () async => true,
        sessionFactory: () async {
          sessionRequests++;
          throw StateError('Gemini voice unavailable');
        },
        reviewedReplies: LiveCallReviewedReplies(
          lookup: (question) async => question == starter.question ? starter : null,
          transcribe: (_) async => starter.question,
          synthesize: (text) async =>
              text.contains('trouble') ? null : Uint8List(32),
          followUp: (question, delivered) async {
            expect(question, starter.question);
            earlier
              ..clear()
              ..addAll(delivered);
            if (++followUpCalls == 2) throw StateError('Gemini text unavailable');
            return followUp;
          },
        ),
      );
      addTearDown(transport.close);
      final subscription = transport.events.listen((event) {
        if (event case LiveCallModelSpeech speech) captions.add(speech);
        if (event case LiveCallAudio playback) audio.add(playback);
        if (event is LiveCallTurnComplete) {
          completed++;
          if (completed == 5) played.complete();
          if (completed == 6) unavailable.complete();
        }
      });
      addTearDown(subscription.cancel);
      await transport.connect();
      expect(transport.manualActivity, isTrue);
      for (var turn = 0; turn < 5; turn++) {
        await transport.sendActivityStart();
        await transport.sendAudio(Uint8List(32));
        await transport.sendActivityEnd();
      }
      await played.future.timeout(const Duration(seconds: 1));
      expect(captions.take(4).map((caption) => caption.text), earlier);
      expect(earlier.toSet(), starter.variants.toSet());
      expect(
        captions.take(4).map((caption) => caption.verifiedCitation),
        everyElement('Philippians 4:6-7 (BSB)'),
      );
      expect(captions.last.text, followUp);
      expect(captions.last.localPlayback, isTrue);
      expect(audio, hasLength(5));
      expect(followUpCalls, 1);
      expect(await transport.sendText(starter.question), isTrue);
      await unavailable.future.timeout(const Duration(seconds: 1));
      expect(captions.last.text, contains('trouble getting a fresh reply'));
      expect(captions.last.localPlayback, isFalse);
      expect(audio, hasLength(5));
      expect(sessionRequests, 0);
      expect(await transport.sendText('An uncached question'), isFalse);
      expect(sessionRequests, 1);
    },
  );

  test(
    'transport selector uses the private server mode by default contract',
    () {
      final api = FakeWorkerApi();
      expect(
        createLiveCallTransport(
          mode: 'server',
          model: 'ignored-client-model',
          voiceName: 'ignored-client-voice',
          api: api,
        ),
        isA<ServerLiveCallTransport>(),
      );
    },
  );

  test('Firebase transport is available only when explicitly selected', () {
    expect(
      createLiveCallTransport(
        mode: 'firebase',
        model: 'test-model',
        voiceName: 'test-voice',
        api: null,
      ),
      isA<FirebaseLiveCallTransport>(),
    );
  });

  test('unknown mode and missing Worker API fail closed', () {
    expect(
      () => createLiveCallTransport(
        mode: 'other',
        model: 'm',
        voiceName: 'v',
        api: FakeWorkerApi(),
      ),
      throwsA(isA<LiveCallException>()),
    );
    expect(
      () => createLiveCallTransport(
        mode: 'server',
        model: 'm',
        voiceName: 'v',
        api: null,
      ),
      throwsA(isA<LiveCallException>()),
    );
  });

  test(
    'each connect gets a fresh token and waits for setup before audio',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = <Map<String, dynamic>>[];
      final socketReady = Completer<WebSocket>();
      final setupReceived = Completer<void>();
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        if (!socketReady.isCompleted) socketReady.complete(socket);
        socket.listen((raw) {
          if (raw is String) {
            final message = jsonDecode(raw) as Map<String, dynamic>;
            received.add(message);
            if (message.containsKey('setup') && !setupReceived.isCompleted) {
              setupReceived.complete();
            }
          }
        });
      });

      final api = _SessionApi();
      final base = Uri.parse('ws://${server.address.address}:${server.port}');
      final transport = ServerLiveCallTransport(
        sessionFactory: () async {
          final session = await api.createLiveCallSession();
          return ServerLiveCallSession(
            token: session.token,
            model: session.model,
            newSessionExpireTime: session.newSessionExpireTime,
            expireTime: session.expireTime,
          );
        },
        endpoint: base.toString(),
      );
      final events = <LiveCallEvent>[];
      final subscription = transport.events.listen(events.add);

      final connecting = transport.connect();
      final socket = await socketReady.future;
      await setupReceived.future;
      await transport.sendAudio(Uint8List.fromList([1, 2]));
      expect(received, hasLength(1), reason: 'only setup may be sent pre-ack');
      expect(received.first.keys, contains('setup'));

      socket.add(jsonEncode({'setupComplete': <String, dynamic>{}}));
      await connecting;
      await transport.sendAudio(Uint8List.fromList([1, 2]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, hasLength(2));
      expect(received.first, {
        'setup': {'model': 'models/server-model'},
      });
      expect(received.last.keys, contains('realtimeInput'));
      expect(api.calls, 1);

      await transport.close();
      await subscription.cancel();

      final retry = ServerLiveCallTransport(
        sessionFactory: () async {
          final session = await api.createLiveCallSession();
          return ServerLiveCallSession(
            token: session.token,
            model: session.model,
            newSessionExpireTime: session.newSessionExpireTime,
            expireTime: session.expireTime,
          );
        },
        endpoint: 'ws://127.0.0.1:1',
        connectTimeout: const Duration(milliseconds: 50),
      );
      await expectLater(retry.connect(), throwsA(isA<LiveCallException>()));
      expect(api.calls, 2);
      await server.close(force: true);
    },
  );

  test(
    'failed private setup does not silently fall back and can be retried',
    () async {
      var sessionCalls = 0;
      var connections = 0;
      final failing = ServerLiveCallTransport(
        sessionFactory: () async {
          sessionCalls++;
          return ServerLiveCallSession(
            token: 'in-memory-only',
            model: 'model',
            newSessionExpireTime: DateTime.utc(2030),
            expireTime: DateTime.utc(2030, 1, 1, 0, 5),
          );
        },
        endpoint: 'ws://127.0.0.1:1',
        connectTimeout: const Duration(milliseconds: 50),
        webSocketConnector:
            (
              url, {
              protocols,
              headers,
              compression = CompressionOptions.compressionDefault,
            }) async {
              connections++;
              throw const SocketException('offline');
            },
      );
      await expectLater(failing.connect(), throwsA(isA<LiveCallException>()));
      expect(sessionCalls, 1);
      expect(connections, 1);

      final api = FakeWorkerApi()
        ..liveCallSessionFailure = StateError('temporary');
      final selected = createLiveCallTransport(
        mode: 'server',
        model: 'm',
        voiceName: 'v',
        api: api,
      ) as ServerLiveCallTransport;
      await expectLater(selected.connect(), throwsA(isA<LiveCallException>()));
      expect(api.liveCallSessionCalls, 1);
      await selected.close();
    },
  );
  _replacementAfterInterruptTest();
}

void _replacementAfterInterruptTest() {
  test('protocol: a replacement after interrupted (no turnComplete for the '
      'cancelled turn) arrives with a new turn id', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final socketReady = Completer<WebSocket>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((_) {});
      if (!socketReady.isCompleted) socketReady.complete(socket);
    });
    final api = _SessionApi();
    final transport = ServerLiveCallTransport(
      sessionFactory: () async {
        final session = await api.createLiveCallSession();
        return ServerLiveCallSession(
          token: session.token,
          model: session.model,
          newSessionExpireTime: session.newSessionExpireTime,
          expireTime: session.expireTime,
        );
      },
      endpoint: 'ws://${server.address.address}:${server.port}',
    );
    final events = <LiveCallEvent>[];
    final subscription = transport.events.listen(events.add);
    final connecting = transport.connect();
    final socket = await socketReady.future;
    socket.add(jsonEncode({'setupComplete': <String, dynamic>{}}));
    await connecting;

    Map<String, dynamic> audioPart() => {
      'serverContent': {
        'modelTurn': {
          'parts': [
            {
              'inlineData': {
                'mimeType': 'audio/pcm;rate=24000',
                'data': base64Encode([1, 2]),
              },
            },
          ],
        },
      },
    };
    socket.add(jsonEncode(audioPart()));
    socket.add(
      jsonEncode({
        'serverContent': {'interrupted': true},
      }),
    );
    socket.add(jsonEncode(audioPart()));
    socket.add(
      jsonEncode({
        'serverContent': {'turnComplete': true},
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final audioIds = events.whereType<LiveCallAudio>().map((e) => e.turnId);
    expect(audioIds, [0, 1]);
    expect(events.whereType<LiveCallInterrupted>().single.turnId, 0);
    expect(events.whereType<LiveCallTurnComplete>().single.turnId, 1);

    await transport.close();
    await subscription.cancel();
    await server.close(force: true);
  });
}

class _SessionApi extends WorkerApi {
  _SessionApi() : super(Dio(), () async => 'unused');

  int calls = 0;

  final List<bool> manualRequests = [];

  @override
  Future<LiveCallSessionInfo> createLiveCallSession({
    bool requestManualActivity = false,
    String? voice,
    String? resumeId,
    bool capture = false,
    n,
  }) async {
    calls++;
    manualRequests.add(requestManualActivity);
    return LiveCallSessionInfo(
      token: 'fresh-$calls',
      model: 'server-model',
      newSessionExpireTime: DateTime.utc(2030),
      expireTime: DateTime.utc(2030, 1, 1, 0, 5),
    );
  }
}
