import 'dart:convert';
import 'dart:typed_data';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_relay_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_setup.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:christian_companion_app/features/settings_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride, kDebugMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';

const bool _liveCallEnv = bool.fromEnvironment('LIVE_CALL');
const String _liveCallTransportEnv = String.fromEnvironment(
  'LIVE_CALL_TRANSPORT',
  defaultValue: 'server',
);

class _StubSessionAdapter implements HttpClientAdapter {
  RequestOptions? lastOptions;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    return ResponseBody.fromString(
      jsonEncode({
        'token': 'ephemeral-token',
        'model': 'gemini-2.5-flash-native-audio-preview-12-2025',
        'newSessionExpireTime': '2030-01-01T00:01:00Z',
        'expireTime': '2030-01-01T00:05:00Z',
        'activityDetection': 'manual',
        'voice': 'Sulafat',
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  group('resolveLiveCallEnabled release gate', () {
    test('defaults off when LIVE_CALL flag is false in debug and release', () {
      for (final debugMode in [true, false]) {
        for (final mode in ['server', 'session', 'relay', 'firebase']) {
          expect(
            resolveLiveCallEnabled(
              flagEnabled: false,
              transportMode: mode,
              debugMode: debugMode,
              isWeb: false,
              platform: TargetPlatform.android,
            ),
            isFalse,
            reason: 'debugMode=$debugMode mode=$mode should stay off by default',
          );
        }
      }
    });

    test(
      'enables server, session, and relay modes on supported Android release builds when LIVE_CALL is true',
      () {
        for (final mode in ['server', 'session', 'relay']) {
          expect(
            resolveLiveCallEnabled(
              flagEnabled: true,
              transportMode: mode,
              debugMode: false,
              isWeb: false,
              platform: TargetPlatform.android,
            ),
            isTrue,
            reason: 'Android release should allow $mode when LIVE_CALL=true',
          );
        }
      },
    );

    test('keeps legacy Firebase prototype debug-only', () {
      expect(
        resolveLiveCallEnabled(
          flagEnabled: true,
          transportMode: 'firebase',
          debugMode: false,
          isWeb: false,
          platform: TargetPlatform.android,
        ),
        isFalse,
      );
      expect(
        resolveLiveCallEnabled(
          flagEnabled: true,
          transportMode: 'firebase',
          debugMode: true,
          isWeb: false,
          platform: TargetPlatform.android,
        ),
        isTrue,
      );
    });

    test(
      'allows iOS Worker calls and keeps unsupported platforms and modes closed',
      () {
        for (final mode in ['server', 'session', 'relay', 'firebase']) {
          expect(
            resolveLiveCallEnabled(
              flagEnabled: true,
              transportMode: mode,
              debugMode: true,
              isWeb: false,
              platform: TargetPlatform.iOS,
            ),
            mode != 'firebase',
          );
        }
        for (final platform in [
          TargetPlatform.macOS,
          TargetPlatform.linux,
          TargetPlatform.windows,
          TargetPlatform.fuchsia,
        ]) {
          expect(
            resolveLiveCallEnabled(
              flagEnabled: true,
              transportMode: 'server',
              debugMode: false,
              isWeb: false,
              platform: platform,
            ),
            isFalse,
            reason: '${platform.name} should not enable Live Talk',
          );
        }
        expect(
          resolveLiveCallEnabled(
            flagEnabled: true,
            transportMode: 'server',
            debugMode: false,
            isWeb: true,
            platform: TargetPlatform.android,
          ),
          isFalse,
        );
        expect(
          resolveLiveCallEnabled(
            flagEnabled: true,
            transportMode: 'unknown',
            debugMode: false,
            isWeb: false,
            platform: TargetPlatform.android,
          ),
          isFalse,
        );
      },
    );
  });

  group('liveCallEnabledProvider & platform checks', () {
    test('provider follows compile-time LIVE_CALL define and platform check', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final androidContainer = ProviderContainer();
      addTearDown(androidContainer.dispose);
      final expectedAndroid =
          _liveCallEnv &&
          (_liveCallTransportEnv != 'firebase' || kDebugMode) &&
          const {
            'server',
            'session',
            'relay',
            'firebase',
          }.contains(_liveCallTransportEnv);
      expect(androidContainer.read(liveCallEnabledProvider), expectedAndroid);

      for (final mode in ['server', 'session', 'relay']) {
        final modeContainer = ProviderContainer(
          overrides: [liveCallTransportModeProvider.overrideWith((ref) => mode)],
        );
        addTearDown(modeContainer.dispose);
        expect(modeContainer.read(liveCallEnabledProvider), _liveCallEnv);
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final iosContainer = ProviderContainer();
      addTearDown(iosContainer.dispose);
      final iosMode = const bool.hasEnvironment('LIVE_CALL_TRANSPORT')
          ? _liveCallTransportEnv
          : 'session';
      expect(iosContainer.read(liveCallTransportModeProvider), iosMode);
      expect(
        iosContainer.read(liveCallEnabledProvider),
        _liveCallEnv && const {'server', 'session', 'relay'}.contains(iosMode),
      );
    });

    test(
      'LiveCallSetup allows Android and iOS and avoids App Check on server mode',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        expect(LiveCallSetup.platformProblem, isNull);

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(LiveCallSetup.platformProblem, isNull);

        await LiveCallSetup.activate();
        if (_liveCallEnv && _liveCallTransportEnv == 'firebase') {
          expect(LiveCallSetup.problem, isNotNull);
        } else {
          expect(LiveCallSetup.problem, isNull);
        }
      },
    );

    test(
      'LiveCallController prepare gate blocks unsupported platforms and allows iOS',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final unsupportedTransport = FakeLiveCallTransport();
        final unsupportedController = LiveCallController(
          serverOwnedTransport: true,
          transportFactory: () => unsupportedTransport,
          microphone: FakeLiveCallMicrophone(),
          audio: FakeLiveCallAudioSink(),
          prepare: () async => LiveCallSetup.platformProblem,
        );
        addTearDown(unsupportedController.dispose);

        await unsupportedController.start();
        expect(unsupportedController.status, LiveCallStatus.failed);
        expect(unsupportedController.message, contains('macOS'));
        expect(unsupportedTransport.connects, 0);

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final iosTransport = FakeLiveCallTransport();
        final iosController = LiveCallController(
          serverOwnedTransport: true,
          transportFactory: () => iosTransport,
          microphone: FakeLiveCallMicrophone(),
          audio: FakeLiveCallAudioSink(),
          prepare: () async => LiveCallSetup.platformProblem,
        );
        addTearDown(iosController.dispose);

        await iosController.start();
        expect(iosController.status, LiveCallStatus.active);
        expect(iosTransport.connects, 1);
        await iosController.end();
      },
    );
  });

  group('Release-mode transport, auth, and endpoint behavior', () {
    test(
      'createLiveCallTransport allows server relay and direct session in release, blocks firebase',
      () {
        final api = WorkerApi(
          Dio(
            BaseOptions(
              baseUrl: 'https://christian-companion-api.habitpause.workers.dev',
            ),
          ),
          () async => 'firebase-id-token',
        );

        final relayBacked = createLiveCallTransport(
          mode: 'server',
          model: 'gemini-2.5-flash-native-audio-preview-12-2025',
          voiceName: 'Sulafat',
          api: api,
          debugMode: false,
        );
        expect(relayBacked, isA<ServerLiveCallTransport>());
        final relayServer = relayBacked as ServerLiveCallTransport;
        expect(relayServer.useRelay, isTrue);
        expect(relayServer.supportsTypedMessages, isFalse);

        final directSession = createLiveCallTransport(
          mode: 'session',
          model: 'gemini-2.5-flash-native-audio-preview-12-2025',
          voiceName: 'Sulafat',
          api: api,
          debugMode: false,
        );
        expect(directSession, isA<ServerLiveCallTransport>());
        final sessionServer = directSession as ServerLiveCallTransport;
        expect(sessionServer.useRelay, isFalse);
        expect(sessionServer.supportsTypedMessages, isTrue);

        final explicitRelay = createLiveCallTransport(
          mode: 'relay',
          model: 'gemini-2.5-flash-native-audio-preview-12-2025',
          voiceName: 'Sulafat',
          api: api,
          debugMode: false,
        );
        expect(explicitRelay, isA<LiveCallRelayTransport>());
        expect(explicitRelay.supportsTypedMessages, isFalse);

        expect(
          () => createLiveCallTransport(
            mode: 'firebase',
            model: 'gemini-2.5-flash-native-audio-preview-12-2025',
            voiceName: 'Sulafat',
            api: null,
            debugMode: false,
          ),
          throwsA(
            isA<LiveCallException>().having(
              (e) => e.failure,
              'failure',
              LiveCallFailure.configuration,
            ),
          ),
        );

        expect(
          createLiveCallTransport(
            mode: 'firebase',
            model: 'gemini-2.5-flash-native-audio-preview-12-2025',
            voiceName: 'Sulafat',
            api: null,
            debugMode: true,
          ),
          isA<FirebaseLiveCallTransport>(),
        );
      },
    );

    test(
      'production Worker endpoint and Firebase Bearer auth remain intact for relay and session',
      () async {
        expect(
          workerBaseUrl,
          'https://christian-companion-api.habitpause.workers.dev',
        );
        final prodApi = WorkerApi(
          WorkerApi.createClient(),
          () async => 'firebase-jwt-prod',
        );
        expect(prodApi.hasRelayUrl, isTrue);
        expect(
          prodApi.liveCallRelayUri(voice: 'Sulafat').toString(),
          'wss://christian-companion-api.habitpause.workers.dev/v1/live-call/relay?voice=Sulafat',
        );
        final headers = await prodApi.liveCallRelayHeaders();
        expect(headers['Authorization'], 'Bearer firebase-jwt-prod');

        final unauthenticated = WorkerApi(
          WorkerApi.createClient(),
          () async => '',
        );
        await expectLater(
          unauthenticated.liveCallRelayHeaders(),
          throwsStateError,
        );

        // Verify POST /v1/live-call/session carries Firebase Bearer authorization
        // against the production base URL.
        final adapter = _StubSessionAdapter();
        final sessionDio = WorkerApi.createClient()..httpClientAdapter = adapter;
        final sessionApi = WorkerApi(
          sessionDio,
          () async => 'firebase-jwt-session',
        );
        final session = await sessionApi.createLiveCallSession(
          requestManualActivity: true,
          voice: 'Sulafat',
        );
        expect(
          adapter.lastOptions?.uri.toString(),
          'https://christian-companion-api.habitpause.workers.dev/v1/live-call/session?activityDetection=manual&voice=Sulafat',
        );
        expect(
          adapter.lastOptions?.headers['Authorization'],
          'Bearer firebase-jwt-session',
        );
        expect(session.manualActivity, isTrue);
        expect(session.voice, 'Sulafat');
      },
    );

    test(
      'liveCallControllerProvider serves spoken relay by default and direct typed session when enabled',
      () async {
        final api = WorkerApi(
          Dio(
            BaseOptions(
              baseUrl: 'https://christian-companion-api.habitpause.workers.dev',
            ),
          ),
          () async => 'firebase-jwt',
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

        final controller = container.read(liveCallControllerProvider);
        final spokenTransport =
            controller.debugTransportFactory() as ServerLiveCallTransport;
        expect(spokenTransport.useRelay, isTrue);
        expect(spokenTransport.supportsTypedMessages, isFalse);

        container.read(liveCallTypedModeProvider.notifier).state = true;
        final typedTransport =
            controller.debugTransportFactory() as ServerLiveCallTransport;
        expect(typedTransport.useRelay, isFalse);
        expect(typedTransport.supportsTypedMessages, isTrue);
      },
    );
  });

  group('UI visibility gated by release gate resolution', () {
    Future<void> pumpHome(
      WidgetTester tester, {
      required bool enabled,
      required LiveCallController controller,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey('home-$enabled'),
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => enabled),
            liveCallControllerProvider.overrideWith((ref) => controller),
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(completed: true),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
          ],
          child: const CompanionApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'hides Live Talk entry points when release gate resolves false',
      (tester) async {
        final controller = LiveCallController(
          transportFactory: () => FakeLiveCallTransport(),
          microphone: FakeLiveCallMicrophone(),
          audio: FakeLiveCallAudioSink(),
        );
        addTearDown(controller.dispose);

        final gateEnabled = resolveLiveCallEnabled(
          flagEnabled: false,
          transportMode: 'server',
          debugMode: false,
          platform: TargetPlatform.android,
        );
        await pumpHome(tester, enabled: gateEnabled, controller: controller);

        expect(find.byTooltip('Start voice conversation'), findsNothing);
        expect(find.byTooltip('Send message'), findsOneWidget);

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('settings-disabled'),
            overrides: [
              workerApiProvider.overrideWith((ref) => null),
              liveCallEnabledProvider.overrideWith((ref) => gateEnabled),
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(home: Scaffold(body: SettingsScreen())),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('settings-voice')), findsNothing);
        expect(find.byKey(const Key('settings-live-call-typing')), findsNothing);
      },
    );

    testWidgets(
      'shows Live Talk and typed session switch when Android release gate resolves true',
      (tester) async {
        final controller = LiveCallController(
          transportFactory: () => FakeLiveCallTransport(),
          microphone: FakeLiveCallMicrophone(),
          audio: FakeLiveCallAudioSink(),
        );
        addTearDown(controller.dispose);

        final gateEnabled = resolveLiveCallEnabled(
          flagEnabled: true,
          transportMode: 'server',
          debugMode: false,
          platform: TargetPlatform.android,
        );
        expect(gateEnabled, isTrue);
        await pumpHome(tester, enabled: gateEnabled, controller: controller);

        expect(find.byTooltip('Start voice conversation'), findsOneWidget);

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('settings-enabled'),
            overrides: [
              workerApiProvider.overrideWith((ref) => null),
              liveCallEnabledProvider.overrideWith((ref) => gateEnabled),
              liveCallTransportModeProvider.overrideWith((ref) => 'server'),
              liveCallControllerProvider.overrideWith((ref) => controller),
            ],
            child: const MaterialApp(home: Scaffold(body: SettingsScreen())),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('settings-voice')), findsOneWidget);
        expect(
          find.byKey(const Key('settings-live-call-typing')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('settings-live-call-typing')));
        await tester.pump();
        final container = ProviderScope.containerOf(
          tester.element(find.byKey(const Key('settings-live-call-typing'))),
        );
        expect(container.read(liveCallTypedModeProvider), isTrue);

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('call-screen-enabled'),
            overrides: [
              liveCallControllerProvider.overrideWith((ref) => controller),
              liveCallTransportModeProvider.overrideWith((ref) => 'server'),
            ],
            child: const MaterialApp(home: LiveCallScreen(autoStart: false)),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('live-call-typed-mode')), findsOneWidget);
      },
    );
  });
}
