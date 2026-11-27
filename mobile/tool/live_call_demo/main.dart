// MOCKED Live Call demo for screen recordings only.
//
// Runs the real call screen and controller against the scripted fakes used by
// the tests (no network, no microphone, no audio, no Firebase), so the state
// transitions and the transcript behaviour can be recorded on an emulator:
//
//   flutter run -d emulator-5554 -t tool/live_call_demo/main.dart
//
// Nothing here ships: it lives outside lib/ and is never imported by the app.
import 'dart:async';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_controller.dart';
import 'package:christian_companion_app/core/live_call/live_call_haptics.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';
import 'package:christian_companion_app/core/theme.dart';
import 'package:christian_companion_app/features/live_call_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../test/support/live_call_fakes.dart';

class _NoHaptics implements LiveCallHaptics {
  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> cue() async {}
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final transport = FakeLiveCallTransport();
  final microphone = FakeLiveCallMicrophone()..echoCancellation = true;
  final audio = FakeLiveCallAudioSink()..reportsAudibleStart = true;
  final controller = LiveCallController(
    transportFactory: () => transport,
    microphone: microphone,
    audio: audio,
    haptics: LiveCallHapticsDriver(
      haptics: _NoHaptics(),
      preference: InMemoryLiveCallHapticsPreference(),
    ),
  );
  runApp(
    ProviderScope(
      overrides: [liveCallControllerProvider.overrideWith((ref) => controller)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: CompanionTheme.light(),
        darkTheme: CompanionTheme.dark(),
        home: const LiveCallScreen(autoStart: true),
      ),
    ),
  );
  unawaited(_Script(transport, microphone, audio, controller).run());
}

class _Script {
  _Script(this.transport, this.microphone, this.audio, this.controller);

  final LiveCallController controller;

  final FakeLiveCallTransport transport;
  final FakeLiveCallMicrophone microphone;
  final FakeLiveCallAudioSink audio;
  int _turn = 0;
  final Set<int> _cancelled = {};

  void _interrupt() {
    _cancelled.add(_turn - 1);
    transport.emit(LiveCallInterrupted(turnId: _turn - 1));
  }

  double _level = 0;
  Timer? _mic;

  Uint8List _frame(int amplitude) {
    final out = Uint8List(2048);
    for (var i = 0; i < 1024; i++) {
      out[i * 2] = amplitude & 0xFF;
      out[i * 2 + 1] = (amplitude >> 8) & 0xFF;
    }
    return out;
  }

  /// A steady 64 ms capture stream whose loudness follows [_level].
  void _startMic() {
    var phase = 0;
    _mic = Timer.periodic(const Duration(milliseconds: 64), (_) {
      phase++;
      final wobble = _level == 0 ? 0 : (phase % 5) * 180;
      microphone.emit(_frame((_level * 1400).round() + wobble));
    });
  }

  Future<void> _wait(int ms) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _say(List<String> words, {int msPerWord = 330}) async {
    _level = 1;
    var text = '';
    for (final word in words) {
      text = text.isEmpty ? word : '$text $word';
      transport.emit(LiveCallUserSpeech(text));
      await _wait(msPerWord);
    }
    _level = 0;
  }

  Future<void> _reply(
    String text, {
    int msPerWord = 260,
    bool finish = true,
  }) async {
    final turn = _turn++;
    transport.emit(LiveCallAudio(Uint8List(4800), turnId: turn));
    await _wait(130);
    audio.audible();
    for (final word in text.split(' ')) {
      // Gemini discards an interrupted generation: nothing more of it arrives.
      if (_turn - 1 != turn || _cancelled.contains(turn)) return;
      transport.emit(LiveCallModelSpeech('$word '));
      transport.emit(LiveCallAudio(Uint8List(4800), turnId: turn));
      await _wait(msPerWord);
    }
    if (!finish) return;
    transport.emit(LiveCallTurnComplete(turnId: turn));
    await _wait(300);
    audio.drain(audio.drainRequests.last);
  }

  Future<void> run() async {
    await _wait(2200); // Connecting → Listening
    _startMic();
    await _wait(2500);

    await _say(['What', 'does', 'grace', 'really', 'mean?']);
    await _wait(1200); // Hearing you → Thinking
    await _wait(3000); // long wait copy
    await _reply(
      'Grace is a gift you could never earn. It meets you before you are '
      'ready, and it stays when you fall short. It changes how you see '
      'yourself, and how you treat the people around you.',
    );
    await _wait(1500);

    // A long reply, interrupted with a different question.
    unawaited(
      _reply(
        'Paul writes about grace again and again. He saw it as the heart of '
        'everything, the reason he could keep going through prison, '
        'shipwreck and loss, and the reason he could forgive others too.',
        finish: false,
      ),
    );
    await _wait(3200);
    _level = 1.2;
    await _wait(400); // local cutoff
    _interrupt();
    await _say(['Who', 'was', 'Paul', 'before', 'that?']);
    await _wait(1300);
    await _reply(
      'Before that he was Saul, a zealous man who opposed the first '
      'Christians, until an encounter on the road to Damascus changed him.',
      finish: false,
    );

    // Spoken stop, then continue.
    _level = 1;
    await _wait(450);
    _interrupt();
    await _say(['Stop.']);
    await _wait(1500);
    // Gemini acknowledges the stop; the app never plays it.
    final ack = _turn++;
    transport.emit(LiveCallAudio(Uint8List(4800), turnId: ack));
    transport.emit(const LiveCallModelSpeech('Of course, I will pause. '));
    transport.emit(LiveCallTurnComplete(turnId: ack));
    await _wait(3500); // Paused, still listening
    await _say(['Continue.']);
    await _wait(1400);
    await _reply(
      'On that road he was struck blind, and for three days he waited. Then '
      'a believer named Ananias came, and Saul saw again and began a new life.',
    );

    // A headset connects mid-call; the plugin moves the call to it and the
    // chip shows the confirmed route (output and mic).
    audio.options(['speaker']);
    await _wait(800);
    audio.options(['bluetooth', 'speaker'], input: 'bluetooth');
    audio.route('bluetooth');
    await _wait(2500);

    // A typed message while a reply is playing: the reply stops, one turn.
    unawaited(
      _reply(
        'Grace also shows up in the quiet parts of a day, in patience, in '
        'rest, and in the small mercies we receive from others.',
        finish: false,
      ),
    );
    await _wait(2200);
    _cancelled.add(_turn - 1);
    await controller.sendTypedMessage('Could you pray for my sister?');
    await _wait(1600);
    await _reply(
      'Lord, be near to her today. Give her rest, and let her know she is '
      'loved by you.',
    );
    await _wait(1500);
    await _say(['Thank', 'you,', 'that', 'helps.']);
    await _wait(1200);
    await _reply('I am glad. Take your time with it.');
    await _wait(60000);
    _mic?.cancel();
  }
}
