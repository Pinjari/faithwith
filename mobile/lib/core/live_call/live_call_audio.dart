import 'dart:async';

import 'package:flutter/services.dart';
import 'package:record/record.dart';

/// Platform channel shared by PCM playback and the audio capability query.
const liveAudioChannelName = 'christian_companion/live_audio';

/// Sample rate of Gemini Live audio output (raw 16-bit PCM, mono).
const liveCallOutputSampleRate = 24000;

/// Sample rate Gemini Live expects for audio input (raw 16-bit PCM, mono).
const liveCallInputSampleRate = 16000;

/// Content-free playback health for one call, read when the call ends.
///
/// Counters only: no audio, no timing of what was said. They separate a reply
/// that was cut off because the device starved ([underruns]) from one that lost
/// chunks because the model streamed faster than it played ([droppedChunks]).
class LiveCallPlaybackHealth {
  const LiveCallPlaybackHealth({
    this.underruns = 0,
    this.droppedChunks = 0,
    this.queuedMs = 0,
    this.capMs = 0,
    this.playedMs = 0,
    this.stalls = 0,
    this.flushMs = 0,
  });

  /// Times the platform had no samples ready when it needed them.
  final int underruns;

  /// Chunks discarded because the backlog was already at [capMs].
  final int droppedChunks;

  /// Milliseconds of audio still queued when the call ended.
  final int queuedMs;

  /// The backlog cap the sink applies.
  final int capMs;

  /// Milliseconds of audio the device actually consumed, so a turn that was
  /// queued but never heard does not count.
  final int playedMs;

  /// Times playback was found stalled with audio queued and was restarted.
  final int stalls;

  /// Milliseconds from the last barge-in `clear` request to the native flush
  /// completing. A large value means the flush waited behind playback work.
  final int flushMs;
}

/// What the platform offers for the call's audio, content-free.
class LiveCallRouteOptions {
  const LiveCallRouteOptions({
    this.available = const [],
    this.preference = 'auto',
    this.input = 'unknown',
  });

  /// Route names the platform can use right now (`speaker`, `bluetooth`,
  /// `headset`, `earpiece`), deduplicated.
  final List<String> available;

  /// `auto` (follow headsets), or the explicit `speaker`, `bluetooth` or
  /// `headset` the person chose.
  final String preference;

  /// Where the call's microphone is capturing from, when the platform says.
  final String input;
}

/// Plays raw 16-bit PCM as it arrives, and can drop everything already queued.
///
/// The sink is deliberately tiny: stream, clear, release. There is no file, no
/// cache and no recording of playback.
abstract class LiveCallAudioSink {
  /// Whether this sink reports [onAudibleStart]. When it does, the call shows
  /// Speaking only once the device is actually playing, never for audio that
  /// is merely queued (a silent Bluetooth route looked like Speaking before).
  bool get reportsAudibleStart;

  /// Called with a content-free route name (`speaker`, `bluetooth`,
  /// `headset`, `earpiece`, `unknown`) whenever the platform moves the call's
  /// audio, for example when a headset connects or disconnects mid-call.
  set onRouteChanged(void Function(String route)? callback);

  /// Called with the routes the platform currently offers, the active
  /// preference and the capture route, whenever any of them changes.
  set onRouteOptions(void Function(LiveCallRouteOptions options)? callback);

  /// `auto` follows an attached headset (Bluetooth first); `speaker`,
  /// `bluetooth` and `headset` are explicit choices that stay in force while
  /// devices come and go. Used by the route picker and the recovery actions.
  Future<void> setRoutePreference(String preference);

  /// Called when the device consumed its first frame after `start` or `clear`.
  /// Never called for a turn that was queued but never played.
  ///
  /// [turnId] is the playback turn passed to [beginReply] for the reply that
  /// just became audible, so a late event from a finished or cancelled reply
  /// cannot mark the current one as heard. Null from a sink that cannot say.
  set onAudibleStart(void Function(int? turnId)? callback);

  /// The next chunk passed to [add] starts a new reply with this playback
  /// turn id. Not a flush: audio still queued from the previous reply plays
  /// on. The sink reports [onAudibleStart] once for each reply.
  void beginReply(int turnId);

  /// Called when the native playback head advances for the active reply,
  /// reporting [turnId] and hardware-consumed milliseconds [playedMs].
  set onPlaybackProgress(void Function(int turnId, int playedMs)? callback);

  /// Called when the native playback head has consumed a completed turn.
  /// [turnId] prevents an old drain notification from completing a newer turn.
  set onPlaybackDrained(void Function(int turnId)? callback);

  /// Called when the platform reports that it cannot play audio. The controller
  /// ends the call with an actionable message instead of leaving a session that
  /// looks live but is silent.
  set onFailure(void Function()? callback);

  /// Prepares playback for one call.
  Future<void> start();

  /// Queues one chunk of 24 kHz mono PCM16. Never throws; a chunk that cannot be
  /// played is dropped rather than buffered.
  void add(Uint8List pcm);

  /// Stops playback and discards queued audio, keeping the sink usable for the
  /// next model turn. This is the barge-in path.
  Future<void> clear();

  /// Ask the platform to notify when all currently queued audio is consumed.
  Future<void> waitForPlaybackDrain(int turnId);

  /// Stops playback and releases the audio device. Idempotent.
  Future<void> release();

  /// Reads the counters above. Null when the platform cannot answer.
  Future<LiveCallPlaybackHealth?> health();
}

/// Native streaming playback over a small platform channel.
///
/// A channel is used instead of a plugin because the app needs exactly one
/// thing: low-latency streaming playback of raw PCM with an immediate flush,
/// and no existing dependency provides it (see `docs/10_LIVE_CALL_PROTOTYPE.md`
/// for why `flutter_pcm_sound` and `flutter_soloud` were not added).
///
/// Nothing is logged: the channel carries raw audio bytes only.
class PlatformLiveCallAudioSink implements LiveCallAudioSink {
  PlatformLiveCallAudioSink({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(liveAudioChannelName) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  final MethodChannel _channel;
  bool _running = false;
  bool _released = true;

  @override
  bool get reportsAudibleStart => true;

  @override
  void Function(String route)? onRouteChanged;

  @override
  void Function(LiveCallRouteOptions options)? onRouteOptions;

  @override
  void Function()? onFailure;

  @override
  void Function(int? turnId)? onAudibleStart;

  @override
  void Function(int turnId, int playedMs)? onPlaybackProgress;

  @override
  void Function(int turnId)? onPlaybackDrained;

  Future<void> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'playbackFailed':
        onFailure?.call();
      case 'speechAudible':
        final arguments = call.arguments;
        onAudibleStart?.call(
          arguments is Map && arguments['turnId'] is int
              ? arguments['turnId'] as int
              : null,
        );
      case 'playbackProgress':
        final arguments = call.arguments;
        if (arguments is Map &&
            arguments['turnId'] is int &&
            arguments['playedMs'] is int) {
          onPlaybackProgress?.call(
            arguments['turnId'] as int,
            arguments['playedMs'] as int,
          );
        }
      case 'routeChanged':
        final arguments = call.arguments;
        if (arguments is Map && arguments['route'] is String) {
          onRouteChanged?.call(arguments['route'] as String);
        }
        if (arguments is Map && arguments['available'] is List) {
          onRouteOptions?.call(
            LiveCallRouteOptions(
              available: [
                for (final name in arguments['available'] as List)
                  if (name is String) name,
              ],
              preference: arguments['preference'] is String
                  ? arguments['preference'] as String
                  : 'auto',
              input: arguments['input'] is String
                  ? arguments['input'] as String
                  : 'unknown',
            ),
          );
        }
      case 'playbackDrained':
        final arguments = call.arguments;
        if (arguments is Map && arguments['turnId'] is int) {
          onPlaybackDrained?.call(arguments['turnId'] as int);
        }
    }
  }

  @override
  Future<void> start() async {
    _running = true;
    _released = false;
    await _invoke('start', {'sampleRate': liveCallOutputSampleRate});
  }

  @override
  void add(Uint8List pcm) {
    if (!_running || _released || pcm.isEmpty) return;
    // Fire and forget: blocking the event handler on a platform write would
    // stall the session receive loop. The native side serializes writes on one
    // worker thread, drops stale chunks after a flush and bounds its backlog.
    // The bytes go over as the raw argument, so no map is allocated per chunk.
    unawaited(_invoke('feed', pcm).catchError((_) {}));
  }

  @override
  void beginReply(int turnId) {
    if (!_running || _released) return;
    // Same channel as `feed`, so it reaches the worker before the reply's
    // first chunk.
    unawaited(_invoke('beginReply', {'turnId': turnId}).catchError((_) {}));
  }

  @override
  Future<void> clear() async {
    if (_released) return;
    await _invoke('clear');
  }

  @override
  Future<void> setRoutePreference(String preference) async {
    if (_released) return;
    await _invoke('setRoutePreference', {'preference': preference});
  }

  @override
  Future<void> waitForPlaybackDrain(int turnId) async {
    if (_released) return;
    await _invoke('waitForPlaybackDrain', {'turnId': turnId});
  }

  @override
  Future<void> release() async {
    if (_released) return;
    _running = false;
    _released = true;
    onAudibleStart = null;
    onPlaybackProgress = null;
    onPlaybackDrained = null;
    onRouteChanged = null;
    onRouteOptions = null;
    await _invoke('release');
  }

  @override
  Future<LiveCallPlaybackHealth?> health() async {
    if (_released) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>('playbackHealth');
      if (raw is! Map) return null;
      int read(String key) {
        final value = raw[key];
        return value is int ? value : 0;
      }

      return LiveCallPlaybackHealth(
        underruns: read('underruns'),
        droppedChunks: read('droppedChunks'),
        queuedMs: read('queuedMs'),
        capMs: read('capMs'),
        playedMs: read('playedMs'),
        stalls: read('stalls'),
        flushMs: read('flushMs'),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // The native channel can be absent, for example in a widget test. The call
      // screen reports that playback is unavailable before reaching this point.
    } on PlatformException {
      // Device refused the audio format. `playbackFailed` covers the rest.
    }
  }
}

/// Microphone source for one call.
abstract class LiveCallMicrophone {
  Future<bool> hasPermission();

  /// Whether this device has a platform acoustic echo canceller.
  ///
  /// The capture config asks for echo cancellation either way; this reports
  /// whether the platform can actually provide it. When it cannot, the call
  /// controller filters the companion's own playback out of the microphone
  /// stream (see `LiveCallDuplexGuard`) instead of trusting an effect that is
  /// not there.
  Future<bool> echoCancellationAvailable();

  /// The platform's current playback route, e.g. `speaker`, `headset`,
  /// `bluetooth` or `unknown`. Used only for content-free debug diagnostics,
  /// because echo suppression depends on which route is playing.
  Future<String> outputRoute();

  /// Starts streaming 16 kHz mono PCM16 and returns the byte stream.
  Future<Stream<Uint8List>> start();

  /// Stops capture. Idempotent.
  Future<void> stop();

  /// Releases the recorder. Idempotent.
  Future<void> dispose();
}

/// Uses the existing `record` dependency in PCM16 streaming mode.
///
/// `record` already ships in this app for voice notes, and its `startStream`
/// supports raw PCM, so no new capture dependency is needed. The
/// voice-communication source plus communication audio mode is what asks the
/// platform for echo cancellation, which a two-way call needs; whether the
/// device actually cancels the companion's own voice is a physical-phone
/// check (see the checklist in `docs/10_LIVE_CALL_PROTOTYPE.md`). `record`
/// restores the audio mode, speakerphone and focus itself on stop.
class RecordLiveCallMicrophone implements LiveCallMicrophone {
  RecordLiveCallMicrophone({MethodChannel? capabilitiesChannel})
    : _capabilitiesChannel =
          capabilitiesChannel ?? const MethodChannel(liveAudioChannelName);

  final MethodChannel _capabilitiesChannel;
  AudioRecorder? _recorder;
  bool? _echoCancellationAvailable;

  AudioRecorder get _instance => _recorder ??= AudioRecorder();

  @override
  Future<bool> hasPermission() => _instance.hasPermission();

  @override
  Future<bool> echoCancellationAvailable() async {
    final cached = _echoCancellationAvailable;
    if (cached != null) return cached;
    var available = false;
    try {
      available =
          await _capabilitiesChannel.invokeMethod<bool>(
            'echoCancellationAvailable',
          ) ??
          false;
    } on MissingPluginException {
      // The duplex guard stays conservative when the capability is unknown.
    } on PlatformException {
      // The device refused the query; same conservative answer.
    }
    _echoCancellationAvailable = available;
    return available;
  }

  @override
  Future<String> outputRoute() async {
    try {
      final route = await _capabilitiesChannel.invokeMethod<String>(
        'outputRoute',
      );
      return route == null || route.isEmpty ? 'unknown' : route;
    } on MissingPluginException {
      return 'unknown';
    } on PlatformException {
      return 'unknown';
    }
  }

  @override
  Future<Stream<Uint8List>> start() async {
    final recorder = _instance;
    if (await recorder.isRecording()) await recorder.stop();
    // The iOS playback plugin owns the full-duplex session across mic mutes.
    await recorder.ios?.manageAudioSession(false);
    return recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: liveCallInputSampleRate,
        numChannels: 1,
        autoGain: true,
        echoCancel: true,
        noiseSuppress: true,
        streamBufferSize: 2048,
        // The playback plugin owns the call's audio session: communication
        // mode, focus and the communication device (Bluetooth headset, wired
        // headset or loudspeaker). `record` must not also set the speakerphone,
        // start its own SCO link, take focus or restore the audio mode on a
        // mute: each of those used to fight the call route, and a Bluetooth
        // call played nothing. When the input device goes away mid-call the
        // recorder follows the new default instead of pausing silently.
        audioInterruption: AudioInterruptionMode.none,
        audioRouteChange: AudioRouteChangeMode.follow,
        androidConfig: AndroidRecordConfig(
          audioSource: AndroidAudioSource.voiceCommunication,
          manageBluetooth: false,
        ),
      ),
    );
  }

  @override
  Future<void> stop() async {
    // Never through `_instance`: stopping must not create a recorder (it would
    // run again after `dispose()` during teardown).
    final recorder = _recorder;
    if (recorder == null) return;
    try {
      await recorder.stop();
    } catch (_) {
      // Already stopped or never started.
    }
  }

  @override
  Future<void> dispose() async {
    final recorder = _recorder;
    _recorder = null;
    if (recorder == null) return;
    try {
      await recorder.dispose();
    } catch (_) {
      // Already released.
    }
  }
}
