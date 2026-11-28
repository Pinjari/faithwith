import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_relay_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:christian_companion_app/features/reply_actions.dart';
import 'package:christian_companion_app/features/settings_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/live_call_fakes.dart';

void main() {
  group('Transport supportsTypedMessages capability', () {
    test('createLiveCallTransport defaults server mode to relay without typing', () {
      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
        () async => 'jwt-token',
      );
      final transport = createLiveCallTransport(
        mode: 'server',
        model: 'gemini-2.5-flash-native-audio-preview-12-2025',
        voiceName: 'Sulafat',
        api: api,
        language: 'en',
      );
      expect(transport, isA<ServerLiveCallTransport>());
      final server = transport as ServerLiveCallTransport;
      expect(server.useRelay, isTrue);
      expect(server.supportsTypedMessages, isFalse);
    });

    test('createLiveCallTransport session mode uses direct session with typing', () {
      final api = WorkerApi(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
        () async => 'jwt-token',
      );
      final transport = createLiveCallTransport(
        mode: 'session',
        model: 'gemini-2.5-flash-native-audio-preview-12-2025',
        voiceName: 'Sulafat',
        api: api,
        language: 'en',
      );
      expect(transport, isA<ServerLiveCallTransport>());
      final server = transport as ServerLiveCallTransport;
      expect(server.useRelay, isFalse);
      expect(server.supportsTypedMessages, isTrue);
    });

    test('LiveCallRelayTransport disables typed messages', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final relay = LiveCallRelayTransport(
        relayUriFactory: () async =>
            Uri.parse('ws://127.0.0.1:${server.port}/v1/live-call/relay'),
        relayHeadersFactory: () async => {'Authorization': 'Bearer test-jwt'},
      );
      await relay.connect();
      expect(relay.supportsTypedMessages, isFalse);
      expect(await relay.sendText('Typed hello'), isFalse);
      await relay.close();
    });

    test('ServerLiveCallTransport on direct session connects and sends typed messages', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final received = <Map<String, dynamic>>[];
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen((data) {
          final json = jsonDecode(data as String) as Map<String, dynamic>;
          received.add(json);
          if (json.containsKey('setup')) {
            ws.add(jsonEncode({'setupComplete': <String, dynamic>{}}));
          }
        });
      });

      final now = DateTime.now().toUtc();
      final transport = ServerLiveCallTransport(
        endpoint: 'ws://127.0.0.1:${server.port}/ws',
        sessionFactory: () async => ServerLiveCallSession(
          token: 'ephemeral-token',
          model: 'gemini-2.5-flash-native-audio-preview-12-2025',
          newSessionExpireTime: now.add(const Duration(minutes: 2)),
          expireTime: now.add(const Duration(minutes: 10)),
          manualActivity: true,
        ),
      );
      await transport.connect();
      expect(transport.useRelay, isFalse);
      expect(transport.supportsTypedMessages, isTrue);

      final sent = await transport.sendText('What does Psalm 23 say?');
      expect(sent, isTrue);
      await pumpEventQueue();
      expect(received.length, 2);
      expect(received[1]['clientContent'], isNotNull);
      await transport.close();
    });

    test('ServerLiveCallTransport on relay connects and reports supportsTypedMessages false', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.add(
          jsonEncode({
            'type': 'ready',
            'protocol': 1,
            'activityDetection': 'manual',
          }),
        );
      });

      final transport = ServerLiveCallTransport(
        sessionFactory: () => throw StateError('session unused on relay'),
        relayUriFactory: () async =>
            Uri.parse('ws://127.0.0.1:${server.port}/v1/live-call/relay'),
        relayHeadersFactory: () async => {'Authorization': 'Bearer test-jwt'},
      );
      await transport.connect();
      expect(transport.useRelay, isTrue);
      expect(transport.supportsTypedMessages, isFalse);
      expect(await transport.sendText('Typed hello'), isFalse);
      await transport.close();
    });

    test('FirebaseLiveCallTransport supports typed messages', () {
      expect(
        FirebaseLiveCallTransport(
          model: 'gemini-2.5-flash-native-audio-preview-12-2025',
        ).supportsTypedMessages,
        isTrue,
      );
    });
  });

  group('Live Talk keyboard regression', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallAudioSink audio;
    late LiveCallController controller;

    LiveCallController buildController({bool supportsTyped = true}) {
      transport = FakeLiveCallTransport()
        ..manualActivity = true
        ..supportsTypedMessages = supportsTyped;
      audio = FakeLiveCallAudioSink();
      return LiveCallController(
        serverOwnedTransport: true,
        transportFactory: () => transport,
        microphone: FakeLiveCallMicrophone(),
        audio: audio,
        connectTimeout: const Duration(seconds: 1),
      );
    }

    Future<void> pumpCallScreen(
      WidgetTester tester, {
      bool autoStart = true,
      List<Override> extraOverrides = const [],
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveCallControllerProvider.overrideWith((ref) => controller),
            replyReportSenderProvider.overrideWith((ref) => null),
            ...extraOverrides,
          ],
          child: MaterialApp(home: LiveCallScreen(autoStart: autoStart)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    tearDown(() async {
      if (controller.isActive || controller.isConnecting) {
        await controller.end();
      }
    });

    testWidgets('relay transport hides keyboard button and composer', (
      tester,
    ) async {
      controller = buildController(supportsTyped: false);
      await pumpCallScreen(tester);
      expect(controller.isActive, isTrue);
      expect(controller.supportsTypedMessages, isFalse);

      expect(find.byKey(const Key('live-call-keyboard')), findsNothing);
      expect(find.byKey(const Key('live-call-composer')), findsNothing);
      expect(find.byKey(const Key('live-call-mute')), findsOneWidget);
      expect(find.byKey(const Key('live-call-end')), findsOneWidget);
    });

    testWidgets(
      'sendTypedMessage on relay transport returns false without interrupting playback or restarting',
      (tester) async {
        controller = buildController(supportsTyped: false);
        await pumpCallScreen(tester);
        expect(controller.isActive, isTrue);

        // Start a companion reply and confirm playback is active.
        transport.emit(
          LiveCallAudio(Uint8List.fromList([1, 2, 3, 4]), turnId: 0),
        );
        transport.emit(const LiveCallModelSpeech('Peace be with you.'));
        await tester.pump();
        expect(controller.speaking, isTrue);

        final linesBefore = controller.lines.length;
        final clearsBefore = audio.clears;
        final connectsBefore = transport.connects;

        final sent = await controller.sendTypedMessage('Hello from keyboard');
        expect(sent, isFalse);

        // Playback, transcript, notice, and session stay completely untouched.
        expect(controller.speaking, isTrue);
        expect(audio.clears, clearsBefore);
        expect(controller.lines.length, linesBefore);
        expect(controller.notice, isNull);
        expect(transport.texts, isEmpty);
        expect(transport.interrupts, isEmpty);
        expect(transport.connects, connectsBefore);
        expect(transport.closes, 0);
        expect(controller.isActive, isTrue);
      },
    );

    testWidgets(
      'direct session shows keyboard and sends typed messages',
      (tester) async {
        controller = buildController(supportsTyped: true);
        await pumpCallScreen(tester);
        expect(controller.isActive, isTrue);
        expect(controller.supportsTypedMessages, isTrue);

        expect(find.byKey(const Key('live-call-keyboard')), findsOneWidget);

        await tester.tap(find.byKey(const Key('live-call-keyboard')));
        await tester.pump();
        expect(find.byKey(const Key('live-call-composer')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('live-call-composer')),
          'Typed question',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('live-call-composer-send')));
        await tester.pump();
        await tester.pump();

        expect(transport.texts, ['Typed question']);
        expect(find.text('Typed question'), findsOneWidget);
      },
    );

    testWidgets(
      'pre-call typed mode chip appears before a call and hides during a call',
      (tester) async {
        controller = buildController(supportsTyped: true);
        await pumpCallScreen(tester, autoStart: false);

        final chipFinder = find.byKey(const Key('live-call-typed-mode'));
        expect(chipFinder, findsOneWidget);
        expect(find.text('Type messages'), findsOneWidget);
        expect(tester.widget<FilterChip>(chipFinder).selected, isFalse);

        await tester.tap(chipFinder);
        await tester.pump();
        expect(tester.widget<FilterChip>(chipFinder).selected, isTrue);

        // Starting the call hides the pre-call option.
        await tester.tap(find.byKey(const Key('live-call-retry')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(controller.isActive, isTrue);
        expect(chipFinder, findsNothing);
      },
    );

    testWidgets(
      'changing liveCallTypedModeProvider during a live call does not rebuild or restart transport',
      (tester) async {
        controller = buildController(supportsTyped: false);
        await pumpCallScreen(tester);
        expect(controller.isActive, isTrue);
        expect(controller.supportsTypedMessages, isFalse);
        expect(find.byKey(const Key('live-call-keyboard')), findsNothing);

        final container = ProviderScope.containerOf(
          tester.element(find.byType(LiveCallScreen)),
        );
        final resolved = container.read(liveCallControllerProvider);
        expect(identical(resolved, controller), isTrue);

        // Mutating the pre-call preference mid-call leaves the active relay intact.
        container.read(liveCallTypedModeProvider.notifier).state = true;
        await tester.pump();

        expect(
          identical(container.read(liveCallControllerProvider), controller),
          isTrue,
        );
        expect(transport.connects, 1);
        expect(transport.closes, 0);
        expect(controller.supportsTypedMessages, isFalse);
        expect(find.byKey(const Key('live-call-keyboard')), findsNothing);
      },
    );

    test(
      'liveCallTypedModeProvider selects direct session without rebuilding an active controller',
      () async {
        final api = WorkerApi(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:8787')),
          () async => 'jwt-token',
        );
        final voiceSettings = LiveCallVoiceSettings(
          InMemoryLiveCallVoiceStore(),
        );
        await voiceSettings.load();
        final container = ProviderContainer(
          overrides: [
            workerApiProvider.overrideWith((ref) => api),
            liveCallTransportModeProvider.overrideWith((ref) => 'server'),
            liveCallVoiceSettingsProvider.overrideWith((ref) => voiceSettings),
            liveCallHapticsPreferenceProvider.overrideWith(
              (ref) => InMemoryLiveCallHapticsPreference(),
            ),
          ],
        );
        addTearDown(() async {
          await pumpEventQueue();
          container.dispose();
        });

        final firstController = container.read(liveCallControllerProvider);
        expect(container.read(liveCallTypedModeProvider), isFalse);

        // Default transport factory on server mode produces the audio-only relay.
        final defaultTransport =
            firstController.debugTransportFactory() as ServerLiveCallTransport;
        expect(defaultTransport.useRelay, isTrue);
        expect(defaultTransport.supportsTypedMessages, isFalse);

        // Toggling liveCallTypedModeProvider never recreates LiveCallController.
        container.read(liveCallTypedModeProvider.notifier).state = true;
        final sameController = container.read(liveCallControllerProvider);
        expect(identical(sameController, firstController), isTrue);

        // Next call from the same controller resolves the direct Gemini session.
        final typedTransport =
            sameController.debugTransportFactory() as ServerLiveCallTransport;
        expect(typedTransport.useRelay, isFalse);
        expect(typedTransport.supportsTypedMessages, isTrue);
      },
    );

    testWidgets(
      'opening composer and typing without sending does not interrupt playback',
      (tester) async {
        controller = buildController(supportsTyped: true);
        await pumpCallScreen(tester);
        expect(controller.isActive, isTrue);

        transport.emit(
          LiveCallAudio(Uint8List.fromList([1, 2, 3, 4]), turnId: 0),
        );
        transport.emit(const LiveCallModelSpeech('Be still and know.'));
        await tester.pump();
        expect(controller.speaking, isTrue);

        // Controls auto-hide while speaking; tap the call screen to wake them.
        await tester.tapAt(const Offset(206, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await tester.tap(find.byKey(const Key('live-call-keyboard')));
        await tester.pump();
        await tester.enterText(
          find.byKey(const Key('live-call-composer')),
          'Draft not sent yet',
        );
        await tester.pump();

        expect(controller.speaking, isTrue);
        expect(audio.clears, 0);
        expect(transport.interrupts, isEmpty);
        expect(transport.texts, isEmpty);
      },
    );

    testWidgets(
      'SettingsScreen exposes pre-call typed mode switch when Live Call is enabled',
      (tester) async {
        controller = buildController(supportsTyped: false);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              workerApiProvider.overrideWith((ref) => null),
              liveCallEnabledProvider.overrideWith((ref) => true),
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(home: Scaffold(body: SettingsScreen())),
          ),
        );
        await tester.pump();

        final switchFinder = find.byKey(const Key('settings-live-call-typing'));
        expect(switchFinder, findsOneWidget);
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        await tester.tap(switchFinder);
        await tester.pump();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

        final container = ProviderScope.containerOf(
          tester.element(switchFinder),
        );
        expect(container.read(liveCallTypedModeProvider), isTrue);
      },
    );
  });
}
