import 'dart:io';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_call_fakes.dart';

class _FakeHaptics implements LiveCallHaptics {
  _FakeHaptics({this.available = true});

  bool available;
  int cues = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<void> cue() async => cues++;
}

class _Stopwatch extends Stopwatch {
  int now = 0;

  @override
  int get elapsedMilliseconds => now;
}

void main() {
  group('policy', () {
    test('one start cue per audible turn, never from a queued chunk', () {
      final policy = LiveCallHapticsPolicy();
      // Nothing has become audible yet.
      expect(policy.progress(0, 60000), isNull);

      policy.beginTurn(100);
      expect(policy.audibleStart(100), LiveCallHapticCue.speechStart);
      expect(policy.audibleStart(120), isNull);
      expect(policy.progress(100, 100), isNull);
    });

    test('sparse progress cues at played-audio thresholds', () {
      final policy = LiveCallHapticsPolicy();
      policy.beginTurn(0);
      expect(policy.audibleStart(0), LiveCallHapticCue.speechStart);

      // 19.9 s of real playback: still silent.
      expect(policy.progress(19900, 19900), isNull);
      expect(policy.progress(20000, 20000), LiveCallHapticCue.speechProgress);
      // The minimum gap prevents a second cue at the next poll.
      expect(policy.progress(21000, 21000), isNull);
      expect(policy.progress(44000, 44000), isNull);
      // 45 s is the last threshold and outside the 15 s gap.
      expect(policy.progress(45000, 45000), LiveCallHapticCue.speechProgress);
      // At most two extra cues.
      expect(policy.progress(46000, 46000), isNull);
      expect(policy.progress(50000, 50000), isNull);
    });

    test('crossing several thresholds in one poll emits one cue', () {
      final policy = LiveCallHapticsPolicy(
        progressCueMs: [10000, 12000, 14000],
      );
      policy.beginTurn(0);
      expect(policy.audibleStart(0), LiveCallHapticCue.speechStart);
      expect(policy.progress(16000, 16000), LiveCallHapticCue.speechProgress);
      // All crossed thresholds were consumed, not replayed.
      expect(policy.progress(17000, 17000), isNull);
      expect(policy.progress(30000, 30000), isNull);
    });

    test('a disabled policy never cues', () {
      final policy = LiveCallHapticsPolicy(enabled: false);
      policy.beginTurn(0);
      expect(policy.audibleStart(0), isNull);
      expect(policy.progress(60000, 60000), isNull);
    });

    test('endTurn stops cues until a new audible turn begins', () {
      final policy = LiveCallHapticsPolicy();
      policy.beginTurn(0);
      expect(policy.audibleStart(0), LiveCallHapticCue.speechStart);
      policy.endTurn();
      expect(policy.progress(60000, 60000), isNull);
      expect(policy.audibleStart(60001), isNull);

      policy.beginTurn(70000);
      expect(policy.audibleStart(70000), LiveCallHapticCue.speechStart);
    });

    test('disabling mid-turn stops progress cues', () {
      final policy = LiveCallHapticsPolicy();
      policy.beginTurn(0);
      policy.audibleStart(0);
      policy.setEnabled(false);
      expect(policy.progress(60000, 60000), isNull);
      expect(policy.turnActive, isFalse);
    });
  });

  group('driver', () {
    late _FakeHaptics haptics;
    late InMemoryLiveCallHapticsPreference preference;
    late _Stopwatch clock;
    late LiveCallHapticsDriver driver;

    LiveCallHapticsDriver build({
      bool available = true,
      bool enabled = true,
      List<int> progressCueMs = const [20000, 45000],
    }) {
      haptics = _FakeHaptics(available: available);
      preference = InMemoryLiveCallHapticsPreference(enabled: enabled);
      clock = _Stopwatch();
      driver = LiveCallHapticsDriver(
        haptics: haptics,
        preference: preference,
        policy: LiveCallHapticsPolicy(progressCueMs: progressCueMs),
        clock: clock,
        playedMs: () async => 0,
        pollInterval: const Duration(seconds: 1),
      );
      return driver;
    }

    test('loads availability and the saved off switch', () async {
      await build(enabled: false).load();
      expect(driver.available, isTrue);
      expect(driver.enabled, isFalse);
      driver.dispose();
    });

    test('one light cue when playback becomes audible', () async {
      await build().load();
      driver.beginCall();
      driver.audibleStarted();
      await pumpEventQueue();

      expect(haptics.cues, 1);
      expect(driver.cuesFired, 1);
      // A second audible callback for the same turn cannot double-cue.
      driver.audibleStarted();
      await pumpEventQueue();
      expect(haptics.cues, 1);
      driver.dispose();
    });

    test('no cue until playback is audible', () async {
      await build().load();
      driver.beginCall();
      // No audibleStarted: a queued chunk or a progress poll must stay silent.
      await driver.pollOnce(60000);
      expect(haptics.cues, 0);
      driver.dispose();
    });

    test('a disabled switch produces no cue and persists', () async {
      await build(enabled: false).load();
      driver.beginCall();
      driver.audibleStarted();
      await driver.pollOnce(60000);
      expect(haptics.cues, 0);

      await driver.setEnabled(true);
      expect(driver.enabled, isTrue);
      expect(await preference.enabled(), isTrue);
      driver.dispose();
    });

    test(
      'sparse progress cues are bounded and cancel on interruption',
      () async {
        await build().load();
        driver.beginCall();
        driver.audibleStarted();
        clock.now = 20000;
        await driver.pollOnce(20000);
        clock.now = 45000;
        await driver.pollOnce(45000);
        clock.now = 60000;
        await driver.pollOnce(60000);
        expect(haptics.cues, 3); // start + two progress cues

        driver.endTurn();
        clock.now = 90000;
        await driver.pollOnce(90000);
        expect(haptics.cues, 3);
        driver.dispose();
      },
    );

    test('ending the call stops the poll and ignores late progress', () async {
      await build().load();
      driver.beginCall();
      driver.audibleStarted();
      expect(driver.polling, isTrue);

      driver.endCall();
      expect(driver.polling, isFalse);
      clock.now = 60000;
      await driver.pollOnce(60000);
      expect(haptics.cues, 1);
      driver.dispose();
    });

    test('a device without haptics hides the feature and never cues', () async {
      await build(available: false).load();
      driver.beginCall();
      driver.audibleStarted();
      await driver.pollOnce(60000);
      expect(driver.available, isFalse);
      expect(haptics.cues, 0);
      driver.dispose();
    });

    test('a new call starts with a fresh cue budget', () async {
      await build().load();
      driver.beginCall();
      driver.audibleStarted();
      clock.now = 20000;
      await driver.pollOnce(20000);
      clock.now = 45000;
      await driver.pollOnce(45000);
      driver.endCall();
      expect(haptics.cues, 3);

      clock.now = 50000;
      driver.beginCall();
      driver.audibleStarted();
      clock.now = 70000;
      await driver.pollOnce(20000);
      expect(haptics.cues, 5);
      driver.dispose();
    });
  });

  group('controller wiring', () {
    late FakeLiveCallTransport transport;
    late FakeLiveCallMicrophone microphone;
    late FakeLiveCallAudioSink audio;
    late _FakeHaptics haptics;
    late LiveCallHapticsDriver driver;
    late LiveCallController controller;

    Future<void> build({
      bool enabled = true,
      List<int> progressCueMs = const [],
    }) async {
      transport = FakeLiveCallTransport();
      microphone = FakeLiveCallMicrophone();
      audio = FakeLiveCallAudioSink();
      haptics = _FakeHaptics();
      driver = LiveCallHapticsDriver(
        haptics: haptics,
        preference: InMemoryLiveCallHapticsPreference(enabled: enabled),
        policy: LiveCallHapticsPolicy(
          progressCueMs: progressCueMs,
          minGapMs: 0,
        ),
        playedMs: () async => 1,
      );
      await driver.load();
      controller = LiveCallController(
        transportFactory: () => transport,
        microphone: microphone,
        audio: audio,
        haptics: driver,
        connectTimeout: const Duration(seconds: 1),
      );
      await controller.start();
    }

    test('queued audio never cues; audible playback does', () async {
      await build();
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2, 3, 4])));
      await pumpEventQueue();
      expect(haptics.cues, 0);

      audio.audible();
      await pumpEventQueue();
      expect(haptics.cues, 1);

      // A duplicate audible signal does not double-cue the same reply.
      audio.audible();
      await pumpEventQueue();
      expect(haptics.cues, 1);
      controller.dispose();
    });

    test('an interruption stops further cues for that reply', () async {
      await build(progressCueMs: [1]);
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2])));
      await pumpEventQueue();
      audio.audible();
      await pumpEventQueue();
      expect(haptics.cues, 1);

      transport.emit(const LiveCallInterrupted());
      await pumpEventQueue();
      await driver.pollOnce(1);
      expect(haptics.cues, 1, reason: 'no progress cue after a barge-in');

      // A stale audible signal with nothing playing never cues.
      audio.audible();
      await pumpEventQueue();
      expect(haptics.cues, 1);

      // A genuinely new turn is allowed one fresh start cue; this is a new
      // audible reply, not a continuation of the interrupted one.
      transport.emit(LiveCallAudio(Uint8List.fromList([3, 4]), turnId: 1));
      await pumpEventQueue();
      audio.audible();
      await pumpEventQueue();
      expect(haptics.cues, 2);
      controller.dispose();
    });

    test(
      'ending the call stops cues even if audio is still reported',
      () async {
        await build();
        transport.emit(LiveCallAudio(Uint8List.fromList([1, 2])));
        await pumpEventQueue();
        audio.audible();
        await pumpEventQueue();
        expect(haptics.cues, 1);

        await controller.end();
        audio.audible();
        await pumpEventQueue();
        expect(haptics.cues, 1);
        controller.dispose();
      },
    );

    test('the off switch is honoured through the controller', () async {
      await build(enabled: false);
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2])));
      await pumpEventQueue();
      audio.audible();
      await pumpEventQueue();
      expect(controller.hapticsEnabled, isFalse);
      expect(haptics.cues, 0);

      await controller.setHapticsEnabled(true);
      expect(controller.hapticsEnabled, isTrue);
      controller.dispose();
    });

    test('a sparse progress cue is bounded to the current turn', () async {
      await build(progressCueMs: [1]);
      transport.emit(LiveCallAudio(Uint8List.fromList([1, 2])));
      await pumpEventQueue();
      audio.audible();
      await pumpEventQueue();
      await driver.pollOnce(1);
      expect(haptics.cues, 2);

      transport.emit(const LiveCallTurnComplete());
      await pumpEventQueue();
      await driver.pollOnce(99999);
      expect(haptics.cues, 2);
      controller.dispose();
    });
  });

  group('file preference', () {
    test(
      'off persists across instances and missing storage defaults on',
      () async {
        final directory = Directory.systemTemp.createTempSync('haptics-test');
        addTearDown(() => directory.deleteSync(recursive: true));

        final first = FileLiveCallHapticsPreference(
          directory: () async => directory,
        );
        expect(await first.enabled(), isTrue);
        await first.setEnabled(false);

        final second = FileLiveCallHapticsPreference(
          directory: () async => directory,
        );
        expect(await second.enabled(), isFalse);

        final unavailable = FileLiveCallHapticsPreference(
          directory: () async => null,
        );
        expect(await unavailable.enabled(), isTrue);
      },
    );
  });
}
