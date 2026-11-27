import 'dart:io';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/chat_suggestions.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice.dart';
import 'package:christian_companion_app/core/live_call/live_call_voice_preview.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_audio_controller.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_story_flow.dart';
import 'package:christian_companion_app/features/onboarding/onboarding_tokens.dart';
import 'package:christian_companion_app/features/onboarding/scene_ready.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/audio_fakes.dart';
import 'support/fakes.dart';

class _FakeVoicePreviewSource implements VoicePreviewSource {
  _FakeVoicePreviewSource({this.available = true});

  final bool available;
  final List<String> played = [];
  int stops = 0;

  @override
  Future<bool> has(String voiceId) async =>
      available && voiceId == defaultLiveCallVoiceId;

  @override
  Future<void> play(String voiceId, {void Function()? onDone}) async {
    played.add(voiceId);
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class _Harness {
  _Harness(
    this.onboarding,
    this.preferences,
    this.narrationPlayer,
    this.voicePreview,
    this.snapshotStore,
  );

  final InMemoryOnboardingStore onboarding;
  final InMemoryOnboardingPreferencesStore preferences;
  final FakeNarrationPlayer narrationPlayer;
  final _FakeVoicePreviewSource voicePreview;
  final InMemoryStarterSnapshotStore snapshotStore;
}

Future<_Harness> _pumpApp(
  WidgetTester tester, {
  InMemoryOnboardingStore? onboarding,
  InMemoryOnboardingPreferencesStore? preferences,
  WorkerApi? api,
  FakeVoiceNoteRecorder? recorder,
  bool reduceMotion = false,
  bool liveCall = false,
  bool narrationAvailable = true,
  bool voicePreviewAvailable = true,
  Brightness brightness = Brightness.light,
}) async {
  final onboardingStore = onboarding ?? InMemoryOnboardingStore();
  final preferencesStore = preferences ?? InMemoryOnboardingPreferencesStore();
  final narrationPlayer = FakeNarrationPlayer();
  final voicePreview = _FakeVoicePreviewSource(
    available: voicePreviewAvailable,
  );
  final snapshotStore = InMemoryStarterSnapshotStore();
  final fakeRecorder = recorder ?? FakeVoiceNoteRecorder();
  if (reduceMotion) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        onboardingStoreProvider.overrideWith((ref) => onboardingStore),
        onboardingPreferencesStoreProvider.overrideWith(
          (ref) => preferencesStore,
        ),
        firstUseNoticeStoreProvider.overrideWith(
          (ref) => InMemoryFirstUseNoticeStore(seen: true),
        ),
        starterSnapshotStoreProvider.overrideWith((ref) => snapshotStore),
        workerApiProvider.overrideWith((ref) => api),
        liveCallEnabledProvider.overrideWith((ref) => liveCall),
        voicePreviewSourceProvider.overrideWith((ref) => voicePreview),
        onboardingNarrationPlayerFactoryProvider.overrideWith(
          (ref) => () => narrationPlayer,
        ),
        onboardingNarrationBundleProvider.overrideWith(
          (ref) => FakeNarrationBundle(available: narrationAvailable),
        ),
        voiceNoteControllerFactoryProvider.overrideWith(
          (ref) => () => VoiceNoteController(
            recorder: fakeRecorder,
            recordingDirectory: () async => _tempDir(tester),
            fileSize: (_) async => 1024,
          ),
        ),
      ],
      child: MediaQuery(
        data: MediaQueryData(platformBrightness: brightness),
        child: MaterialApp(
          theme: CompanionTheme.light(),
          darkTheme: CompanionTheme.dark(),
          themeMode: brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: _OnboardingTestShell(onboardingStore: onboardingStore),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump(const Duration(milliseconds: 350));
  return _Harness(
    onboardingStore,
    preferencesStore,
    narrationPlayer,
    voicePreview,
    snapshotStore,
  );
}

class _OnboardingTestShell extends ConsumerWidget {
  const _OnboardingTestShell({required this.onboardingStore});
  final InMemoryOnboardingStore onboardingStore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = ref.watch(onboardingCompletedProvider);
    if (done.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (done.valueOrNull != true) {
      return OnboardingStoryFlow(
        onDone: () {
          onboardingStore.markCompleted();
          ref.invalidate(onboardingCompletedProvider);
        },
      );
    }
    return const CompanionApp();
  }
}

Directory _tempDir(WidgetTester tester) {
  final dir = Directory.systemTemp.createTempSync('onboarding_test_');
  addTearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  return dir;
}

Future<void> _advance(WidgetTester tester, [int millis = 500]) async {
  await tester.pump();
  await tester.pump(Duration(milliseconds: millis));
}

void main() {
  testWidgets(
    'fresh install opens Welcome muted by default with Continue and Skip intro',
    (tester) async {
      final harness = await _pumpApp(tester);

      expect(find.text('Take a breath. You’re welcome here.'), findsOneWidget);
      expect(
        find.text(
          'A place to ask honest questions, reflect on Scripture, and find '
          'words for prayer.',
        ),
        findsOneWidget,
      );
      expect(find.text('Continue'), findsOneWidget);
      expect(find.text('Skip intro'), findsOneWidget);
      expect(find.byTooltip('Play narration'), findsOneWidget);
      expect(find.byKey(const Key('onboarding-back')), findsNothing);
      expect(harness.narrationPlayer.played, isEmpty);
      expect(find.bySemanticsLabel('Step 1 of 4'), findsOneWidget);
      expect(await harness.onboarding.completed(), isFalse);
      expect(harness.preferences.value, isNull);
    },
  );

  testWidgets(
    'narration starts only when tapped and stops on Back, Skip, and backgrounding',
    (tester) async {
      final harness = await _pumpApp(tester);

      // Start narration explicitly.
      await tester.tap(find.byKey(const Key('onboarding-sound')));
      await _advance(tester, 350);
      expect(harness.narrationPlayer.played, hasLength(1));
      expect(find.byTooltip('Mute narration'), findsOneWidget);

      // Move to step 2; Back should stop narration.
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      expect(find.byKey(const Key('onboarding-back')), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-back')));
      await _advance(tester);
      expect(find.text('Take a breath. You’re welcome here.'), findsOneWidget);
      expect(harness.narrationPlayer.stops, greaterThanOrEqualTo(1));
      expect(find.byTooltip('Play narration'), findsOneWidget);

      // Start narration again, then background the app -> stops narration.
      await tester.tap(find.byKey(const Key('onboarding-sound')));
      await _advance(tester, 350);
      final stopsBeforePause = harness.narrationPlayer.stops;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _advance(tester, 100);
      expect(harness.narrationPlayer.stops, greaterThan(stopsBeforePause));
      expect(find.byTooltip('Play narration'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _advance(tester, 100);

      // Start narration and tap Skip -> stops narration and reaches Home with
      // zero preference saves or network calls.
      await tester.tap(find.byKey(const Key('onboarding-sound')));
      await _advance(tester, 350);
      final stopsBeforeSkip = harness.narrationPlayer.stops;
      await tester.tap(find.byKey(const Key('onboarding-welcome-skip')));
      await _advance(tester, 400);
      expect(harness.narrationPlayer.stops, greaterThan(stopsBeforeSkip));
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(await harness.onboarding.completed(), isTrue);
      expect(harness.preferences.saves, 0);
    },
  );

  testWidgets(
    'intent choices are optional and reversible; live call hides when off and '
    'shows Sulafat preview when on without starting the mic',
    (tester) async {
      final recorder = FakeVoiceNoteRecorder();
      final api = FakeWorkerApi();

      // Live Call OFF -> 4 steps total.
      await _pumpApp(tester, api: api, recorder: recorder, liveCall: false);
      expect(find.bySemanticsLabel('Step 1 of 4'), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);

      expect(find.text('What brings you here?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('intent-prayer')));
      await _advance(tester, 200);
      expect(
        find.descendant(
          of: find.byKey(const Key('intent-prayer')),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
      // Reversible: tap again to unselect, then continue with nothing selected.
      await tester.tap(find.byKey(const Key('intent-prayer')));
      await _advance(tester, 200);
      expect(
        find.descendant(
          of: find.byKey(const Key('intent-prayer')),
          matching: find.byIcon(Icons.check),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);

      expect(find.text('Try it your way.'), findsOneWidget);
      expect(find.textContaining('Prayer Journal'), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      expect(
        find.text('Talk when typing feels like too much.'),
        findsNothing,
      );
      expect(find.text('Start wherever you are.'), findsOneWidget);
    },
  );

  testWidgets(
    'live call step appears when enabled with Sulafat preview without starting mic, '
    'and optional starter draft populates Home composer without sending',
    (tester) async {
      final recorder = FakeVoiceNoteRecorder();
      final api = FakeWorkerApi();

      // Live Call ON -> 5 steps total + Sulafat preview, mic never starts.
      final harness = await _pumpApp(
        tester,
        api: api,
        recorder: recorder,
        liveCall: true,
      );
      expect(find.bySemanticsLabel('Step 1 of 5'), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      await tester.tap(find.byKey(const Key('intent-faith')));
      await _advance(tester, 200);
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);

      expect(
        find.text('Talk when typing feels like too much.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('onboarding-sulafat-preview')));
      await _advance(tester, 100);
      expect(harness.voicePreview.played, [defaultLiveCallVoiceId]);
      expect(recorder.startCalls, 0);

      // Continue stops preview and reaches Ready to begin.
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      expect(harness.voicePreview.stops, greaterThanOrEqualTo(1));
      expect(find.text('Start wherever you are.'), findsOneWidget);

      // Select optional draft starter -> placed in composer without sending.
      await tester.tap(find.byKey(const Key('onboarding-draft-0')));
      await _advance(tester, 100);
      await tester.tap(find.byKey(const Key('onboarding-open-companion')));
      await _advance(tester, 900);
      await _advance(tester, 400);

      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, onboardingStarterDrafts.first);
      expect(api.chatCalls, 0, reason: 'starter is never auto-sent');
      expect(harness.preferences.value?.intents, ['faith']);
      expect(await harness.onboarding.completed(), isTrue);
    },
  );

  testWidgets('skipping signed-in onboarding makes zero network requests', (
    tester,
  ) async {
    final api = FakeWorkerApi();
    final harness = await _pumpApp(tester, api: api, liveCall: true);
    await tester.tap(find.byKey(const Key('onboarding-skip')));
    await _advance(tester, 400);

    expect(find.byKey(const Key('home-greeting')), findsOneWidget);
    expect(await harness.onboarding.completed(), isTrue);
    expect(api.savedProfiles, isEmpty);
    expect(harness.preferences.saves, 0);
  });

  testWidgets('returning users and legacy upgrades skip onboarding', (
    tester,
  ) async {
    final harness = await _pumpApp(
      tester,
      onboarding: InMemoryOnboardingStore(completed: true),
    );
    expect(find.byKey(const Key('home-greeting')), findsOneWidget);
    expect(find.text('Take a breath. You’re welcome here.'), findsNothing);
    expect(harness.onboarding.marked, isFalse);

    final dir = _tempDir(tester);
    File('${dir.path}/first_use_notice_seen').writeAsStringSync('seen');
    final fileStore = FileOnboardingStore(directory: () async => dir);
    expect(await fileStore.completed(), isTrue);
    expect(File('${dir.path}/onboarding_complete').existsSync(), isTrue);
  });

  testWidgets('large text, dark mode, reduced motion, and TalkBack stay accessible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final handle = tester.ensureSemantics();
    await _pumpApp(
      tester,
      reduceMotion: true,
      liveCall: true,
      brightness: Brightness.dark,
      narrationAvailable: false,
    );
    expect(tester.takeException(), isNull);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, OnboardingPalette.dark.parchment);
    expect(find.bySemanticsLabel('Step 1 of 5'), findsOneWidget);
    expect(
      find.byTooltip('Narration is not bundled in this build'),
      findsOneWidget,
    );

    for (var i = 0; i < 4; i++) {
      await tester.tap(find.byKey(const Key('onboarding-primary-cta')));
      await _advance(tester);
      expect(tester.takeException(), isNull);
    }
    expect(find.text('Start wherever you are.'), findsOneWidget);

    // Simulated open keyboard never clips or hides the primary action.
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(tester.view.resetViewInsets);
    await _advance(tester, 100);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('onboarding-open-companion')), findsOneWidget);
    handle.dispose();
  });
}
