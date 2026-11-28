import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_relay_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_reviewed_replies.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

Uint8List _syntheticPcm16(int sampleRate, int ms, {int amplitude = 1200}) {
  final samples = (sampleRate * ms) ~/ 1000;
  final out = Uint8List(samples * 2);
  final view = ByteData.sublistView(out);
  for (var i = 0; i < samples; i++) {
    final sample = (amplitude * math.sin(2 * math.pi * 440 * i / sampleRate))
        .round()
        .clamp(-32768, 32767);
    view.setInt16(i * 2, sample, Endian.little);
  }
  return out;
}

void main() {
  group('WorkerApi relay URI and headers', () {
    test('builds wss/ws URI with optional voice and Firebase bearer header', () async {
      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'https://example.workers.dev/api')),
        () async => 'firebase-jwt-123',
      );
      expect(api.hasRelayUrl, isTrue);
      expect(
        api.liveCallRelayUri(voice: 'Achernar').toString(),
        'wss://example.workers.dev/api/v1/live-call/relay?voice=Achernar',
      );
      expect(
        api.liveCallRelayUri().toString(),
        'wss://example.workers.dev/api/v1/live-call/relay',
      );
      final headers = await api.liveCallRelayHeaders();
      expect(headers['Authorization'], 'Bearer firebase-jwt-123');

      final localApi = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
        () async => 'local-jwt',
      );
      expect(
        localApi.liveCallRelayUri().toString(),
        'ws://127.0.0.1:8787/v1/live-call/relay',
      );
    });

    test('fails when base URL or Firebase ID token is missing', () async {
      final noUrl = WorkerApi(Dio(), () async => 'token');
      expect(noUrl.hasRelayUrl, isFalse);
      expect(() => noUrl.liveCallRelayUri(), throwsStateError);

      final signedOut = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
        () async => null,
      );
      await expectLater(signedOut.liveCallRelayHeaders(), throwsStateError);
    });
  });

  group('createLiveCallTransport selection and legacy compatibility', () {
    test('uses relay by default for server mode when Worker URL exists, and preserves session mode or resumeId on direct path', () {
      var tokenCount = 0;
      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
        () async => 'jwt-${++tokenCount}',
      );

      final serverDefault = createLiveCallTransport(
        mode: 'server',
        model: 'm',
        voiceName: 'Sulafat',
        requestedVoice: 'Sulafat',
        api: api,
      );
      expect(serverDefault, isA<ServerLiveCallTransport>());
      expect((serverDefault as ServerLiveCallTransport).useRelay, isTrue);

      final serverWithResume = createLiveCallTransport(
        mode: 'server',
        model: 'm',
        voiceName: 'Sulafat',
        requestedVoice: 'Sulafat',
        resumeId: 'resume-1',
        api: api,
      );
      expect(serverWithResume, isA<ServerLiveCallTransport>());
      expect((serverWithResume as ServerLiveCallTransport).useRelay, isFalse);

      final explicitSession = createLiveCallTransport(
        mode: 'session',
        model: 'm',
        voiceName: 'Sulafat',
        api: api,
      );
      expect(explicitSession, isA<ServerLiveCallTransport>());
      expect((explicitSession as ServerLiveCallTransport).useRelay, isFalse);

      final explicitRelay = createLiveCallTransport(
        mode: 'relay',
        model: 'm',
        voiceName: 'Sulafat',
        api: api,
      );
      expect(explicitRelay, isA<LiveCallRelayTransport>());

      expect(
        () => createLiveCallTransport(
          mode: 'relay',
          model: 'm',
          voiceName: 'Sulafat',
          api: FakeWorkerApi(),
        ),
        throwsA(isA<LiveCallException>()),
      );
    });
  });

  group('Relay wire protocol', () {
    test('authenticates upgrade, waits for ready protocol 1, splits >32KB binary 16kHz PCM frames, and plays 24kHz binary frames', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final authHeaders = <String?>[];
      final requestUris = <Uri>[];
      final receivedBinaryLengths = <int>[];
      final receivedControls = <Map<String, dynamic>>[];
      final readyCompleter = Completer<WebSocket>();

      server.listen((request) async {
        requestUris.add(request.uri);
        authHeaders.add(request.headers.value(HttpHeaders.authorizationHeader));
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((raw) {
          if (raw is List<int>) {
            receivedBinaryLengths.add(raw.length);
          } else if (raw is String) {
            receivedControls.add(jsonDecode(raw) as Map<String, dynamic>);
          }
        });
        if (!readyCompleter.isCompleted) readyCompleter.complete(socket);
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'bearer-token-1',
      );

      final events = <LiveCallEvent>[];
      final transport = LiveCallRelayTransport(
        relayUriFactory: () async => api.liveCallRelayUri(voice: 'Achernar'),
        relayHeadersFactory: api.liveCallRelayHeaders,
      );
      addTearDown(transport.close);
      final sub = transport.events.listen(events.add);
      addTearDown(sub.cancel);

      var connected = false;
      final connecting = transport.connect().then((_) => connected = true);
      final socket = await readyCompleter.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(connected, isFalse);

      // Controls/audio sent before `ready` are dropped cleanly.
      await transport.sendActivityStart();
      await transport.sendAudio(_syntheticPcm16(16000, 100));
      expect(receivedControls, isEmpty);
      expect(receivedBinaryLengths, isEmpty);

      socket.add(
        jsonEncode({
          'type': 'ready',
          'protocol': 1,
          'activityDetection': 'manual',
        }),
      );
      await connecting;
      expect(connected, isTrue);
      expect(transport.manualActivity, isTrue);
      expect(requestUris.single.path, '/v1/live-call/relay');
      expect(requestUris.single.queryParameters['voice'], 'Achernar');
      expect(authHeaders.single, 'Bearer bearer-token-1');

      await transport.sendActivityStart();
      // 70,001 bytes (odd length, > 32,000 byte limit) -> 32000, 32000, 6000.
      await transport.sendAudio(Uint8List(70001));
      await transport.sendActivityEnd();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(receivedControls, [
        {'type': 'activity.start'},
        {'type': 'activity.end'},
      ]);
      expect(receivedBinaryLengths, [32000, 32000, 6000]);

      const turnUuid = '11111111-1111-4111-8111-111111111111';
      socket.add(jsonEncode({'type': 'turn.started', 'turnId': turnUuid}));
      final outputAudio = _syntheticPcm16(24000, 120);
      socket.add(outputAudio);
      socket.add(jsonEncode({'type': 'turn.completed', 'turnId': turnUuid}));
      // Late binary audio after turn.completed is discarded.
      socket.add(Uint8List.fromList([9, 9, 9, 9]));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final audioEvents = events.whereType<LiveCallAudio>().toList();
      expect(audioEvents, hasLength(1));
      expect(audioEvents.single.pcm, outputAudio);
      expect(audioEvents.single.turnId, 0);
      expect(events.whereType<LiveCallTurnComplete>().single.turnId, 0);
    });

    test('fails closed on incompatible protocol, unauthorized 401/404, or 503', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var scenario = 0;
      server.listen((request) async {
        final current = scenario++;
        if (current == 0) {
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..close();
          return;
        }
        if (current == 1) {
          request.response
            ..statusCode = HttpStatus.serviceUnavailable
            ..close();
          return;
        }
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((_) {});
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 2,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt',
      );

      for (final expectedFailure in [
        LiveCallFailure.configuration,
        LiveCallFailure.network,
        LiveCallFailure.configuration,
      ]) {
        final transport = LiveCallRelayTransport(
          relayUriFactory: () async => api.liveCallRelayUri(),
          relayHeadersFactory: api.liveCallRelayHeaders,
        );
        await expectLater(
          transport.connect(),
          throwsA(
            isA<LiveCallException>().having(
              (e) => e.failure,
              'failure',
              expectedFailure,
            ),
          ),
        );
        await transport.close();
      }
    });
  });

  group('Relay + LiveCallController lifecycle', () {
    LiveCallController buildController({
      required WorkerApi api,
      required FakeLiveCallMicrophone mic,
      required FakeLiveCallAudioSink audio,
      required int Function() clockMs,
    }) => LiveCallController(
      serverOwnedTransport: true,
      clockMs: clockMs,
      connectTimeout: const Duration(seconds: 2),
      microphone: mic,
      audio: audio,
      transportFactory: () => createLiveCallTransport(
        mode: 'server',
        model: 'ignored',
        voiceName: 'Sulafat',
        requestedVoice: 'Sulafat',
        api: api,
      ),
    );

    test('routes captions by turnId, replaces accumulated text on final, and lets queued audio finish after turn.completed', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final sockets = <WebSocket>[];
      final controls = <Map<String, dynamic>>[];
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((raw) {
          if (raw is String) {
            controls.add(jsonDecode(raw) as Map<String, dynamic>);
          }
        });
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-turn-test',
      );
      final mic = FakeLiveCallMicrophone()..echoCancellation = true;
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      var now = 0;
      final controller = buildController(
        api: api,
        mic: mic,
        audio: audio,
        clockMs: () => now,
      );
      addTearDown(() async {
        await controller.end();
        controller.dispose();
      });

      await controller.start();
      expect(controller.manualActivity, isTrue);
      final socket = sockets.single;

      // Speak Turn 1 using manual activity controls.
      final speechFrame = _syntheticPcm16(16000, 64, amplitude: 950);
      for (var t = 100; t < 400; t += 64) {
        now = t;
        mic.emit(speechFrame);
        await pumpEventQueue();
      }
      final silenceFrame = Uint8List(2048);
      for (var t = 400; t <= 1250; t += 64) {
        now = t;
        mic.emit(silenceFrame);
        await pumpEventQueue();
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controls, [
        {'type': 'activity.start'},
        {'type': 'activity.end'},
      ]);

      const t1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
      const t2 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
      socket.add(jsonEncode({'type': 'turn.started', 'turnId': t1}));
      // Assistant streams reply + deltas before user's caption arrives.
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'assistant',
          'text': 'Peace ',
          'final': false,
        }),
      );
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'assistant',
          'text': 'be ',
          'final': false,
        }),
      );
      socket.add(_syntheticPcm16(24000, 120));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(controller.speaking, isTrue);
      audio.audibleCurrent();
      await pumpEventQueue();

      // Now turn 1 completes at the provider while audio is STILL queued locally.
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'assistant',
          'text': 'Peace be with you.',
          'final': true,
        }),
      );
      socket.add(jsonEncode({'type': 'turn.completed', 'turnId': t1}));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Queued audio keeps playing after turn.completed until drain fires.
      expect(controller.speaking, isTrue);
      expect(audio.clears, 0);
      expect(controller.lines.last.text, 'Peace be with you.');

      audio.drain(audio.replyStarts.last);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);

      // Start Turn 2 while Turn 1's late user caption arrives out-of-order.
      socket.add(jsonEncode({'type': 'turn.started', 'turnId': t2}));
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t2,
          'role': 'user',
          'text': 'Second ',
          'final': false,
        }),
      );
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'user',
          'text': 'First ',
          'final': false,
        }),
      );
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'user',
          'text': 'First prayer question?',
          'final': true,
        }),
      );
      socket.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t2,
          'role': 'user',
          'text': 'Second prayer question?',
          'final': true,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Captions are routed to their respective turns and replaced (not duplicated) on final.
      expect(controller.lines.map((l) => (l.fromUser, l.text)).toList(), [
        (true, 'First prayer question?'),
        (false, 'Peace be with you.'),
        (true, 'Second prayer question?'),
      ]);
      expect(controller.lines.every((l) => !l.interim), isTrue);
    });

    test('interruption clears queued audio, sends interrupt with turnId and playedMs, and reconnect uses a fresh session without replaying old audio', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final connectionAuths = <String?>[];
      final sockets = <WebSocket>[];
      final receivedControls = <Map<String, dynamic>>[];
      var authSeq = 0;

      server.listen((request) async {
        connectionAuths.add(
          request.headers.value(HttpHeaders.authorizationHeader),
        );
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((raw) {
          if (raw is String) {
            receivedControls.add(jsonDecode(raw) as Map<String, dynamic>);
          }
        });
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-reconnect-${++authSeq}',
      );
      final mic = FakeLiveCallMicrophone()..echoCancellation = true;
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      var now = 0;
      final controller = buildController(
        api: api,
        mic: mic,
        audio: audio,
        clockMs: () => now,
      );
      addTearDown(() async {
        await controller.end();
        controller.dispose();
      });

      await controller.start();
      final socket1 = sockets.single;
      const t1 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
      socket1.add(jsonEncode({'type': 'turn.started', 'turnId': t1}));
      socket1.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'assistant',
          'text': 'Queued reply still playing.',
          'final': true,
        }),
      );
      socket1.add(_syntheticPcm16(24000, 200));
      socket1.add(jsonEncode({'type': 'turn.completed', 'turnId': t1}));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(controller.speaking, isTrue);
      audio.audibleCurrent();
      audio.progressCurrent(420);
      await pumpEventQueue();

      // User interrupts by speaking while queued audio is playing after turn.completed.
      final speechFrame = _syntheticPcm16(16000, 64, amplitude: 1200);
      for (var t = 1000; t <= 1300; t += 64) {
        now = t;
        mic.emit(speechFrame);
        await pumpEventQueue();
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(controller.speaking, isFalse);
      expect(audio.clears, greaterThanOrEqualTo(1));
      expect(audio.played, isEmpty);
      // Expect 420ms reported playback + up to 120ms extrapolated elapsed time.
      expect(
        receivedControls,
        containsAllInOrder([
          {'type': 'interrupt', 'turnId': t1, 'playedMs': 540},
          {'type': 'activity.start'},
        ]),
      );

      // Server confirms turn.interrupted; late audio chunk from old turn is ignored.
      final playedBefore = audio.played.length;
      socket1.add(jsonEncode({'type': 'turn.interrupted', 'turnId': t1}));
      socket1.add(_syntheticPcm16(24000, 60));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(audio.played.length, playedBefore);

      // Reconnect opens a fresh relay session with a new bearer token and no replayed audio.
      receivedControls.clear();
      await controller.reconnect();
      expect(sockets, hasLength(2));
      expect(connectionAuths, [
        'Bearer jwt-reconnect-1',
        'Bearer jwt-reconnect-2',
      ]);

      final socket2 = sockets.last;
      const tNew = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
      socket2.add(jsonEncode({'type': 'turn.started', 'turnId': tNew}));
      final freshAudio = _syntheticPcm16(24000, 80, amplitude: 700);
      socket2.add(freshAudio);
      socket2.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': tNew,
          'role': 'assistant',
          'text': 'Fresh session reply.',
          'final': true,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(audio.played.last, freshAudio);
      expect(controller.lines.map((l) => l.text).toList(), [
        'Queued reply still playing.',
        'Fresh session reply.',
      ]);
    });

    test('error events classify closed vs network failures cleanly', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final sockets = <WebSocket>[];
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((_) {});
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-err',
      );
      final transport = createLiveCallTransport(
        mode: 'server',
        model: 'm',
        voiceName: 'Sulafat',
        api: api,
      );
      addTearDown(transport.close);
      final events = <LiveCallEvent>[];
      final sub = transport.events.listen(events.add);
      addTearDown(sub.cancel);

      await transport.connect();
      sockets.single.add(
        jsonEncode({
          'type': 'error',
          'code': 'provider_unavailable',
          'message': 'Please reconnect.',
        }),
      );
      await sockets.single.close(1011, 'Live Talk ended');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final ended = events.whereType<LiveCallEnded>().single;
      expect(ended.failure, LiveCallFailure.network);
    });

    test('reviewed fallback streams uncached speech as binary frames over the relay socket', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var relayConnections = 0;
      final controls = <Map<String, dynamic>>[];
      final binaryBytes = <int>[];
      final fallbackDone = Completer<void>();

      server.listen((request) async {
        relayConnections++;
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((raw) {
          if (raw is List<int>) {
            binaryBytes.add(raw.length);
          } else if (raw is String) {
            final msg = jsonDecode(raw) as Map<String, dynamic>;
            controls.add(msg);
            if (msg['type'] == 'activity.end' && !fallbackDone.isCompleted) {
              fallbackDone.complete();
            }
          }
        });
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-reviewed',
      );
      final reviewed = LiveCallReviewedReplies(
        lookup: (q) async => q == 'Starter Q'
            ? const LiveReviewedStarter('Starter Q', ['Ans 1'], 'Psalm 23:1')
            : null,
        transcribe: (pcm) async => pcm.length == 64 ? 'Starter Q' : 'Uncached Q',
        synthesize: (_) async => Uint8List(32),
      );

      final transport = ServerLiveCallTransport(
        sessionFactory: () => throw StateError('must not use direct session'),
        relayUriFactory: () async => api.liveCallRelayUri(),
        relayHeadersFactory: api.liveCallRelayHeaders,
        reviewedReplies: reviewed,
      );
      addTearDown(transport.close);

      await transport.connect();
      expect(transport.manualActivity, isTrue);

      // Turn 1: hits reviewed starter locally with zero relay frames sent.
      await transport.sendActivityStart();
      await transport.sendAudio(Uint8List(64));
      await transport.sendActivityEnd();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controls, isEmpty);
      expect(binaryBytes, isEmpty);

      // Turn 2: uncached question streams binary PCM through GET /v1/live-call/relay.
      await transport.sendActivityStart();
      await transport.sendAudio(Uint8List(128));
      await transport.sendActivityEnd();
      await fallbackDone.future.timeout(const Duration(seconds: 2));

      expect(relayConnections, 1);
      expect(binaryBytes, [128]);
      expect(controls, [
        {'type': 'activity.start'},
        {'type': 'activity.end'},
      ]);
    });

    test('late user transcript arriving after turn.completed does not enter Thinking or stall', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final sockets = <WebSocket>[];
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((_) {});
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-late-user',
      );
      final mic = FakeLiveCallMicrophone()..echoCancellation = true;
      final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
      var now = 0;
      final controller = buildController(
        api: api,
        mic: mic,
        audio: audio,
        clockMs: () => now,
      );
      addTearDown(() async {
        await controller.end();
        controller.dispose();
      });

      await controller.start();
      const t1 = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
      sockets.single.add(jsonEncode({'type': 'turn.started', 'turnId': t1}));
      sockets.single.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'assistant',
          'text': 'Reply finished.',
          'final': true,
        }),
      );
      sockets.single.add(_syntheticPcm16(24000, 80));
      sockets.single.add(jsonEncode({'type': 'turn.completed', 'turnId': t1}));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      audio.audibleCurrent();
      audio.drain(audio.replyStarts.last);
      await pumpEventQueue();
      expect(controller.speaking, isFalse);

      // Late user final caption arrives after turn.completed and playback drain.
      sockets.single.add(
        jsonEncode({
          'type': 'transcript',
          'turnId': t1,
          'role': 'user',
          'text': 'Quiet spoken question',
          'final': true,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(controller.activity, LiveCallActivity.listening);
      expect(controller.replyStalled, isFalse);
      expect(controller.lines.map((l) => (l.fromUser, l.text)).toList(), [
        (true, 'Quiet spoken question'),
        (false, 'Reply finished.'),
      ]);
    });

    test('concurrent sendAudio overflow after reviewed fallback keeps FIFO frame order on open relay socket', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final wire = <Object>[];
      final done = Completer<void>();
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((raw) {
          wire.add(raw is List<int> ? List<int>.from(raw) : raw);
          if (raw is String && jsonDecode(raw)['type'] == 'activity.end') {
            if (!done.isCompleted) done.complete();
          }
        });
        socket.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://${server.address.address}:${server.port}')),
        () async => 'jwt-fifo',
      );
      final reviewed = LiveCallReviewedReplies(
        lookup: (_) async => null,
        transcribe: (_) async => 'Uncached question',
        synthesize: (_) async => null,
      );
      final transport = ServerLiveCallTransport(
        sessionFactory: () => throw StateError('unused'),
        relayUriFactory: () async => api.liveCallRelayUri(),
        relayHeadersFactory: api.liveCallRelayHeaders,
        reviewedReplies: reviewed,
      );
      addTearDown(transport.close);

      await transport.connect();
      await transport.sendActivityStart();
      // Fill under cap, then burst two synchronous frames exceeding 192KB cap.
      await transport.sendAudio(Uint8List(190000)..fillRange(0, 190000, 1));
      unawaited(transport.sendAudio(Uint8List(4000)..fillRange(0, 4000, 2)));
      unawaited(transport.sendAudio(Uint8List(64)..fillRange(0, 64, 3)));
      await transport.sendActivityEnd();
      await done.future.timeout(const Duration(seconds: 2));

      expect(wire.first, '{"type":"activity.start"}');
      expect(wire.last, '{"type":"activity.end"}');
      final binary = wire.whereType<List<int>>().toList();
      expect(binary.last, List<int>.filled(64, 3));
      expect(binary.first.first, 1);
    });
  });
}
