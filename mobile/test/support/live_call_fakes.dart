import 'dart:async';
import 'dart:typed_data';

import 'package:christian_companion_app/core/live_call/live_call_audio.dart';
import 'package:christian_companion_app/core/live_call/live_call_transport.dart';

/// Scriptable stand-in for one Firebase Live session.
class FakeLiveCallTransport implements LiveCallTransport {
  final StreamController<LiveCallEvent> _events =
      StreamController<LiveCallEvent>.broadcast();

  final List<Uint8List> sent = [];
  int connects = 0;
  int closes = 0;

  /// Thrown by [connect] when set.
  Object? connectError;

  /// When set, [connect] waits for it, so a test can hold the call in
  /// `connecting`.
  Completer<void>? connectGate;

  @override
  Stream<LiveCallEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    connects++;
    if (connectGate != null) await connectGate!.future;
    if (connectError != null) throw connectError!;
  }

  @override
  Future<void> sendAudio(Uint8List pcm) async {
    sent.add(pcm);
    wire.add('audio');
  }

  /// Whether this session negotiated explicit speech boundaries.
  @override
  bool manualActivity = false;

  @override
  bool supportsTypedMessages = true;

  /// Every outbound message in wire order: `start`, `end`, `audio`, `text:…`.
  final List<String> wire = [];

  /// Relay interrupts sent via [sendInterrupt], preserving [wire] indices.
  final List<({int? turnId, int playedMs})> interrupts = [];

  @override
  void Function(String signal)? onActivityWrite;

  @override
  Future<void> sendActivityStart() async {
    wire.add('start');
    onActivityWrite?.call('activityStart');
  }

  @override
  Future<void> sendActivityEnd() async {
    wire.add('end');
    onActivityWrite?.call('activityEnd');
  }

  @override
  Future<void> sendInterrupt({int? turnId, int playedMs = 0}) async {
    interrupts.add((turnId: turnId, playedMs: playedMs));
    onActivityWrite?.call('interrupt');
  }

  @override
  Future<void> cancelGeneration() async {
    wire.add('cancel');
    onActivityWrite?.call('cancelGeneration');
  }

  @override
  Future<void> sendAudioStreamEnd() async {
    wire.add('stream_end');
    onActivityWrite?.call('audioStreamEnd');
  }

  /// Typed turns sent on the session, in order.
  final List<String> texts = [];

  /// When false, [sendText] reports a failed send.
  bool acceptText = true;

  @override
  Future<bool> sendText(String text) async {
    if (!acceptText) return false;
    texts.add(text);
    wire.add('text');
    return true;
  }

  @override
  Future<void> close() async {
    closes++;
    if (!_events.isClosed) await _events.close();
  }

  /// Pushes one provider event to the controller.
  void emit(LiveCallEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  void emitError(Object error) {
    if (!_events.isClosed) _events.addError(error);
  }
}

/// Microphone double with a controllable PCM stream.
class FakeLiveCallMicrophone implements LiveCallMicrophone {
  bool permission = true;

  /// Whether the platform is reported to have echo cancellation. Defaults to
  /// `false`, the emulator case, so the duplex guard is exercised.
  bool echoCancellation = false;

  /// Reported playback route for the content-free diagnostics line.
  String route = 'speaker';
  Object? startError;
  int starts = 0;
  int stops = 0;
  int disposals = 0;
  int capabilityQueries = 0;
  final List<StreamController<Uint8List>> streams = [];

  @override
  Future<bool> hasPermission() async => permission;

  @override
  Future<bool> echoCancellationAvailable() async {
    capabilityQueries++;
    return echoCancellation;
  }

  @override
  Future<String> outputRoute() async => route;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    if (startError != null) throw startError!;
    final controller = StreamController<Uint8List>();
    streams.add(controller);
    return controller.stream;
  }

  /// Emits captured audio on the latest stream.
  void emit(Uint8List pcm) {
    if (streams.isEmpty) return;
    final controller = streams.last;
    if (!controller.isClosed) controller.add(pcm);
  }

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> dispose() async => disposals++;
}

/// Playback double that records what would have reached the speaker.
class FakeLiveCallAudioSink implements LiveCallAudioSink {
  /// Off by default so older tests keep treating queued audio as Speaking; the
  /// Android sink reports audible playback and tests of that path turn it on.
  @override
  bool reportsAudibleStart = false;

  @override
  void Function(String route)? onRouteChanged;

  @override
  void Function(LiveCallRouteOptions options)? onRouteOptions;

  /// Simulates the platform reporting the routes it offers.
  void options(
    List<String> available, {
    String preference = 'auto',
    String input = 'unknown',
  }) => onRouteOptions?.call(
    LiveCallRouteOptions(
      available: available,
      preference: preference,
      input: input,
    ),
  );

  final List<String> routePreferences = [];

  @override
  Future<void> setRoutePreference(String preference) async =>
      routePreferences.add(preference);

  /// Simulates the platform moving the call audio.
  void route(String name) => onRouteChanged?.call(name);

  int starts = 0;
  int clears = 0;
  int releases = 0;
  final List<Uint8List> played = [];

  /// Set by the controller; called by [fail] to simulate a device error.
  @override
  void Function()? onFailure;

  @override
  void Function(int? turnId)? onAudibleStart;

  @override
  void Function(int turnId, int playedMs)? onPlaybackProgress;

  /// Playback turns announced with [beginReply], in order.
  final List<int> replyStarts = [];

  @override
  void beginReply(int turnId) => replyStarts.add(turnId);

  @override
  void Function(int turnId)? onPlaybackDrained;

  final List<int> drainRequests = [];

  /// Simulates the platform reporting that playback is now being heard.
  /// [turnId] null is a sink that cannot say which reply; `audibleCurrent`
  /// reports for the most recently begun reply, like the Android plugin.
  void audible([int? turnId]) => onAudibleStart?.call(turnId);
  void audibleCurrent() =>
      onAudibleStart?.call(replyStarts.isEmpty ? null : replyStarts.last);

  void progress(int turnId, int playedMs) =>
      onPlaybackProgress?.call(turnId, playedMs);
  void progressCurrent(int playedMs) {
    if (replyStarts.isNotEmpty) onPlaybackProgress?.call(replyStarts.last, playedMs);
  }

  void drain(int turnId) => onPlaybackDrained?.call(turnId);

  /// Reports a playback device failure, as the Android channel would.
  void fail() => onFailure?.call();

  @override
  Future<void> start() async => starts++;

  @override
  void add(Uint8List pcm) => played.add(pcm);

  @override
  Future<void> clear() async {
    clears++;
    played.clear();
  }

  @override
  Future<void> waitForPlaybackDrain(int turnId) async {
    drainRequests.add(turnId);
  }

  @override
  Future<void> release() async => releases++;

  /// Counters reported to the end-of-call diagnostic; tests set what they need.
  LiveCallPlaybackHealth? playbackHealth;

  @override
  Future<LiveCallPlaybackHealth?> health() async => playbackHealth;
}
