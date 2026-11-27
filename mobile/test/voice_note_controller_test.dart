import 'dart:io';

import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('voice_note_test_'));

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  VoiceNoteController build({
    FakeVoiceNoteRecorder? recorder,
    ManualTickScheduler? scheduler,
    Future<int> Function(String path)? fileSize,
    Duration maxDuration = voiceNoteMaxDuration,
  }) => VoiceNoteController(
    recorder: recorder ?? FakeVoiceNoteRecorder(),
    // Synchronous creation keeps the controller free of awaited platform
    // I/O in widget tests; cleanup deletes only the child directory.
    recordingDirectory: () async => root.createTempSync('note_'),
    fileSize: fileSize,
    maxDuration: maxDuration,
    scheduler: (scheduler ?? ManualTickScheduler()).call,
  );

  test(
    'records, auto-stops at the cap, and waits for an explicit send',
    () async {
      final recorder = FakeVoiceNoteRecorder();
      final scheduler = ManualTickScheduler();
      final controller = build(recorder: recorder, scheduler: scheduler);
      addTearDown(controller.dispose);

      expect(await controller.start(), isTrue);
      expect(controller.status, VoiceNoteStatus.recording);
      expect(recorder.startedPath, endsWith('/note.m4a'));
      expect(controller.elapsedLabel, '0:00');
      expect(controller.remainingLabel, '1:00');

      scheduler.tick(59);
      expect(controller.elapsed, const Duration(seconds: 59));
      expect(controller.remainingLabel, '0:01');
      expect(controller.isRecording, isTrue);
      expect(scheduler.hasActiveTimer, isTrue);

      // The 60th tick hits the cap and stops without uploading anything.
      scheduler.tick();
      await pumpEventQueue();
      expect(controller.status, VoiceNoteStatus.pending);
      expect(controller.hasPending, isTrue);
      expect(controller.canSend, isTrue);
      expect(recorder.stopCalls, 1);
      expect(scheduler.hasActiveTimer, isFalse);
      expect(File(controller.pendingPath!).existsSync(), isTrue);

      var uploads = 0;
      String? uploadedPath;
      await controller.send((path) async {
        uploads++;
        uploadedPath = path;
      });

      expect(uploads, 1);
      expect(uploadedPath, endsWith('/note.m4a'));
      expect(controller.status, VoiceNoteStatus.idle);
      expect(controller.pendingPath, isNull);
      expect(File(uploadedPath!).existsSync(), isFalse);
      expect(root.listSync(), isEmpty);
    },
  );

  test('stopping never uploads on its own', () async {
    final recorder = FakeVoiceNoteRecorder();
    final scheduler = ManualTickScheduler();
    final controller = build(recorder: recorder, scheduler: scheduler);
    addTearDown(controller.dispose);

    expect(await controller.start(), isTrue);
    scheduler.tick(2);
    await controller.stop();
    await pumpEventQueue();

    expect(controller.status, VoiceNoteStatus.pending);
    expect(recorder.stopCalls, 1);
    expect(File(controller.pendingPath!).existsSync(), isTrue);

    // No upload callback exists until the user asks for one.
    expect(controller.status, isNot(VoiceNoteStatus.uploading));
    expect(root.listSync(), hasLength(1));
  });

  test('discard deletes the temp file and never uploads', () async {
    final controller = build();
    addTearDown(controller.dispose);

    expect(await controller.start(), isTrue);
    await controller.stop();
    final path = controller.pendingPath!;
    expect(File(path).existsSync(), isTrue);

    await controller.discard();

    expect(controller.status, VoiceNoteStatus.idle);
    expect(controller.errorMessage, isNull);
    expect(File(path).existsSync(), isFalse);
    expect(root.listSync(), isEmpty);
  });

  test('a failing stop never throws and still cleans up temp files', () async {
    final recorder = FakeVoiceNoteRecorder(stopError: StateError('boom'));
    final controller = build(recorder: recorder);
    addTearDown(controller.dispose);

    expect(await controller.start(), isTrue);
    await controller.stop();

    expect(controller.status, VoiceNoteStatus.idle);
    expect(controller.hasPending, isFalse);
    expect(controller.errorMessage, isNotNull);
    expect(root.listSync(), isEmpty);
  });

  test(
    'dispose while recording stops the recorder and deletes temp files',
    () async {
      final recorder = FakeVoiceNoteRecorder();
      final scheduler = ManualTickScheduler();
      final controller = build(recorder: recorder, scheduler: scheduler);

      expect(await controller.start(), isTrue);
      final path = recorder.startedPath!;
      expect(File(path).existsSync(), isTrue);

      controller.dispose();
      await pumpEventQueue();

      expect(recorder.stopCalls, 1);
      expect(recorder.disposeCalls, 1);
      expect(File(path).existsSync(), isFalse);
      expect(root.listSync(), isEmpty);
      expect(scheduler.hasActiveTimer, isFalse);
    },
  );

  test(
    'oversized recordings are rejected before upload and cleaned up',
    () async {
      final controller = build(fileSize: (_) async => voiceNoteMaxBytes + 1);
      addTearDown(controller.dispose);

      expect(await controller.start(), isTrue);
      await controller.stop();

      expect(controller.status, VoiceNoteStatus.idle);
      expect(controller.errorMessage, 'Voice notes must be under 5 MB.');
      expect(root.listSync(), isEmpty);
    },
  );

  test('a failed upload keeps the note pending for a retry', () async {
    final controller = build();
    addTearDown(controller.dispose);

    expect(await controller.start(), isTrue);
    await controller.stop();
    expect(controller.status, VoiceNoteStatus.pending);

    await expectLater(
      controller.send((_) async => throw StateError('offline')),
      throwsA(isA<StateError>()),
    );
    expect(controller.status, VoiceNoteStatus.pending);
    expect(File(controller.pendingPath!).existsSync(), isTrue);

    await controller.send((_) async {});
    expect(controller.status, VoiceNoteStatus.idle);
    expect(root.listSync(), isEmpty);
  });

  test('denied microphone permission leaves the controller idle', () async {
    final recorder = FakeVoiceNoteRecorder(permitted: false);
    final controller = build(recorder: recorder);
    addTearDown(controller.dispose);

    expect(await controller.start(), isFalse);
    expect(controller.status, VoiceNoteStatus.idle);
    expect(controller.errorMessage, contains('microphone'));
    expect(recorder.startCalls, 0);
    expect(root.listSync(), isEmpty);
  });

  test('a recorder that will not start leaves no temp files behind', () async {
    final recorder = FakeVoiceNoteRecorder(
      startError: StateError('microphone busy'),
    );
    final controller = build(recorder: recorder);
    addTearDown(controller.dispose);

    expect(await controller.start(), isFalse);
    expect(controller.status, VoiceNoteStatus.idle);
    expect(controller.errorMessage, isNotNull);
    expect(root.listSync(), isEmpty);
  });
}
