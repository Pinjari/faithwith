import 'dart:io';

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('voice_flow_'));
  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// Pumps the app with a fake Worker and a recorder double. The injected
  /// recording directory is created synchronously so no awaited platform I/O
  /// runs inside the widget test.
  Future<FakeWorkerApi> pumpVoiceApp(
    WidgetTester tester,
    FakeVoiceNoteRecorder recorder,
  ) async {
    final api = FakeWorkerApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          workerApiProvider.overrideWith((ref) => api),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          voiceNoteControllerFactoryProvider.overrideWith(
            (ref) =>
                () => VoiceNoteController(
                  recorder: recorder,
                  recordingDirectory: () async => root.createTempSync('note_'),
                  fileSize: (_) async => 1024,
                ),
          ),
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
    return api;
  }

  Future<void> startRecording(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Record voice note'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('voice-recording-status')), findsOneWidget);
  }

  Future<void> stopRecording(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Stop recording'));
    await tester.pumpAndSettle();
  }

  testWidgets('a voice note uploads only after an explicit Send', (
    tester,
  ) async {
    final recorder = FakeVoiceNoteRecorder();
    final api = await pumpVoiceApp(tester, recorder);

    // Record: the UI shows elapsed and remaining time.
    await startRecording(tester);
    expect(find.text('Recording 0:00 · 1:00 left'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Recording 0:03 · 0:57 left'), findsOneWidget);
    expect(recorder.startCalls, 1);

    // Stop only stages the note; nothing is uploaded yet.
    await stopRecording(tester);
    expect(api.voiceCalls, 0);
    expect(find.text('Voice note ready'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Discard'), findsOneWidget);

    // Discard throws the recording away without any network call.
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(api.voiceCalls, 0);
    expect(find.text('Voice note ready'), findsNothing);
    expect(root.listSync(), isEmpty);

    // A failed explicit send leaves the recording available to retry.
    await startRecording(tester);
    await stopRecording(tester);
    expect(api.voiceCalls, 0);

    final request = RequestOptions(path: '/v1/voice');
    api.voiceFailure = DioException.badResponse(
      statusCode: 503,
      requestOptions: request,
      response: Response<void>(requestOptions: request, statusCode: 503),
    );
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(api.voiceCalls, 1);
    expect(find.text('Voice note ready'), findsOneWidget);
    expect(File(api.uploadedVoicePaths.single).existsSync(), isTrue);
    expect(find.textContaining('temporarily unavailable'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    api.voiceFailure = null;
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(api.voiceCalls, 2);
    expect(api.uploadedVoicePaths.toSet().single, endsWith('/note.m4a'));
    expect(find.text('Voice note ready'), findsNothing);
    expect(find.text(FakeWorkerApi.voiceTranscript), findsOneWidget);
    expect(find.text(FakeWorkerApi.voiceReply), findsOneWidget);
    expect(root.listSync(), isEmpty);
  });

  testWidgets('recording auto-stops at the cap without uploading', (
    tester,
  ) async {
    final recorder = FakeVoiceNoteRecorder();
    final api = await pumpVoiceApp(tester, recorder);

    await startRecording(tester);
    expect(find.textContaining('Recording 0:00'), findsOneWidget);

    // Past the 60 second cap the controller stops itself and stages the note.
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(api.voiceCalls, 0);
    expect(recorder.stopCalls, 1);
    expect(find.text('Voice note ready'), findsOneWidget);
    expect(find.byKey(const Key('voice-recording-status')), findsNothing);
  });

  testWidgets('leaving the Companion tab stops an active recording', (
    tester,
  ) async {
    final recorder = FakeVoiceNoteRecorder();
    final api = await pumpVoiceApp(tester, recorder);

    await startRecording(tester);
    expect(recorder.startCalls, 1);

    await openMenuItem(tester, 'Prayer Journal');
    expect(recorder.stopCalls, 1);
    expect(api.voiceCalls, 0);

    // The stopped note waits for review when the user returns.
    await tester.tap(find.byKey(const Key('shell-back-home')));
    await tester.pumpAndSettle();
    expect(find.text('Voice note ready'), findsOneWidget);
    expect(api.voiceCalls, 0);
  });
}
