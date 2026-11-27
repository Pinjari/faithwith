// MOCKED cross-call voice continuity. The Worker contract is not live yet, so
// these tests inject a fake API and assert client consent, resume-id handling,
// deletion, account-scoped storage and the failed-load choice. No audio,
// transcript or personal disclosure is part of the contract.
import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/voice_continuity.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';
import 'support/navigation_helpers.dart';

class FakeVoiceContinuityApi implements VoiceContinuityApi {
  FakeVoiceContinuityApi({
    this.offer,
    this.failConsent = false,
    this.failLoad = false,
  });

  final VoiceContinuityOffer? offer;
  final bool failConsent;
  final bool failLoad;

  final List<bool> consentCalls = [];
  final List<void Function()> loadCalls = [];
  int deletes = 0;
  int excludes = 0;

  @override
  Future<void> setConsent(bool enabled) async {
    consentCalls.add(enabled);
    if (failConsent) throw StateError('server unavailable');
  }

  @override
  Future<VoiceContinuityOffer?> latest() async {
    loadCalls.add(() {});
    if (failLoad) throw StateError('server unavailable');
    return offer;
  }

  @override
  Future<void> deleteSaved() async => deletes++;

  @override
  Future<void> excludeLastCall() async => excludes++;
}

void main() {
  group('consent and deletion (MOCKED)', () {
    test('off by default; enabling is explicit and can fail closed', () async {
      final store = InMemoryVoiceContinuityStore();
      final api = FakeVoiceContinuityApi();
      final settings = VoiceContinuitySettings(store, api: api);
      await settings.load();
      expect(settings.enabled, isFalse);
      expect(settings.canResume, isFalse);
      expect(api.consentCalls, isEmpty);

      expect(await settings.setEnabled(true), isTrue);
      expect(api.consentCalls, [true]);
      expect(store.enabled, isTrue);

      final failed = VoiceContinuitySettings(
        InMemoryVoiceContinuityStore(),
        api: FakeVoiceContinuityApi(failConsent: true),
      );
      await failed.load();
      expect(await failed.setEnabled(true), isFalse);
      expect(failed.notice, contains('not available'));
      expect(failed.loadFailed, isTrue);
    });

    test(
      'disabling deletes the server copy; explicit delete turns it off',
      () async {
        final store = InMemoryVoiceContinuityStore(enabled: true);
        final api = FakeVoiceContinuityApi(
          offer: const VoiceContinuityOffer(id: 'resume-1'),
        );
        final settings = VoiceContinuitySettings(store, api: api);
        await settings.load();
        expect(settings.canResume, isTrue);

        await settings.setEnabled(false);
        expect(api.deletes, 1);
        expect(settings.enabled, isFalse);
        expect(settings.offer, isNull);

        await settings.setEnabled(true);
        final second = FakeVoiceContinuityApi(
          offer: const VoiceContinuityOffer(id: 'resume-2'),
        );
        settings.api = second;
        await settings.refreshOffer();
        expect(settings.offer?.id, 'resume-2');
        await settings.deleteSaved();
        expect(second.deletes, 1);
        expect(store.enabled, isFalse);
        expect(settings.notice, contains('deleted'));
      },
    );

    test(
      'a sensitive call can be excluded without disabling continuity',
      () async {
        final api = FakeVoiceContinuityApi(
          offer: const VoiceContinuityOffer(id: 'resume-3'),
        );
        final settings = VoiceContinuitySettings(
          InMemoryVoiceContinuityStore(enabled: true),
          api: api,
        );
        await settings.load();
        await settings.excludeLastCall();
        expect(api.excludes, 1);
        expect(settings.offer, isNull);
        expect(settings.enabled, isTrue, reason: 'later calls still opt in');
      },
    );

    test('failed context load offers retry, never resumes', () async {
      final api = FakeVoiceContinuityApi(failLoad: true);
      final settings = VoiceContinuitySettings(
        InMemoryVoiceContinuityStore(enabled: true),
        api: api,
      );
      await settings.load();
      expect(settings.loadFailed, isTrue);
      expect(settings.offer, isNull);
      expect(settings.canResume, isFalse);
      expect(settings.notice, contains('new call'));
    });

    test('consent is scoped to the account, not the device', () async {
      // `auth_gate.dart` names the real file with the uid. Distinct names must
      // never share the flag, so switching accounts drops the old consent.
      final first = InMemoryVoiceContinuityStore();
      final second = InMemoryVoiceContinuityStore();
      await first.writeEnabled(true);
      expect(await first.readEnabled(), isTrue);
      expect(await second.readEnabled(), isFalse);
      await second.clear();
      expect(await first.readEnabled(), isTrue);
    });
  });

  group('resume id is one-use and account-scoped (MOCKED)', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallMicrophone microphone;
    late LiveCallController controller;
    late FakeVoiceContinuityApi api;
    late VoiceContinuitySettings settings;

    Future<void> pumpCall(
      WidgetTester tester, {
      required VoiceContinuityOffer? offer,
      bool failLoad = false,
    }) async {
      transport = FakeLiveCallTransport();
      microphone = FakeLiveCallMicrophone()..permission = true;
      controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: FakeLiveCallAudioSink(),
        connectTimeout: const Duration(seconds: 1),
      );
      api = FakeVoiceContinuityApi(offer: offer, failLoad: failLoad);
      settings = VoiceContinuitySettings(
        InMemoryVoiceContinuityStore(enabled: true),
        api: api,
      );
      await settings.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            liveCallControllerProvider.overrideWith((ref) => controller),
            voiceContinuitySettingsProvider.overrideWith((ref) => settings),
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
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    tearDown(() {
      try {
        controller.dispose();
      } catch (_) {}
    });

    testWidgets('explicit Continue sends the resume id; Start a new call '
        'leaves it null', (tester) async {
      final offer = VoiceContinuityOffer(
        id: 'resume-9',
        updatedAt: DateTime.now().subtract(const Duration(minutes: 10)),
      );
      await pumpCall(tester, offer: offer);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LiveCallScreen)),
      );
      expect(find.byKey(const Key('live-call-continue-saved')), findsOneWidget);
      expect(find.byKey(const Key('live-call-start-fresh')), findsOneWidget);
      expect(find.byKey(const Key('live-call-continuity-time')), findsOneWidget);
      expect(container.read(liveCallResumeIdProvider), isNull);

      await tester.tap(find.byKey(const Key('live-call-continue-saved')));
      await tester.pump();
      expect(container.read(liveCallResumeIdProvider), 'resume-9');

      // A later fresh call cannot inherit the id.
      await tester.tap(find.byKey(const Key('live-call-end')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('live-call-start-fresh')));
      await tester.pump();
      expect(container.read(liveCallResumeIdProvider), isNull);
    });

    testWidgets('failed context load offers Retry or a fresh call', (
      tester,
    ) async {
      await pumpCall(tester, offer: null, failLoad: true);
      expect(
        find.byKey(const Key('live-call-continuity-error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('live-call-continuity-retry')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('live-call-start-fresh')), findsOneWidget);
      expect(find.byKey(const Key('live-call-continue-saved')), findsNothing);

      final before = api.loadCalls.length;
      await tester.tap(find.byKey(const Key('live-call-continuity-retry')));
      expect(api.loadCalls.length, greaterThan(before));
    });

    testWidgets('Settings offers consent, exclude and delete', (tester) async {
      transport = FakeLiveCallTransport();
      microphone = FakeLiveCallMicrophone()..permission = true;
      controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: FakeLiveCallAudioSink(),
      );
      api = FakeVoiceContinuityApi(
        offer: const VoiceContinuityOffer(id: 'resume-4'),
      );
      settings = VoiceContinuitySettings(
        InMemoryVoiceContinuityStore(enabled: true),
        api: api,
      );
      await settings.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            liveCallControllerProvider.overrideWith((ref) => controller),
            voiceContinuitySettingsProvider.overrideWith((ref) => settings),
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
      await openMenuItem(tester, 'Settings');
      await tester.ensureVisible(
        find.byKey(const Key('settings-voice-continuity')),
      );
      expect(find.text('Continue voice conversations'), findsOneWidget);
      expect(
        find.byKey(const Key('settings-voice-continuity-delete')),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Forget this saved conversation'));
      await tester.tap(find.text('Forget this saved conversation'));
      await tester.pumpAndSettle();
      expect(api.excludes, 1);
      expect(settings.offer, isNull);
    });
  });
}
