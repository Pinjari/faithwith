// Home, Profile, voice selection and voice-note replay. Widget and unit tests
// with fakes: no network, no audio plugin, no microphone.
import 'dart:io';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_server_transport.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice_preview.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/live_call_fakes.dart';
import 'support/navigation_helpers.dart';

class _FakePlayer implements VoiceNotePlayer {
  final List<String> calls = [];
  Object? playError;
  void Function()? _complete;

  @override
  set onComplete(void Function()? callback) => _complete = callback;

  void finish() => _complete?.call();

  @override
  Future<void> play(String path) async {
    calls.add('play');
    if (playError != null) throw playError!;
  }

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> resume() async => calls.add('resume');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> dispose() async => calls.add('dispose');
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('polish_'));
  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('voice-note replay', () {
    late _FakePlayer player;
    late VoiceNoteController voice;

    Future<void> recordDraft() async {
      player = _FakePlayer();
      voice = VoiceNoteController(
        recorder: FakeVoiceNoteRecorder(),
        recordingDirectory: () async => root.createTempSync('note_'),
        fileSize: (_) async => 1024,
        player: player,
      );
      expect(await voice.start(), isTrue);
      await voice.stop();
      expect(voice.hasPending, isTrue);
    }

    test('play, pause, resume and replay the local draft', () async {
      await recordDraft();
      await voice.togglePlayback();
      expect(voice.playback, VoiceNotePlayback.playing);
      await voice.togglePlayback();
      expect(voice.playback, VoiceNotePlayback.paused);
      await voice.togglePlayback();
      expect(voice.playback, VoiceNotePlayback.playing);
      player.finish();
      expect(voice.playback, VoiceNotePlayback.stopped);
      await voice.replay();
      expect(voice.playback, VoiceNotePlayback.playing);
      expect(player.calls, ['play', 'pause', 'resume', 'stop', 'play']);
      voice.dispose();
    });

    test('playback stops on send, discard and a new recording', () async {
      await recordDraft();
      await voice.togglePlayback();
      await voice.send((_) async {});
      expect(player.calls.last, 'stop');
      expect(voice.playback, VoiceNotePlayback.stopped);

      await recordDraft();
      await voice.togglePlayback();
      await voice.discard();
      expect(player.calls.last, 'stop');

      await recordDraft();
      await voice.togglePlayback();
      await voice.stopPlayback(); // leaving the screen
      expect(player.calls.last, 'stop');
      expect(voice.hasPending, isTrue, reason: 'the draft is kept');
      voice.dispose();
    });

    test('a playback error keeps the draft sendable', () async {
      await recordDraft();
      player.playError = Exception('codec');
      await voice.togglePlayback();
      expect(voice.playback, VoiceNotePlayback.stopped);
      expect(voice.playbackError, isNotNull);
      expect(voice.canSend, isTrue);
      voice.dispose();
    });
  });

  group('Home and Profile', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallMicrophone microphone;
    late LiveCallController controller;
    var signOuts = 0;

    Future<void> pumpApp(
      WidgetTester tester, {
      InMemoryLiveCallVoiceStore? voices,
      VoicePreviewSource? previews,
    }) async {
      transport = FakeLiveCallTransport();
      microphone = FakeLiveCallMicrophone();
      controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: FakeLiveCallAudioSink(),
        connectTimeout: const Duration(seconds: 1),
      );
      signOuts = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            liveCallControllerProvider.overrideWith((ref) => controller),
            liveCallVoiceStoreProvider.overrideWith(
              (ref) => voices ?? InMemoryLiveCallVoiceStore(),
            ),
            voicePreviewSourceProvider.overrideWithValue(
              previews ?? _FakePreviews(),
            ),
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(completed: true),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
          ],
          child: CompanionApp(onSignOut: () async => signOuts++),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Home has no sign-out icon; Profile and Settings are separate', (
      tester,
    ) async {
      await pumpApp(tester);
      expect(find.byIcon(Icons.logout), findsNothing);
      expect(find.byTooltip('Sign out'), findsNothing);
      await openProfile(tester);
      expect(find.byKey(const Key('profile-scroll')), findsOneWidget);
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Preferences'), findsNothing);
      expect(find.text('Privacy'), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('profile-sign-out')));
      await tester.tap(find.byKey(const Key('profile-sign-out')));
      await tester.pumpAndSettle();
      expect(signOuts, 1);

      await openMenuItem(tester, 'Settings');
      expect(find.byKey(const Key('settings-scroll')), findsOneWidget);
      expect(find.text('Preferences'), findsOneWidget);
      expect(find.text('Privacy'), findsOneWidget);
    });

    testWidgets('Home hides oversized Live Call tile; composer Talk starts '
        'one-tap call when no continuity choice exists', (tester) async {
      await pumpApp(tester);
      expect(find.byKey(const Key('live-call-action')), findsNothing);
      final action = find.byKey(const Key('composer-action'));
      expect(action, findsOneWidget);
      expect(tester.getSize(action).height, greaterThanOrEqualTo(44));
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(controller.status, LiveCallStatus.active);
      expect(microphone.starts, 1);
      await controller.end();
    });

    testWidgets('Home fits a small screen with large text', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('composer-action')), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const Key('composer-action'))).bottom,
        lessThanOrEqualTo(640),
      );
    });

    testWidgets('voice picker: the choice persists, and Settings shows the '
        'voice the server applies', (tester) async {
      final voices = InMemoryLiveCallVoiceStore();
      await pumpApp(tester, voices: voices);
      await openMenuItem(tester, 'Settings');
      expect(find.textContaining('Sulafat · Warm'), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('voice-option-Achernar')));
      await tester.pumpAndSettle();
      expect(voices.chosen, isNull, reason: 'selecting is not saving');
      await tester.tap(find.byKey(const Key('voice-save')));
      await tester.pumpAndSettle();
      expect(voices.chosen, 'Achernar');
      expect(find.textContaining('Achernar · Soft'), findsOneWidget);
      // The next call reports what the server applied (it pins Sulafat).
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('settings-voice'))),
      );
      await container
          .read(liveCallVoiceSettingsProvider)
          .recordApplied('Sulafat');
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Calls use Sulafat until the voice service'),
        findsOneWidget,
      );
    });
  });

  group('voice previews (MOCKED samples)', () {
    Future<_FakePreviews> openPicker(
      WidgetTester tester,
      Set<String> bundled,
    ) async {
      final previews = _FakePreviews(bundled);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => FakeWorkerApi()),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
            liveCallEnabledProvider.overrideWith((ref) => true),
            liveCallVoiceStoreProvider.overrideWith(
              (ref) => InMemoryLiveCallVoiceStore(),
            ),
            voicePreviewSourceProvider.overrideWithValue(previews),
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
      await tester.tap(find.byKey(const Key('settings-voice')));
      await tester.pumpAndSettle();
      return previews;
    }

    testWidgets('missing samples show preview as unavailable, never a '
        'substitute voice', (tester) async {
      final previews = await openPicker(tester, const {});
      expect(
        find.textContaining('not available in this build'),
        findsOneWidget,
      );
      final play = tester.widget<TextButton>(
        find.byKey(const Key('voice-preview-Sulafat')),
      );
      expect(play.onPressed, isNull);
      expect(find.text('Unavailable'), findsNWidgets(6));
      expect(previews.played, isEmpty);
      expect(find.text('Sulafat (default)'), findsOneWidget);
    });

    testWidgets('one preview at a time, separate from saving, stopped when '
        'the picker closes', (tester) async {
      final previews = await openPicker(tester, {'Sulafat', 'Achernar'});
      await tester.tap(find.byKey(const Key('voice-preview-Sulafat')));
      await tester.pumpAndSettle();
      expect(previews.played, ['Sulafat']);
      expect(find.byTooltip('Stop Sulafat preview'), findsOneWidget);
      expect(
        find.text('Stop'),
        findsOneWidget,
        reason: 'labeled, not icon-only',
      );
      await tester.tap(find.byKey(const Key('voice-preview-Achernar')));
      await tester.pumpAndSettle();
      expect(previews.played, ['Sulafat', 'Achernar']);
      expect(previews.stops, greaterThanOrEqualTo(1));
      expect(find.byTooltip('Stop Sulafat preview'), findsNothing);
      expect(find.byTooltip('Stop Achernar preview'), findsOneWidget);
      // Unbundled voice stays unavailable.
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('voice-preview-Charon')))
            .onPressed,
        isNull,
      );
      final stopsBefore = previews.stops;
      // Close without saving: playback stops, nothing saved.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(previews.stops, greaterThan(stopsBefore));
      expect(find.textContaining('Sulafat · Warm'), findsOneWidget);
    });
  });

  test('the session request carries the chosen voice and reports what the '
      'Worker applied', () async {
    final api = FakeWorkerApi()..appliedVoice = null;
    String? applied;
    final transport = createLiveCallTransport(
      mode: 'server',
      model: 'm',
      voiceName: 'Sulafat',
      api: api,
      requestedVoice: 'Achernar',
      onVoiceApplied: (voice) => applied = voice,
    ) as ServerLiveCallTransport;
    // Only the session request runs: no socket is opened in a test.
    final first = await transport.sessionFactory();
    expect(first.voice, isNull);
    expect(api.requestedVoices, ['Achernar']);
    expect(applied, defaultLiveCallVoiceId, reason: 'no confirmation: default');

    api.appliedVoice = 'Achernar';
    final second = createLiveCallTransport(
      mode: 'server',
      model: 'm',
      voiceName: 'Sulafat',
      api: api,
      requestedVoice: 'Achernar',
      onVoiceApplied: (voice) => applied = voice,
    ) as ServerLiveCallTransport;
    expect((await second.sessionFactory()).voice, 'Achernar');
    expect(applied, 'Achernar');
  });
}

class _FakePreviews implements VoicePreviewSource {
  _FakePreviews([this.bundled = const {}]);

  final Set<String> bundled;
  final List<String> played = [];
  int stops = 0;

  @override
  Future<bool> has(String voiceId) async => bundled.contains(voiceId);

  @override
  Future<void> play(String voiceId, {void Function()? onDone}) async =>
      played.add(voiceId);

  @override
  Future<void> stop() async => stops++;
}
