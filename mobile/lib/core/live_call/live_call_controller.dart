import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../reply_language.dart';
import '../typing_reveal.dart';
import '../worker_api.dart';
import 'live_call_audio.dart';
import 'live_call_caption.dart';
import 'live_call_duplex.dart';
import 'live_call_haptics.dart';
import 'live_call_relay_transport.dart';
import 'live_call_reviewed_replies.dart';
import 'live_call_safety.dart';
import 'live_call_setup.dart';
import 'live_call_server_transport.dart';
import 'live_call_transport.dart';
import 'live_call_voice.dart';
import 'live_call_voice_commands.dart';
import 'voice_continuity.dart';

/// Opt-in flag for Live Talk (`--dart-define=LIVE_CALL=true`). Defaults off.
///
/// Supported Android and iOS builds enable Live Talk on the
/// Worker-backed server path (`server`, `session`, `relay`). The legacy
/// Firebase AI Logic prototype (`LIVE_CALL_TRANSPORT=firebase`) stays
/// Android debug-only.
bool resolveLiveCallEnabled({
  bool flagEnabled = const bool.fromEnvironment('LIVE_CALL'),
  String transportMode = 'server',
  bool debugMode = kDebugMode,
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) {
  if (!flagEnabled) return false;
  final target = platform ?? defaultTargetPlatform;
  if (isWeb || !LiveCallSetup.supportsPlayback(target)) return false;
  if (transportMode == 'firebase') {
    return debugMode && target == TargetPlatform.android;
  }
  return transportMode == 'server' ||
      transportMode == 'session' ||
      transportMode == 'relay';
}

final liveCallEnabledProvider = Provider<bool>(
  (ref) => resolveLiveCallEnabled(
    transportMode: ref.watch(liveCallTransportModeProvider),
  ),
);

/// Live model id. Preview models are the only Live-capable ones today.
final liveCallModelProvider = Provider<String>(
  (ref) => const String.fromEnvironment(
    'LIVE_CALL_MODEL',
    defaultValue: 'gemini-2.5-flash-native-audio-preview-12-2025',
  ),
);

/// Prebuilt Gemini Live voice.
final liveCallVoiceProvider = Provider<String>(
  (ref) => const String.fromEnvironment(
    'LIVE_CALL_VOICE',
    defaultValue: defaultLiveCallVoice,
  ),
);

/// Local debug flag: ask the Worker for explicit speech start/end per session
/// (`--dart-define=LIVE_CALL_MANUAL_ACTIVITY=true`). Signals are sent only if
/// the Worker confirms manual mode for that session.
final liveCallManualActivityProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('LIVE_CALL_MANUAL_ACTIVITY'),
);

/// Local experiment for automatic sessions only, off by default
/// (`--dart-define=LIVE_CALL_INTERRUPT_ASSIST=cancel|cancel_stream_end`).
///
/// `cancel`: when local speech cuts off a reply the provider may still be
/// generating, the client also sends an empty `clientContent`
/// (`turnComplete: false`), which the Live API documents as interrupting the
/// current generation, instead of waiting for Gemini's own voice detection
/// to notice the barge-in. `cancel_stream_end` additionally sends
/// `realtimeInput.audioStreamEnd` at the local pause that ends that
/// interrupting utterance, so buffered audio is flushed without waiting for
/// the provider's silence window. Manual sessions never use either.
enum LiveCallInterruptAssist { off, cancel, cancelStreamEnd }

LiveCallInterruptAssist parseLiveCallInterruptAssist(String value) =>
    switch (value.trim().toLowerCase()) {
      'cancel' => LiveCallInterruptAssist.cancel,
      'cancel_stream_end' => LiveCallInterruptAssist.cancelStreamEnd,
      _ => LiveCallInterruptAssist.off,
    };

final liveCallInterruptAssistProvider = Provider<LiveCallInterruptAssist>(
  (ref) => parseLiveCallInterruptAssist(
    const String.fromEnvironment('LIVE_CALL_INTERRUPT_ASSIST'),
  ),
);

/// iOS defaults to the direct session supported by the hosted Worker.
final liveCallTransportModeProvider = Provider<String>((ref) {
  if (const bool.hasEnvironment('LIVE_CALL_TRANSPORT')) {
    return const String.fromEnvironment('LIVE_CALL_TRANSPORT');
  }
  return defaultTargetPlatform == TargetPlatform.iOS ? 'session' : 'server';
});

/// Pre-call preference: when true and transport mode is 'server', the next
/// call uses a direct Gemini session instead of the relay, enabling typed
/// messages. Read once per call start; changing it never restarts a live call.
final liveCallTypedModeProvider = StateProvider<bool>((ref) => false);

LiveCallTransport createLiveCallTransport({
  required String mode,
  required String model,
  required String voiceName,
  required WorkerApi? api,
  bool requestManualActivity = false,
  bool useReviewedReplies = false,
  String language = 'en',
  String? requestedVoice,
  String? resumeId,
  bool capture = false,
  void Function(String?)? onCapture,
  void Function(String appliedVoice)? onVoiceApplied,
  bool debugMode = kDebugMode,
}) {
  if (mode == 'firebase') {
    if (!debugMode) {
      throw const LiveCallException(LiveCallFailure.configuration);
    }
    return FirebaseLiveCallTransport(model: model, voiceName: voiceName);
  }
  if (mode == 'relay') {
    if (api == null || !api.hasRelayUrl) {
      throw const LiveCallException(LiveCallFailure.configuration);
    }
    return LiveCallRelayTransport(
      relayUriFactory: () async => api.liveCallRelayUri(voice: requestedVoice),
      relayHeadersFactory: api.liveCallRelayHeaders,
      onReady: onVoiceApplied == null
          ? null
          : () => onVoiceApplied(requestedVoice ?? defaultLiveCallVoiceId),
    );
  }
  if ((mode != 'server' && mode != 'session') || api == null) {
    throw const LiveCallException(LiveCallFailure.configuration);
  }
  var nextResumeId = resumeId;
  final useRelay = mode == 'server' && resumeId == null && api.hasRelayUrl;
  // Reviewed starter catalog is English-only; non-English sessions route
  // straight to Gemini Live in the selected language and voice.
  final reviewedEnabled =
      useReviewedReplies && language.toLowerCase() == 'en';
  return ServerLiveCallTransport(
    deferReviewedConnection: resumeId == null && !capture,
    reviewedAvailability: reviewedEnabled ? api.liveCallReviewedAvailable : null,
    reviewedReplies: reviewedEnabled
        ? LiveCallReviewedReplies.android(api, language: language)
        : null,
    relayUriFactory: useRelay
        ? () async => api.liveCallRelayUri(voice: requestedVoice)
        : null,
    relayHeadersFactory: useRelay ? api.liveCallRelayHeaders : null,
    onRelayReady: useRelay && onVoiceApplied != null
        ? () => onVoiceApplied(requestedVoice ?? defaultLiveCallVoiceId)
        : null,
    sessionFactory: () async {
      final requestedResume = nextResumeId;
      nextResumeId = null;
      final session = await api.createLiveCallSession(
        requestManualActivity: requestManualActivity || reviewedEnabled,
        voice: requestedVoice,
        resumeId: requestedResume,
        capture: capture,
      );
      // The server is the authority on the voice: without a confirmation it
      // applied its default.
      onCapture?.call(session.captureId);
      final applied = session.voice ?? defaultLiveCallVoiceId;
      if (kDebugMode) {
        debugPrint(
          'live_call: voice_applied voice=$applied '
          'manual=${session.manualActivity ? 1 : 0}',
        );
      }
      onVoiceApplied?.call(applied);
      return ServerLiveCallSession(
        token: session.token,
        model: session.model,
        newSessionExpireTime: session.newSessionExpireTime,
        expireTime: session.expireTime,
        manualActivity: session.manualActivity,
        voice: session.voice,
      );
    },
  );
}

/// What the call is doing right now, for the one central visual.
///
/// Distinct from [LiveCallStatus] (session lifecycle): this is the turn-level
/// activity, so the screen can show "Hearing you" from the moment local speech
/// is detected, before any provider transcript arrives.
enum LiveCallActivity {
  idle,
  connecting,
  listening,
  hearing,
  thinking,
  speaking,

  /// The person said a standalone "stop": the companion is silent, the call
  /// stays open and keeps listening.
  paused,
  muted,
  ended,
  failed,
}

/// Lifecycle of one call.
enum LiveCallStatus {
  idle,
  connecting,
  active,
  muted,
  reconnecting,
  disconnected,
  ended,
  failed,
}

/// One line of the in-memory call transcript.
@immutable
class LiveCallLine {
  const LiveCallLine({
    required this.fromUser,
    required this.text,
    this.interim = false,
    this.typed = false,
    this.id = 0,
  });

  final bool fromUser;
  final String text;

  /// Still being transcribed: the screen updates this one line in place and
  /// finalizes it as one turn.
  final bool interim;

  /// Sent from the call's text composer rather than spoken.
  final bool typed;

  /// Stable within one call screen, so per-reply actions (like, copy, report)
  /// stay attached to the same reply while the transcript grows.
  final int id;

  LiveCallLine copyWith({String? text, bool? interim}) => LiveCallLine(
    fromUser: fromUser,
    text: text ?? this.text,
    interim: interim ?? this.interim,
    typed: typed,
    id: id,
  );
}

/// Kind of request an utterance (or typed message) is, for latency reports.
/// Content-free; logged as its index.
enum LiveCallTurnKind {
  /// First request of the call.
  fresh,

  /// A request after the previous reply finished or was never started.
  followUp,

  /// Spoken over a reply that was playing or still being generated.
  afterInterrupt,

  /// Sent from the text composer.
  typed,
}

typedef LiveCallTransportFactory = LiveCallTransport Function();

/// Owns exactly one live call at a time.
///
/// Everything that decides when audio moves, when it stops, and when the
/// session is released lives here, so the screen stays a thin view and the
/// behaviour is testable with a fake transport, microphone and audio sink.
class LiveCallController extends ChangeNotifier {
  LiveCallController({
    required LiveCallTransportFactory transportFactory,
    required LiveCallMicrophone microphone,
    required LiveCallAudioSink audio,
    LiveCallSafety? safety,
    this.connectTimeout = const Duration(seconds: 25),
    this.prepare,
    LiveCallDuplexGuard Function(bool echoCancellationAvailable)? duplexFactory,
    LiveCallHapticsDriver? haptics,
    this.serverOwnedTransport = false,
    this.clockMs,
    this.interruptAssist = LiveCallInterruptAssist.off,
  }) : _transportFactory = transportFactory,
       _microphone = microphone,
       _audio = audio,
       _safety = safety ?? LiveCallSafety(),
       _duplexFactory = duplexFactory,
       _haptics =
           haptics ??
           LiveCallHapticsDriver(
             playedMs: () async {
               try {
                 return (await audio.health())?.playedMs;
               } catch (_) {
                 return null;
               }
             },
           ) {
    _audio.onFailure = _onAudioFailure;
    _audio.onAudibleStart = _onAudibleStart;
    _audio.onPlaybackProgress = _onPlaybackProgress;
    _audio.onPlaybackDrained = _onPlaybackDrained;
    _audio.onRouteChanged = _onRouteChanged;
    _audio.onRouteOptions = _onRouteOptions;
  }

  final LiveCallTransportFactory _transportFactory;
  final LiveCallMicrophone _microphone;
  final LiveCallAudioSink _audio;
  final LiveCallSafety _safety;
  final LiveCallDuplexGuard Function(bool echoCancellationAvailable)?
  _duplexFactory;
  final LiveCallHapticsDriver _haptics;
  final Duration connectTimeout;
  final bool serverOwnedTransport;

  /// Local, flag-gated interruption experiment. See
  /// [LiveCallInterruptAssist]; off in every default build.
  final LiveCallInterruptAssist interruptAssist;
  int? _assistCancelAtMs;
  int? _assistStreamEndAtMs;
  bool _streamEndDue = false;
  int _assistCancels = 0;
  int _assistStreamEnds = 0;

  /// Injectable monotonic clock for local speech detection and timing tests.
  /// Production uses the call stopwatch.
  final int Function()? clockMs;

  /// Build-time preparation (platform gate, App Check), run on every start so a
  /// transient setup failure can be retried without restarting the app. Returns
  /// content-free copy when the call must not start.
  final Future<String?> Function()? prepare;

  LiveCallStatus _status = LiveCallStatus.idle;
  bool _muted = false;
  bool _speaking = false;
  int? _reviewedPlaybackTurn;
  int _reviewedEchoUntilMs = -1;
  int _speakerEchoUntilMs = -1;
  // True once the platform reports that this turn's playback is actually
  // audible (the sink's `onAudibleStart`, sent when the playback head moves).
  // Queued chunks alone never set it.
  bool _audible = false;
  bool _blocked = false;
  String? _message;
  String? _notice;
  String? _crisisGuidance;
  final List<LiveCallLine> _lines = [];

  // One open line per speaker. User and model transcription arrive without a
  // guaranteed ordering, so they must not close each other's line: the user's
  // fragments stay one interim utterance until the turn boundary.
  int? _openUserLine;
  int? _openUserLineTurn;
  int? _maxSeenUserTurnId;
  int? _openModelLine;
  int? _openModelLineTurn;
  int? _suspectTurn;
  bool _suspectDropped = false;
  final Map<int, int> _userLineIdByTurn = <int, int>{};
  final Map<int, String> _userRawByTurn = <int, String>{};
  final Map<int, int> _modelLineIdByTurn = <int, int>{};
  final Map<int, String> _modelRawByTurn = <int, String>{};
  final Map<int, int> _lineTurnById = <int, int>{};
  final Set<int> _completedProviderTurns = <int>{};
  bool _pendingCutoffInterruptSent = false;
  // One caption for one logical utterance, assembled from Gemini's cumulative
  // interim snapshots and its finalized per-segment deltas.
  final LiveCallCaptionAssembler _caption = LiveCallCaptionAssembler();
  bool _captionFreshUtterance = false;
  String _spokenTurn = '';

  // The provider turn cancelled by the last barge-in. Late chunks of that reply
  // must not resume playback after the flush.
  int? _interruptedProviderTurnId;

  // The newest cancelled provider turn whose `turnComplete` already arrived.
  // A chunk of that turn arriving even later is still the cancelled reply.
  int? _closedCancelledTurnId;

  // True between an interruption and the `turnComplete` that closes the
  // cancelled model turn. That completion must not finalize the user's still-
  // open barge-in utterance.
  bool _interruptPending = false;

  // ---- Local speech detection and turn timing ------------------------------
  //
  // The provider's own VAD decides when a turn ends, but the UI must react to
  // the user immediately and the phone must stop a queued reply even when the
  // provider sends no interruption event. This detector runs on the frames that
  // are already streaming to the provider; it never holds them back.
  static const int _speechHoldMs = 160;
  static const int _silenceHoldMs = 700;
  static const int _absoluteSpeechFloor = 300;

  /// Soft speech: quieter than the normal floor, accepted only when it is
  /// sustained (~320 ms over five frames) and varies like a voice does, so a
  /// steady fan or hum never opens a turn. Not used while a reply plays (echo
  /// protection there is the residual-based threshold).
  static const int _softSpeechFloor = 150;
  static const int _softConfirmFrames = 5;
  static const int _softConfirmMs = 300;
  static const int _levelPublishMs = 80;

  /// A short utterance with no transcript yet may be a spoken "stop". Its reply
  /// is held at most this long after the local end of speech while the
  /// transcript catches up, so a stop's acknowledgement never plays.
  ///
  /// This is a client-added delay on the replacement reply after an
  /// interruption, so it is kept short: a standalone "stop" is well under a
  /// second of voice, and a stop recognized after its acknowledgement started
  /// playing still silences it at once (`_applyStop`).
  static const int _commandWaitMs = 900;
  static const int _shortUtteranceMs = 900;

  /// During playback with a platform echo canceller, the canceller's own
  /// double-talk suppression can attenuate the person's voice well below its
  /// normal level, which is why a first, ordinary-volume interruption could be
  /// missed. The threshold then follows the measured residual instead of the
  /// fixed idle floor, never below this.
  static const int _playbackSpeechFloor = 200;
  static const int _residualLearnFrames = 6;

  /// Speech this soon after a local end of speech, before any reply, is the
  /// same request resuming after a pause. Later speech is a new utterance.
  static const int _resumeWindowMs = 2500;

  /// A window already closed with `activityEnd` is not reopened by a blip.
  /// `activityStart` tells the provider to drop the reply it is preparing, so
  /// speech after the end must last this long before it may open a new window.
  /// A brief pause, residual echo or a stale callback lasts far less than a
  /// deliberate follow-up, which is still heard after this hold.
  static const int _reopenHoldMs = 400;

  /// Queued audio that has not become audible within this window on a route
  /// that reports audible playback is a silent route, not a slow reply.
  static const int _silentRouteMs = 3000;

  /// Upper bound for reply audio held while the person is still talking.
  static const int _maxHeldBytes = 24000 * 2 * 30;

  /// The provider only replies once its own VAD decided the person finished,
  /// so local speech that outlasts this is noise or echo, not a reason to keep
  /// a reply waiting.
  static const int _maxHoldWhileTalkingMs = 1500;

  final ValueNotifier<double> micLevel = ValueNotifier<double>(0);
  int _softFrames = 0;
  int? _softOnsetMs;
  int _softMin = 0;
  int _softMax = 0;
  int _softPeak = 0;
  int _softConfirmed = 0;
  // Provider words arrived for an utterance the local detector never heard.
  int _localMisses = 0;
  int _interimEvents = 0;
  double _noiseFloor = 80;
  int _voiceFrames = 0;
  bool _localSpeech = false;
  bool _waitingForFirstWords = false;
  bool _thinking = false;
  int _lastVoiceMs = 0;
  int _lastLevelMs = 0;

  // Candidate speech: voice frames seen but not yet confirmed as speech. The
  // utterance only begins (and gets a new id) when speech is confirmed, so a
  // haptic tick or a cough never consumes an utterance id or resets timing.
  int? _candidateOnsetMs;
  int? _candidateFirstSentAtMs;
  int _candidateFramesSent = 0;

  int _utteranceId = 0;
  int? _speechOnsetMs;
  bool _onsetKnown = false;
  int? _speechDetectedMs;
  int? _firstFrameSentAtMs;
  int? _lastVoiceFrameAtMs;
  int? _eosAtMs;
  int _eosCount = 0;
  int? _providerEosAtMs;
  int? _firstInterimAtMs;
  int? _firstReplyAudioReceivedAtMs;
  int? _firstAudiblePlaybackAtMs;
  int? _firstAudibleReplyAtMs;
  int? _cutoffAtMs;
  int? _firstNewAudioAtMs;
  int? _providerInterruptAtMs;
  int? _lastLocalCutoffAtMs;
  int _localCutoffs = 0;
  int _framesSinceOnset = 0;
  bool _cancelledAudioBlocked = false;
  bool _bargeInOnset = false;
  // The person kept talking after a local end of speech, before any reply.
  bool _resumedWhileWaiting = false;
  // A model reply (audio or transcript) arrived since the user's line opened,
  // so the next utterance starts a new transcript line.
  bool _replySinceUserLine = false;
  // A spoken command closed its utterance: the next utterance gets a new line,
  // but late fragments of the command itself stay on the command's line.
  bool _closeLineOnNextUtterance = false;
  // Transcript of the current utterance only; command recognition reads this,
  // never the whole transcript line.
  String _utteranceText = '';
  int _droppedChunks = 0;
  int _heldChunks = 0;

  // ---- Latency attribution (content-free) ----------------------------------
  //
  // These separate the client's own share of a slow reply from the provider's:
  // how long a received reply waited in the client hold, how much audio of the
  // cancelled reply the provider kept streaming after a cutoff (it is still
  // generating the old answer, so the new one has not started), and when the
  // cancelled turn finally closed.
  LiveCallTurnKind _turnKind = LiveCallTurnKind.fresh;
  int _staleAudioBytes = 0;
  int? _lastStaleAudioAtMs;
  int? _cancelledTurnCompleteAtMs;
  int? _firstInterimShownAtMs;
  int? _firstHearingShownAtMs;
  int? _lastTranscriptAtMs;
  int? _lastCaptionShownAtMs;
  int? _lastShownTextHash;
  int _captionChunks = 0;
  int _staleCaptionChunks = 0;
  int _captionUpdates = 0;
  int _captionRenders = 0;
  CaptionChunkKind? _lastCaptionKind;
  // Activity window of the last accepted caption chunk. A new window after a
  // natural pause is a word boundary even when the provider omits the space.
  int? _lastCaptionWindowIndex;
  int? _firstActivityEndWriteAtMs;
  int? _captionLingerUntilMs;
  Timer? _captionLingerTimer;

  // The person's line was finalized at a turn boundary, but provider
  // transcription can still correct it. Keep enough identity to route a late
  // correction back to that line instead of opening a second bubble.
  int? _lastUserLineIndex;
  int _lastUserLineUtteranceId = 0;
  int? _lastUserLineFinalizedAtMs;
  String _lastUserLineText = '';
  bool _lateUserLineOpen = false;
  Timer? _lateLineTimer;

  static const int _captionLingerMs = 2600;
  static const int _lateCorrectionWindowMs = 3000;
  int? _firstReplyPlayedAtMs;
  int? _submittedAtMs;
  // Per-turn send and receive marks (counts and times only, never audio or
  // text): what actually left for the provider, how evenly capture arrived,
  // and which transcript kind arrived first.
  int? _lastFrameSentAtMs;
  int _bytesSinceOnset = 0;
  int _micGapMaxMs = 0;
  int? _lastMicFrameAtMs;
  int? _firstFinalTranscriptAtMs;
  int? _firstInterimFieldAtMs;
  int? _firstModelTextAtMs;
  int? _firstModelTextShownAtMs;
  // Call-wide: frames streamed while a reply was playing (automatic mode
  // forwards the echo-cancelled microphone continuously), replies or words
  // withheld by turn gating, and pending replies cancelled by a new request.
  int _framesSentDuringPlayback = 0;
  int _pendingCancels = 0;
  int _suspectDrops = 0;
  int _staleWordsDropped = 0;
  bool _turnTimingLogged = true;
  int _audibleReplies = 0;
  int _lineIds = 0;

  // Possible missed barge-in: voice-like frames during playback that stayed
  // just under the threshold. Logged once per reply for device tuning.
  int _nearMissFrames = 0;
  int _nearMissMaxRms = 0;
  int _nearMissThreshold = 0;
  bool _nearMissLogged = false;

  // Residual microphone level while the reply plays and the person is quiet.
  // With a platform echo canceller this is what is actually left of the
  // speaker, measured, rather than estimated from the reply's loudness.
  double _residualFloor = 0;
  int _residualFrames = 0;

  // ---- Explicit speech boundaries (manual activity) ------------------------
  //
  // When the session negotiated manual mode, Gemini's own voice activity
  // detection is off. The local echo-aware detector decides: audio is sent
  // only inside `activityStart` … `activityEnd`, and frames captured while
  // speech is still a candidate wait in a small bounded pre-roll so the first
  // words survive the ~200 ms it takes to confirm speech.
  bool _manual = false;
  bool _activityOpen = false;
  final List<Uint8List> _preroll = [];
  int _prerollBytes = 0;

  /// About 1 s of 16 kHz PCM16: covers normal confirmation (~200 ms), the
  /// slower soft-speech confirmation (~320 ms) and ~245 ms capture cadence,
  /// without sending stale room noise.
  static const int _maxPrerollBytes = 16000 * 2;
  int? _activityStartAtMs; // first window of the current utterance
  int? _activityEndAtMs; // last window of the current utterance
  int? _activityEndWriteAtMs; // actual WebSocket write of activityEnd
  int? _interruptAckAtMs; // first acknowledgement matched to this utterance
  int? _interruptAckWindowStartMs;
  int _activityFramesSent = 0;
  int _reopenedWindows = 0;
  // Post-end blips stopped from reopening a closed window, and the once-per-
  // candidate log guard for them. Counted separately from real reopens.
  int _reopenSuppressed = 0;
  bool _reopenHoldLogged = false;

  // Every activityStart/activityEnd pair the call sent, with the provider
  // turn it could interrupt. An acknowledgement (`interrupted`) is matched
  // to the window that targeted its turn, never to "the latest start": a
  // resumed utterance's second start used to be paired with the first
  // start's acknowledgement and reported negative durations.
  final List<_ActivityWindow> _windows = [];
  final List<_ActivityWindow> _pendingStartWriteWindows = [];
  final List<_ActivityWindow> _pendingEndWriteWindows = [];
  final Set<String> _loggedDropKeys = <String>{};
  int _windowCount = 0;
  // Mirror of the transport's turn tagger: the provider turn that is (or
  // will be) generated next.
  int _providerCurrentTurn = 0;
  int _acksMatched = 0;
  int _acksUnattributed = 0;
  int _acksDuplicate = 0;
  int _acksAmbiguous = 0;
  int _activityStarts = 0;
  int _activityEnds = 0;

  /// The session uses explicit speech start/end.
  bool get manualActivity => _manual && isActive;

  /// Whether a voice activity is currently open on the session (tests).
  @visibleForTesting
  bool get debugActivityOpen => _activityOpen;

  // Sustained-call measurement: one sample per finished request.
  final List<_TurnSample> _turnSamples = [];
  int _callStalls = 0;

  /// Content-free per-call summary, comparing the first two turns with later
  /// ones. Also printed once when the call ends (debug builds).
  Map<String, int> get debugCallSummary {
    // Signed fields (a transcript may arrive before the local pause) keep
    // negative values; only the -1 "unknown" sentinel is excluded there.
    const signed = {'transcript_after_eos_ms'};
    int? median(Iterable<int> values, {bool isSigned = false}) {
      final list = values.where((v) => isSigned ? v != -1 : v >= 0).toList()
        ..sort();
      return list.isEmpty ? null : list[list.length ~/ 2];
    }

    int med(bool early, String key) =>
        median([
          for (final s in _turnSamples)
            if ((s.turn <= 2) == early) s.timing[key] ?? -1,
        ], isSigned: signed.contains(key)) ??
        -1;

    int count(bool Function(_TurnSample s) test) =>
        _turnSamples.where(test).length;
    return <String, int>{
      'manual': _manual ? 1 : 0,
      'turns': _turnSamples.length,
      'audible': count((s) => s.outcome == 'audible'),
      'no_reply': count((s) => s.outcome == 'no_reply'),
      'stalls': _callStalls,
      'missing_detect': count(
        (s) => (s.timing['local_detection_ms'] ?? -1) < 0,
      ),
      'missing_interim': count(
        (s) => (s.timing['first_interim_text_ms'] ?? -1) < 0,
      ),
      'missing_shown': count(
        (s) => (s.timing['first_interim_shown_ms'] ?? -1) < 0,
      ),
      'missing_eos': count((s) => (s.timing['local_eos_ms'] ?? -1) < 0),
      'missing_reply_audio': count(
        (s) => (s.timing['gap_eos_to_first_reply_audio_ms'] ?? -1) < 0,
      ),
      'missing_playback_start': count(
        (s) => (s.timing['gap_eos_to_audible_ms'] ?? -1) < 0,
      ),
      'stale_audible_events': _staleAudibleEvents,
      'soft_speech_confirmed': _softConfirmed,
      'local_detect_missed': _localMisses,
      'interim_transcripts': _interimEvents,
      'acks_matched': _acksMatched,
      'acks_unattributed': _acksUnattributed,
      'acks_duplicate': _acksDuplicate,
      'acks_ambiguous': _acksAmbiguous,
      'reopen_suppressed': _reopenSuppressed,
      'activity_starts': _activityStarts,
      'activity_ends': _activityEnds,
      'reopened_windows': _reopenedWindows,
      'frames_sent_during_playback': _framesSentDuringPlayback,
      'pending_cancels': _pendingCancels,
      'suspect_drops': _suspectDrops,
      'stale_words_dropped': _staleWordsDropped,
      'interrupt_assist': interruptAssist.index,
      'assist_cancels': _assistCancels,
      'assist_stream_ends': _assistStreamEnds,
      'early_first_transcript_ms': med(true, 'first_interim_text_ms'),
      'late_first_transcript_ms': med(false, 'first_interim_text_ms'),
      'early_eos_to_first_transcript_ms': med(true, 'transcript_after_eos_ms'),
      'late_eos_to_first_transcript_ms': med(false, 'transcript_after_eos_ms'),
      'early_caption_render_ms': med(true, 'gap_interim_received_to_shown_ms'),
      'late_caption_render_ms': med(false, 'gap_interim_received_to_shown_ms'),
      'early_client_hold_ms': med(true, 'client_hold_ms'),
      'late_client_hold_ms': med(false, 'client_hold_ms'),
      'early_mic_gap_max_ms': med(true, 'mic_gap_max_ms'),
      'late_mic_gap_max_ms': med(false, 'mic_gap_max_ms'),
      'early_first_shown_ms': med(true, 'first_interim_shown_ms'),
      'late_first_shown_ms': med(false, 'first_interim_shown_ms'),
      'early_eos_to_first_audio_ms': med(
        true,
        'gap_eos_to_first_reply_audio_ms',
      ),
      'late_eos_to_first_audio_ms': med(
        false,
        'gap_eos_to_first_reply_audio_ms',
      ),
      'early_eos_to_audible_ms': med(true, 'gap_eos_to_audible_ms'),
      'late_eos_to_audible_ms': med(false, 'gap_eos_to_audible_ms'),
      'early_packet_to_audible_ms': med(
        true,
        'gap_first_reply_audio_to_audible_ms',
      ),
      'late_packet_to_audible_ms': med(
        false,
        'gap_first_reply_audio_to_audible_ms',
      ),
    };
  }

  // The playback turn last announced with `beginReply`.
  int _announcedReplyTurn = -1;
  int? _audibleTurn;
  int _staleAudibleEvents = 0;

  // ---- Waiting for a reply that does not come ------------------------------
  static const int _stallMs = 10000;
  Timer? _stallTimer;
  bool _stalled = false;

  // ---- Spoken Stop / Continue ----------------------------------------------
  bool _paused = false;
  String? _pausedReply;
  int _commandUtteranceId = -1;
  // After a stop, every reply is dropped until the person starts a new
  // utterance, and turns at or below this id stay dropped afterwards (they
  // answer the stop itself).
  bool _dropUntilNewUtterance = false;
  int? _dropTurnFloor;
  int? _maxSeenTurnId;

  // The reply the current utterance cut off, for "continue".
  int? _cutReplyUtteranceId;
  String? _cutReplyHeard;

  // Reply audio that arrived while the person was still talking, or while a
  // short utterance could still be a "stop". Played in order once released.
  final List<(Uint8List, int?)> _held = [];
  int _heldBytes = 0;
  int? _heldSinceMs;
  Timer? _holdTimer;

  // Audible-playback accounting for the current playback turn.
  int _turnReceivedBytes = 0;
  int? _audibleSinceMs;

  // Word-to-audio synchronization for the active companion reply.
  int? _syncLineId;
  int? _syncPlaybackTurnId;
  int? _syncProviderTurnId;
  int _syncTurnBytes = 0;
  bool _syncTurnComplete = false;
  bool _syncDrained = false;
  bool _syncAudible = false;
  int? _syncAudibleAtMs;
  int _syncNativePlayedMs = 0;
  int? _syncNativeProgressAtMs;
  bool _syncHasNativeProgress = false;
  int _syncRevealedChars = 0;
  String? _syncLeadText;
  int _syncLeadDisplayLength = 0;
  final List<({int chars, double audioMs})> _syncCheckpoints = [];
  Timer? _syncTimer;
  Timer? _syncFallbackTimer;
  final Map<int, int> _frozenSyncLengths = <int, int>{};

  // ---- Route ---------------------------------------------------------------
  bool _routeProblem = false;
  Timer? _silentRouteTimer;
  List<String> _availableRoutes = const [];
  String _routePreference = 'auto';
  String _inputRoute = 'unknown';

  LiveCallTransport? _transport;
  StreamSubscription<LiveCallEvent>? _events;
  StreamSubscription<Uint8List>? _mic;
  LiveCallDuplexGuard? _duplex;
  bool _echoCancellationAvailable = true;
  int _framesCaptured = 0;
  String _outputRoute = 'unknown';
  final Stopwatch _callClock = Stopwatch();
  int _speakingSinceMs = 0;
  int _playbackTurnId = 0;
  int? _providerTurnId;
  bool _providerTurnComplete = false;
  bool _playbackDrained = false;
  Future<void>? _releaseFuture;
  int _generation = 0;
  int _interruptions = 0;
  bool _disposed = false;

  LiveCallStatus get status => _status;
  bool get isActive =>
      _status == LiveCallStatus.active || _status == LiveCallStatus.muted;
  bool get isConnecting => _status == LiveCallStatus.connecting;
  bool get muted => _muted;

  /// Whether the active transport accepts typed user messages.
  bool get supportsTypedMessages =>
      isActive && (_transport?.supportsTypedMessages ?? false);

  bool get speaking => _speaking;
  @visibleForTesting
  int get debugPlaybackTurnId => _playbackTurnId;

  @visibleForTesting
  LiveCallTransport Function() get debugTransportFactory => _transportFactory;

  /// Speaking *and* actually audible on the device. The call screen uses this
  /// for the glow so the orb cannot celebrate a queued chunk that has not been
  /// heard yet. A sink without an audible-start signal falls back to queued.
  bool get audibleSpeaking =>
      _speaking && (_audible || !_audio.reportsAudibleStart);

  /// The one state the central visual should follow. Speaking means audible
  /// playback; queued but unheard audio still reads as Thinking.
  LiveCallActivity get activity => switch (_status) {
    LiveCallStatus.idle => LiveCallActivity.idle,
    LiveCallStatus.connecting => LiveCallActivity.connecting,
    LiveCallStatus.reconnecting => LiveCallActivity.connecting,
    LiveCallStatus.muted => LiveCallActivity.muted,
    LiveCallStatus.disconnected => LiveCallActivity.ended,
    LiveCallStatus.ended => LiveCallActivity.ended,
    LiveCallStatus.failed => LiveCallActivity.failed,
    LiveCallStatus.active when audibleSpeaking => LiveCallActivity.speaking,
    LiveCallStatus.active when _localSpeech => LiveCallActivity.hearing,
    LiveCallStatus.active when _speaking || _thinking || _held.isNotEmpty =>
      LiveCallActivity.thinking,
    LiveCallStatus.active when _paused => LiveCallActivity.paused,
    LiveCallStatus.active => LiveCallActivity.listening,
  };

  /// Explicit signals exposed for UI feedback and screen accessibility.
  bool get isLocalSpeech => _localSpeech;
  bool get waitingForFirstWords =>
      isActive &&
      !_muted &&
      (_localSpeech || (_waitingForFirstWords && _thinking)) &&
      _caption.text.trim().isEmpty &&
      (liveCaptionLine?.text.trim().isEmpty ?? true);
  bool get hasInterimTranscript => _caption.text.isNotEmpty;
  String get interimTranscript => _caption.text;

  /// The line whose words are still being assembled, if any. The screen uses
  /// this instead of `lines.last`: a reply can be appended before the user's
  /// own (late) transcription arrives, and the caption must still follow the
  /// person's words.
  LiveCallLine? get liveCaptionLine => _openUserLine == null
      ? null
      : (_openUserLine! < _lines.length ? _lines[_openUserLine!] : null);

  /// The person's live words, or empty when there is nothing to show. The
  /// screen draws its own honest "Hearing you" placeholder while [isLocalSpeech]
  /// is true and this is empty.
  String get liveCaption => showsLiveUserCaption ? _caption.text.trim() : '';

  /// True while the current caption should stay visible: the person is still
  /// speaking, a reply is being prepared, or the first (possibly late) words
  /// just arrived while the reply was already playing. The linger makes the
  /// words readable even when the transcript landed after the answer started;
  /// it never keeps a stale question on screen forever.
  bool get showsLiveUserCaption {
    final line = liveCaptionLine;
    if (line == null || line.text.trim().isEmpty) return false;
    if (activity == LiveCallActivity.hearing ||
        activity == LiveCallActivity.thinking) {
      return true;
    }
    final until = _captionLingerUntilMs;
    return until != null && _nowMs() < until;
  }

  bool get isWaitingForReply =>
      (_thinking || _held.isNotEmpty || _speaking) && !audibleSpeaking;
  bool get isAudiblePlayback => audibleSpeaking;
  bool get isReconnecting => _status == LiveCallStatus.reconnecting;
  bool get hasConfirmedConnectionFailure =>
      _status == LiveCallStatus.failed ||
      (_status == LiveCallStatus.disconnected && _message != null);

  /// A standalone "stop" was recognized; the call keeps listening.
  bool get paused => _paused && isActive;

  /// The last complete thought the person heard before they said "stop", when
  /// there is one. Shown as context only; "continue" asks the companion to
  /// carry on from the conversation, it never replays cancelled audio.
  String? get pausedReply => _paused ? _pausedReply : null;

  /// Content-free route of the call audio: `speaker`, `bluetooth`, `headset`,
  /// `earpiece` or `unknown`.
  String get outputRoute => _outputRoute;
  bool get bluetoothActive => isActive && _outputRoute == 'bluetooth';

  /// Reply audio is queued but the device is not playing it. The screen offers
  /// to move the call to the phone speaker.
  bool get routeProblem => _routeProblem && isActive;

  /// Routes the platform currently offers for the call (`speaker`,
  /// `bluetooth`, `headset`, `earpiece`), as reported by the plugin.
  List<String> get availableRoutes => _availableRoutes;

  /// `auto` follows an attached headset; anything else is the person's
  /// explicit choice and is kept when headsets come and go.
  String get routePreference => _routePreference;

  /// Where the microphone is actually capturing from, when the platform says.
  String get inputRoute => _inputRoute;

  /// A headset is attached but the person explicitly chose the speaker: the
  /// screen offers a one-tap switch instead of moving the call on its own.
  bool get headsetAvailableWhileOnSpeaker =>
      isActive &&
      _routePreference == 'speaker' &&
      _outputRoute == 'speaker' &&
      (_availableRoutes.contains('bluetooth') ||
          _availableRoutes.contains('headset'));

  /// Recovery action for a silent route: play through the phone speaker.
  Future<void> useSpeaker() => selectRoute('speaker');

  /// Moves the call to [route] (`speaker`, `bluetooth`, `headset`) or back to
  /// following attached headsets (`auto`). The confirmed route arrives from
  /// the platform afterwards; the chip never shows a route before that.
  Future<void> selectRoute(String route) async {
    _routeProblem = false;
    _silentRouteTimer?.cancel();
    _routePreference = route;
    _logEventTiming('route_select', <String, int>{
      'speaker': route == 'speaker' ? 1 : 0,
      'bluetooth': route == 'bluetooth' ? 1 : 0,
      'auto': route == 'auto' ? 1 : 0,
    });
    _notify();
    try {
      await _audio.setRoutePreference(route);
    } catch (_) {}
    // A reply already queued gets a fresh chance on the new route.
    if (_speaking && !_audible) _armSilentRouteCheck();
  }

  /// Recovery when the reply is silent on the route that is already selected:
  /// asks the platform to set up the same route again.
  Future<void> retryRoute() => selectRoute(_routePreference);

  /// A request was submitted (spoken pause or typed message) and nothing has
  /// started playing for [_stallMs]. The screen says so plainly and offers to
  /// ask again or reconnect, instead of an endless "Thinking".
  bool get replyStalled => _stalled && isActive;

  /// "Ask again": stop waiting for this reply and go back to listening. A reply
  /// that still arrives later plays normally.
  void dismissStall() {
    if (!_stalled) return;
    _stalled = false;
    _thinking = false;
    _stallTimer?.cancel();
    _notify();
  }

  /// Opens a fresh voice session and keeps the words already on screen. The
  /// provider's conversation context does not carry over to a new session.
  Future<void> reconnect() async {
    if (_disposed) return;
    _logEventTiming('reconnect', <String, int>{
      'utterance_id': _utteranceId,
      'stalled': _stalled ? 1 : 0,
    });
    await end(status: LiveCallStatus.ended);
    await start(keepTranscript: true);
  }

  /// Sends a typed message on the same live session, as one turn.
  ///
  /// Typed and spoken input share one transcript and one provider context. A
  /// message sent while a reply is playing or still being generated stops that
  /// reply at once (exactly like speaking over it), its late audio is dropped,
  /// and only the answer to the typed message plays. Works while muted.
  /// Returns false when nothing was sent.
  Future<bool> sendTypedMessage(String text) async {
    final message = text.trim();
    if (_disposed || !isActive || message.isEmpty || _blocked) return false;
    final transport = _transport;
    if (transport == null) return false;
    if (!transport.supportsTypedMessages) return false;
    if (_safety.isCrisis(message)) {
      _addTypedLine(message);
      unawaited(_endForCrisis(message));
      return true;
    }
    final now = _nowMs();
    // A typed turn never overlaps an open voice turn.
    _closeActivity(now, reason: 'typed');
    _clearPreroll();
    final cutReply = _speaking || _held.isNotEmpty || _thinking;
    if (_speaking) {
      final playedMs = _currentPlaybackPositionMs();
      final interruptedTurn = _providerTurnId;
      _interruptions++;
      _cancelledAudioBlocked = true;
      _interruptedProviderTurnId = interruptedTurn ?? 0;
      if (!_providerTurnComplete) _interruptPending = true;
      _sendInterruptForActiveTurn(playedMs, turnId: interruptedTurn);
      _stopPlayback();
    }
    if (_held.isNotEmpty) _clearHeld(countAsDropped: true);
    if (_thinking) {
      // The pending spoken request is superseded: whatever the provider was
      // preparing for it must not play after the typed message. Anything at
      // A client turn interrupts any generation in progress (the provider then
      // sends `interrupted`); audio already received for it is dropped here.
      if (_held.isNotEmpty) _cancelPendingReply(reason: 'typed');
    }
    // A typed message is a new request: it ends a spoken pause and any
    // pending acknowledgement drop, and the next spoken words start a new line.
    _paused = false;
    _pausedReply = null;
    _dropUntilNewUtterance = false;
    _localSpeech = false;
    _voiceFrames = 0;
    _candidateOnsetMs = null;
    _setMicLevel(0);
    _beginUtterance(now, known: true, kind: LiveCallTurnKind.typed);
    _finalizeUserLine();
    _finalizeModelLine();
    _addTypedLine(message);
    _closeLineOnNextUtterance = true;
    _replySinceUserLine = false;
    _commandUtteranceId = _utteranceId;
    _utteranceText = message;
    _eosAtMs = now;
    _submittedAtMs = now;
    _eosCount = 1;
    _thinking = true;
    _notice = null;
    _armStallTimer();
    _logEventTiming('typed', <String, int>{
      'utterance_id': _utteranceId,
      'cut_reply': cutReply ? 1 : 0,
      'muted': _muted ? 1 : 0,
    });
    _notify();
    final sent = await transport.sendText(message);
    if (!sent && !_disposed && isActive) {
      _thinking = false;
      _stallTimer?.cancel();
      _notice = _typedFailedCopy;
      _notify();
    }
    return sent;
  }

  void _addTypedLine(String message) {
    _linesVersion++;
    _lines.add(
      LiveCallLine(fromUser: true, text: message, typed: true, id: ++_lineIds),
    );
  }

  /// The screen calls this right after a frame that shows the person's words,
  /// so "received" and "displayed" are measured separately for every update.
  void noteCaptionShown() {
    final text = _caption.text.trim();
    if (text.isEmpty || _firstInterimAtMs == null) return;
    final now = _nowMs();
    if (_lastShownTextHash == text.hashCode) return;
    _lastShownTextHash = text.hashCode;
    _lastCaptionShownAtMs = now;
    _captionRenders++;
    final first = _firstInterimShownAtMs == null;
    _firstInterimShownAtMs ??= now;
    _logEventTiming(
      first ? 'first_interim_shown' : 'caption_shown',
      <String, int>{
        'utterance_id': _utteranceId,
        'window': _windows.isEmpty ? -1 : _windows.last.index,
        'provider_turn_id': _providerTurnId ?? -1,
        'playback_turn_id': _playbackTurnId,
        'at_ms': now,
        'since_received_ms': now - (_lastTranscriptAtMs ?? _firstInterimAtMs!),
        'since_first_received_ms': now - _firstInterimAtMs!,
        'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
        'text_len': text.length,
        'render': _captionRenders,
      },
    );
  }

  /// The screen drew the honest placeholder from confirmed local speech before
  /// any real words arrived. Counted once per utterance, content-free.
  void noteHearingShown() {
    if (_firstHearingShownAtMs != null || !waitingForFirstWords) return;
    final now = _nowMs();
    _firstHearingShownAtMs = now;
    _logEventTiming('hearing_shown', <String, int>{
      'utterance_id': _utteranceId,
      'window': _windows.isEmpty ? -1 : _windows.last.index,
      'provider_turn_id': _providerTurnId ?? -1,
      'at_ms': now,
      'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
      'since_detection_ms': _speechDetectedMs == null
          ? -1
          : now - _speechDetectedMs!,
    });
  }

  /// The screen calls this after a frame that drew the companion's words for
  /// the current request, so provider text latency and drawing are separate.
  void noteModelTextShown() {
    if (_firstModelTextAtMs == null || _firstModelTextShownAtMs != null) return;
    _firstModelTextShownAtMs = _nowMs();
    _logEventTiming('first_model_text_shown', <String, int>{
      'utterance_id': _utteranceId,
      'since_received_ms': _firstModelTextShownAtMs! - _firstModelTextAtMs!,
    });
  }

  void _armStallTimer() {
    _stallTimer?.cancel();
    _stalled = false;
    final utterance = _utteranceId;
    _stallTimer = Timer(const Duration(milliseconds: _stallMs), () {
      _stallTimer = null;
      if (_disposed || !isActive || utterance != _utteranceId) return;
      if (_speaking || _localSpeech || !_thinking) return;
      _stalled = true;
      _logEventTiming('reply_stalled', <String, int>{
        'utterance_id': _utteranceId,
        'kind': _turnKind.index,
        'stale_audio_ms': _staleAudioBytes ~/ 48,
        'since_submit_ms': _submittedAtMs == null
            ? -1
            : _nowMs() - _submittedAtMs!,
      });
      _logTurnTiming(outcome: 'stalled');
      _notify();
    });
  }

  /// Debug-only event timings and counters, for the *current* utterance. -1
  /// means unknown (not observed), never zero. Absolute times use the call
  /// clock; most `*_ms` values are relative to captured speech onset;
  /// `first_audible_reply_ms` and `first_audible_playback_ms` are relative to
  /// local end of speech. No text, audio, tokens or URLs ever enter this map.
  Map<String, int> get debugTiming {
    final onset = _onsetKnown ? _speechOnsetMs : null;
    int sinceOnset(int? at) => at == null || onset == null ? -1 : at - onset;
    int between(int? from, int? to) =>
        from == null || to == null ? -1 : to - from;
    final firstAudioReceivedMs = sinceOnset(_firstReplyAudioReceivedAtMs);
    final firstAudiblePlaybackMs = between(_eosAtMs, _firstAudiblePlaybackAtMs);

    return <String, int>{
      'utterance_id': _utteranceId,
      'provider_turn_id': _providerTurnId ?? -1,
      'playback_turn_id': _playbackTurnId,
      'speech_onset_ms': onset ?? -1,
      'captured_speech_onset_ms': onset ?? -1,
      'local_detection_ms': sinceOnset(_speechDetectedMs),
      'speech_detected_ms': sinceOnset(_speechDetectedMs),
      'speech_detect_ms': sinceOnset(_speechDetectedMs),
      'first_mic_frame_sent_ms': sinceOnset(_firstFrameSentAtMs),
      'first_frame_sent_ms': sinceOnset(_firstFrameSentAtMs),
      'first_frame_ms': sinceOnset(_firstFrameSentAtMs),
      'last_voice_frame_ms': sinceOnset(_lastVoiceFrameAtMs),
      'local_eos_ms': sinceOnset(_eosAtMs),
      'eos_ms': sinceOnset(_eosAtMs),
      'eos_count': _eosCount,
      'provider_eos_ms': sinceOnset(_providerEosAtMs),
      'first_interim_text_ms': sinceOnset(_firstInterimAtMs),
      'first_interim_ms': sinceOnset(_firstInterimAtMs),
      'first_reply_audio_received_ms': firstAudioReceivedMs,
      'first_new_audio_ms': sinceOnset(_firstNewAudioAtMs),
      'first_audible_playback_ms': firstAudiblePlaybackMs,
      'first_audible_reply_ms': firstAudiblePlaybackMs,
      'local_cutoff_ms': sinceOnset(_lastLocalCutoffAtMs),
      'cutoff_ms': sinceOnset(_cutoffAtMs),
      'provider_interrupt_ms': sinceOnset(_providerInterruptAtMs),
      'local_cutoffs': _localCutoffs,
      'frames_sent': _framesSinceOnset,
      'frames_since_onset': _framesSinceOnset,
      'held_chunks': _heldChunks,
      'dropped_chunks': _droppedChunks,
      'gap_onset_to_detection_ms': sinceOnset(_speechDetectedMs),
      'gap_onset_to_first_frame_ms': sinceOnset(_firstFrameSentAtMs),
      // Frames stream from the first captured frame, before detection
      // confirms speech, so this is 0 unless the echo guard withheld them.
      'gap_detection_to_first_frame_ms':
          _speechDetectedMs == null || _firstFrameSentAtMs == null
          ? -1
          : math.max(0, _firstFrameSentAtMs! - _speechDetectedMs!),
      'gap_first_frame_to_interim_ms': between(
        _firstFrameSentAtMs,
        _firstInterimAtMs,
      ),
      'gap_interim_to_eos_ms': between(_firstInterimAtMs, _eosAtMs),
      'gap_eos_to_first_reply_audio_ms': between(
        _eosAtMs,
        _firstReplyAudioReceivedAtMs,
      ),
      'gap_first_reply_audio_to_audible_ms': between(
        _firstReplyAudioReceivedAtMs,
        _firstAudiblePlaybackAtMs,
      ),
      'gap_eos_to_audible_ms': between(_eosAtMs, _firstAudiblePlaybackAtMs),
      'turn_kind': _turnKind.index,
      'first_interim_shown_ms': sinceOnset(_firstInterimShownAtMs),
      'gap_interim_received_to_shown_ms': between(
        _firstInterimAtMs,
        _firstInterimShownAtMs,
      ),
      'first_hearing_shown_ms': sinceOnset(_firstHearingShownAtMs),
      'gap_onset_to_hearing_shown_ms': sinceOnset(_firstHearingShownAtMs),
      'gap_detection_to_hearing_shown_ms': between(
        _speechDetectedMs,
        _firstHearingShownAtMs,
      ),
      'last_transcript_ms': sinceOnset(_lastTranscriptAtMs),
      'last_caption_shown_ms': sinceOnset(_lastCaptionShownAtMs),
      'gap_last_transcript_to_shown_ms': between(
        _lastTranscriptAtMs,
        _lastCaptionShownAtMs,
      ),
      'caption_open': _openUserLine == null ? 0 : 1,
      'caption_chunks': _captionChunks,
      'caption_stale_chunks': _staleCaptionChunks,
      'caption_updates': _captionUpdates,
      'caption_renders': _captionRenders,
      'caption_delta_chunks': _caption.count(CaptionChunkKind.delta),
      'caption_snapshot_chunks': _caption.count(CaptionChunkKind.snapshot),
      'caption_correction_chunks': _caption.count(CaptionChunkKind.correction),
      'caption_repeat_chunks': _caption.count(CaptionChunkKind.repeat),
      'last_caption_kind': _lastCaptionKind?.index ?? -1,
      'client_hold_ms': between(
        _firstReplyAudioReceivedAtMs,
        _firstReplyPlayedAtMs,
      ),
      'stale_audio_ms': _staleAudioBytes ~/ 48,
      'last_stale_audio_ms': sinceOnset(_lastStaleAudioAtMs),
      'cancelled_turn_complete_ms': sinceOnset(_cancelledTurnCompleteAtMs),
      'manual_activity': _manual ? 1 : 0,
      'activity_start_ms': sinceOnset(_activityStartAtMs),
      'activity_end_ms': sinceOnset(_activityEndAtMs),
      'activity_end_write_ms': sinceOnset(_activityEndWriteAtMs),
      'first_activity_end_write_ms': sinceOnset(_firstActivityEndWriteAtMs),
      'gap_eos_to_activity_end_write_ms': between(
        _eosAtMs,
        _activityEndWriteAtMs,
      ),
      'gap_activity_end_write_to_first_interim_ms': between(
        _activityEndWriteAtMs,
        _firstInterimAtMs,
      ),
      // Raw marks of the window that actually ended the request. A reopened
      // utterance has more than one window; the first window's end says
      // nothing about when this request's words could be transcribed.
      'window_start_ms': _windows.isEmpty
          ? -1
          : sinceOnset(_windows.last.startAtMs),
      'window_start_write_ms': _windows.isEmpty
          ? -1
          : sinceOnset(_windows.last.startWriteAtMs),
      'window_end_ms': _windows.isEmpty
          ? -1
          : sinceOnset(_windows.last.endAtMs),
      'window_end_write_ms': _windows.isEmpty
          ? -1
          : sinceOnset(_windows.last.endWriteAtMs),
      'gap_window_end_to_write_ms': _windows.isEmpty
          ? -1
          : between(_windows.last.endAtMs, _windows.last.endWriteAtMs),
      // Matched to its own activity window; -1 when not attributable.
      'interrupt_ack_ms': between(
        _interruptAckWindowStartMs,
        _interruptAckAtMs,
      ),
      'activity_starts': _activityStarts,
      'activity_ends': _activityEnds,
      'reopened_windows': _reopenedWindows,
      // Which provider turn the latest start could cancel; -1 when none.
      'activity_start_target_turn': _windows.isEmpty
          ? -1
          : (_windows.last.targetTurn ?? -1),
      'gap_activity_end_to_first_reply_audio_ms': between(
        _activityEndAtMs,
        _firstReplyAudioReceivedAtMs,
      ),
      'gap_activity_end_write_to_first_reply_audio_ms': between(
        _activityEndWriteAtMs,
        _firstReplyAudioReceivedAtMs,
      ),
      // Send side: when the last frame of this request left, how much went.
      'last_frame_sent_ms': sinceOnset(_lastFrameSentAtMs),
      'bytes_sent': _bytesSinceOnset,
      'gap_last_frame_to_eos_ms': between(_lastFrameSentAtMs, _eosAtMs),
      // Longest gap between two captured microphone frames in this request.
      // Capture cadence is ~64 ms; a large value means capture or the Dart
      // event loop stalled, not the provider.
      'mic_gap_max_ms': _micGapMaxMs,
      // Which provider transcript arrived first, and when.
      'first_final_transcript_ms': sinceOnset(_firstFinalTranscriptAtMs),
      'first_interim_field_ms': sinceOnset(_firstInterimFieldAtMs),
      'transcript_after_eos_ms': between(_eosAtMs, _firstInterimAtMs),
      // Barge-in: local cutoff to the provider's own interruption event.
      'gap_cutoff_to_provider_interrupt_ms': between(
        _lastLocalCutoffAtMs ?? _cutoffAtMs,
        _providerInterruptAtMs,
      ),
      'gap_provider_interrupt_to_first_reply_audio_ms': between(
        _providerInterruptAtMs,
        _firstReplyAudioReceivedAtMs,
      ),
      // Companion words: received and first drawn.
      'first_model_text_ms': sinceOnset(_firstModelTextAtMs),
      'gap_model_text_to_shown_ms': between(
        _firstModelTextAtMs,
        _firstModelTextShownAtMs,
      ),
      'gap_eos_to_first_model_text_ms': between(_eosAtMs, _firstModelTextAtMs),
      // Flag-gated interruption experiment; -1 when not sent.
      'assist_cancel_ms': sinceOnset(_assistCancelAtMs),
      'gap_assist_cancel_to_provider_interrupt_ms': between(
        _assistCancelAtMs,
        _providerInterruptAtMs,
      ),
      'assist_stream_end_ms': sinceOnset(_assistStreamEndAtMs),
    };
  }

  int _nowMs() => clockMs?.call() ?? _callClock.elapsedMilliseconds;

  /// The waveform level is a view detail; a late release callback must never
  /// touch the notifier after the controller is disposed.
  void _setMicLevel(double value) {
    if (_disposed) return;
    micLevel.value = value;
  }

  /// Clears local detection, commands and timing for a new call. The mic level
  /// notifier is reused so the screen can keep listening to one stable object.
  void _resetSpeechState() {
    _reviewedPlaybackTurn = null;
    _reviewedEchoUntilMs = -1;
    _speakerEchoUntilMs = -1;
    _noiseFloor = 80;
    _voiceFrames = 0;
    _localSpeech = false;
    _waitingForFirstWords = false;
    _thinking = false;
    _lastVoiceMs = 0;
    _lastLevelMs = 0;
    _utteranceId = 0;
    _cancelledAudioBlocked = false;
    _bargeInOnset = false;
    _candidateOnsetMs = null;
    _candidateFirstSentAtMs = null;
    _candidateFramesSent = 0;
    _replySinceUserLine = false;
    _closeLineOnNextUtterance = false;
    _paused = false;
    _pausedReply = null;
    _commandUtteranceId = -1;
    _dropUntilNewUtterance = false;
    _dropTurnFloor = null;
    _maxSeenTurnId = null;
    _cutReplyUtteranceId = null;
    _cutReplyHeard = null;
    _clearHeld();
    _turnReceivedBytes = 0;
    _audibleSinceMs = null;
    _routeProblem = false;
    _silentRouteTimer?.cancel();
    _silentRouteTimer = null;
    _availableRoutes = const [];
    _routePreference = 'auto';
    _inputRoute = 'unknown';
    _residualFloor = 0;
    _residualFrames = 0;
    _nearMissFrames = 0;
    _nearMissMaxRms = 0;
    _nearMissThreshold = 0;
    _nearMissLogged = false;
    _turnKind = LiveCallTurnKind.fresh;
    _turnTimingLogged = true;
    _manual = false;
    _activityOpen = false;
    _clearPreroll();
    _activityStarts = 0;
    _activityEnds = 0;
    _reopenedWindows = 0;
    _reopenSuppressed = 0;
    _reopenHoldLogged = false;
    _windows.clear();
    _windowCount = 0;
    _turnSamples.clear();
    _callStalls = 0;
    _suspectTurn = null;
    _suspectDropped = false;
    _softFrames = 0;
    _softOnsetMs = null;
    _softConfirmed = 0;
    _localMisses = 0;
    _interimEvents = 0;
    _caption.reset();
    _captionFreshUtterance = false;
    _lastUserLineIndex = null;
    _lastUserLineText = '';
    _lastUserLineUtteranceId = 0;
    _lastUserLineFinalizedAtMs = null;
    _lateLineTimer?.cancel();
    _captionLingerTimer?.cancel();
    _captionLingerUntilMs = null;
    _lastShownTextHash = null;
    _staleAudibleEvents = 0;
    _providerCurrentTurn = 0;
    _closedCancelledTurnId = null;
    _acksMatched = 0;
    _acksUnattributed = 0;
    _acksDuplicate = 0;
    _acksAmbiguous = 0;
    _audibleReplies = 0;
    _framesSentDuringPlayback = 0;
    _pendingCancels = 0;
    _suspectDrops = 0;
    _staleWordsDropped = 0;
    _assistCancels = 0;
    _assistStreamEnds = 0;
    _streamEndDue = false;
    _lastMicFrameAtMs = null;
    _resetUtteranceTiming();
    _setMicLevel(0);
  }

  /// Resets per-utterance timing so consecutive turns in the same call report
  /// independent measurements. Call-wide counters stay intact.
  void _resetUtteranceTiming() {
    _speechOnsetMs = null;
    _onsetKnown = false;
    _speechDetectedMs = null;
    _firstFrameSentAtMs = null;
    _lastVoiceFrameAtMs = null;
    _eosAtMs = null;
    _eosCount = 0;
    _providerEosAtMs = null;
    _firstInterimAtMs = null;
    _firstReplyAudioReceivedAtMs = null;
    _firstAudiblePlaybackAtMs = null;
    _firstAudibleReplyAtMs = null;
    _cutoffAtMs = null;
    _firstNewAudioAtMs = null;
    _providerInterruptAtMs = null;
    _lastLocalCutoffAtMs = null;
    _localCutoffs = 0;
    _framesSinceOnset = 0;
    _bargeInOnset = false;
    _resumedWhileWaiting = false;
    _utteranceText = '';
    _heldChunks = 0;
    _droppedChunks = 0;
    _staleAudioBytes = 0;
    _lastStaleAudioAtMs = null;
    _activityStartAtMs = null;
    _activityEndAtMs = null;
    _activityEndWriteAtMs = null;
    _interruptAckAtMs = null;
    _interruptAckWindowStartMs = null;
    _activityFramesSent = 0;
    _reopenedWindows = 0;
    _reopenHoldLogged = false;
    _cancelledTurnCompleteAtMs = null;
    _firstInterimShownAtMs = null;
    _firstReplyPlayedAtMs = null;
    _submittedAtMs = null;
    _lastFrameSentAtMs = null;
    _bytesSinceOnset = 0;
    _micGapMaxMs = 0;
    _firstFinalTranscriptAtMs = null;
    _firstInterimFieldAtMs = null;
    _firstModelTextAtMs = null;
    _firstModelTextShownAtMs = null;
    _assistCancelAtMs = null;
    _assistStreamEndAtMs = null;
    _stalled = false;
    _stallTimer?.cancel();
    _stallTimer = null;
    // Per-utterance caption measurement. The assembled words are reset by
    // `_beginUtterance`, which must run after any stale-caption capture.
    _caption.reset();
    _captionFreshUtterance = false;
    _waitingForFirstWords = false;
    _firstHearingShownAtMs = null;
    _lastTranscriptAtMs = null;
    _lastCaptionShownAtMs = null;
    _lastShownTextHash = null;
    _captionChunks = 0;
    _staleCaptionChunks = 0;
    _captionUpdates = 0;
    _captionRenders = 0;
    _lastCaptionKind = null;
    _lastCaptionWindowIndex = null;
    _firstActivityEndWriteAtMs = null;
    _captionLingerUntilMs = null;
    _captionLingerTimer?.cancel();
    _lateLineTimer?.cancel();
  }

  String? get message => _message;
  String? get notice => _notice;
  String? get crisisGuidance => _crisisGuidance;

  /// A snapshot of the transcript. Rebuilt only after the transcript changed,
  /// so a screen rebuilding on every mic-level or state notification does not
  /// copy the whole (growing) transcript each time.
  List<LiveCallLine> get lines {
    final cached = _linesSnapshot;
    if (cached != null && _linesSnapshotVersion == _linesVersion) {
      return cached;
    }
    _linesSnapshotVersion = _linesVersion;
    return _linesSnapshot = List<LiveCallLine>.unmodifiable(_lines);
  }

  /// Transcript lines with active companion replies paced word-by-word in sync
  /// with audible playback when the sink reports audible start.
  List<LiveCallLine> get visibleLines {
    if (!_audio.reportsAudibleStart && _frozenSyncLengths.isEmpty) {
      return lines;
    }
    final cached = _visibleLinesSnapshot;
    if (cached != null &&
        _visibleLinesSnapshotVersion ==
            _linesVersion + _visibleLinesVersion * 1000003) {
      return cached;
    }
    _visibleLinesSnapshotVersion =
        _linesVersion + _visibleLinesVersion * 1000003;
    final out = <LiveCallLine>[];
    for (final line in _lines) {
      if (line.fromUser) {
        out.add(line);
        continue;
      }
      if (line.id == _syncLineId) {
        final len = _syncRevealedChars.clamp(0, line.text.length);
        if (len == 0 && (_syncTurnBytes > 0 || !_syncTurnComplete)) {
          continue;
        }
        out.add(
          len == line.text.length
              ? line
              : line.copyWith(text: line.text.substring(0, len)),
        );
        continue;
      }
      final frozenLen = _frozenSyncLengths[line.id];
      if (frozenLen != null) {
        final len = frozenLen.clamp(0, line.text.length);
        if (len == 0) continue;
        out.add(
          len == line.text.length
              ? line
              : line.copyWith(text: line.text.substring(0, len)),
        );
        continue;
      }
      out.add(line);
    }
    return _visibleLinesSnapshot = List<LiveCallLine>.unmodifiable(out);
  }

  List<LiveCallLine>? _linesSnapshot;
  int _linesVersion = 0;
  int _linesSnapshotVersion = -1;
  List<LiveCallLine>? _visibleLinesSnapshot;
  int _visibleLinesVersion = 0;
  int _visibleLinesSnapshotVersion = -1;
  int? _lastModelLineId;
  int? _lastModelLineTurn;

  /// Number of barge-in signals handled, for tests and a UI hint.
  int get interruptions => _interruptions;

  /// Whether this device is running without a platform echo canceller, so the
  /// call is filtering the companion's own playback out of the microphone. The
  /// screen uses this to suggest headphones, which make barge-in more reliable.
  bool get echoLimited => isActive && !_echoCancellationAvailable;

  /// Whether cancelled late audio has been blocked.
  bool get cancelledAudioBlocked => _cancelledAudioBlocked;

  /// Whether the platform can produce the optional soft cue.
  bool get hapticsAvailable => _haptics.available;

  /// Whether the user's off switch is on.
  bool get hapticsEnabled => _haptics.enabled;

  /// Persists the off switch. The cue is one light tick per audible reply, not
  /// a stream, and it stops immediately on interruption or call end.
  Future<void> setHapticsEnabled(bool enabled) async {
    await _haptics.setEnabled(enabled);
    onHapticsChanged?.call(enabled);
    _notify();
  }

  /// Optional observer invoked whenever [setHapticsEnabled] changes the choice.
  void Function(bool enabled)? onHapticsChanged;

  bool get _releasing => _releaseFuture != null;

  /// A call that can no longer produce anything for this screen.
  bool get _isTerminal =>
      _status == LiveCallStatus.idle ||
      _status == LiveCallStatus.ended ||
      _status == LiveCallStatus.disconnected ||
      _status == LiveCallStatus.failed;

  /// Starts a call. Refused while a call is connecting or live, so a double tap
  /// can never open a second session.
  Future<void> start({bool keepTranscript = false}) async {
    if (_disposed || isActive || isConnecting) return;
    // A previous call may still be releasing the microphone and the audio
    // device. Wait for it, so a retry can neither race the teardown nor end up
    // with a released audio track.
    final pending = _releaseFuture;
    if (pending != null) await pending;
    if (_disposed || isActive || isConnecting) return;

    final generation = ++_generation;
    _status = LiveCallStatus.connecting;
    _muted = false;
    _speaking = false;
    _audible = false;
    _providerTurnId = null;
    _providerTurnComplete = false;
    _playbackDrained = false;
    _playbackTurnId++;
    _audio.onPlaybackProgress = null;
    _audio.onPlaybackDrained = null;
    _stopSyncTimer();
    _blocked = false;
    _message = null;
    _notice = null;
    _crisisGuidance = null;
    if (!keepTranscript) {
      _lines.clear();
      _linesVersion++;
    }
    _clearTurnCaptionTracking();
    _openUserLine = null;
    _openModelLine = null;
    _lastModelLineId = null;
    _lastModelLineTurn = null;
    _resetSyncState(clearFrozen: !keepTranscript);
    _caption.reset();
    _captionFreshUtterance = false;
    _lastUserLineIndex = null;
    _lastUserLineText = '';
    _lastUserLineUtteranceId = 0;
    _lastUserLineFinalizedAtMs = null;
    _lateUserLineOpen = false;
    _lateLineTimer?.cancel();
    _spokenTurn = '';
    _interruptedProviderTurnId = null;
    _closedCancelledTurnId = null;
    _interruptPending = false;
    _interruptions = 0;
    _resetSpeechState();
    // A new call starts with a fresh cue budget. Loading the saved off switch
    // is bounded and does not delay the session.
    _haptics.beginCall();
    unawaited(_haptics.load());
    // `release()` clears the sink callbacks; re-arm them for this call so the
    // second call can still cue and still report a device failure.
    _audio.onFailure = _onAudioFailure;
    _audio.onAudibleStart = _onAudibleStart;
    _audio.onPlaybackProgress = _onPlaybackProgress;
    _audio.onPlaybackDrained = _onPlaybackDrained;
    _audio.onRouteChanged = _onRouteChanged;
    _audio.onRouteOptions = _onRouteOptions;
    _outputRoute = 'unknown';
    _notify();

    final prepareFuture = prepare?.call() ?? Future<String?>.value();
    final permissionFuture = _microphone.hasPermission().catchError((_) => false);
    final problem = await prepareFuture;
    if (generation != _generation) return;
    if (problem != null) return _fail(problem, generation);

    final hasPermission = await permissionFuture;
    if (!hasPermission) {
      return await _fail(_permissionCopy, generation);
    }
    if (generation != _generation) return;

    final LiveCallTransport transport;
    try {
      transport = _transportFactory();
    } catch (_) {
      return _fail(
        _failureCopy(
          LiveCallFailure.configuration,
          serverOwned: serverOwnedTransport,
        ),
        generation,
      );
    }
    _transport = transport;
    _pendingStartWriteWindows.clear();
    _pendingEndWriteWindows.clear();
    _loggedDropKeys.clear();
    transport.onActivityWrite = _onActivityWrite;
    _events = transport.events.listen(
      _onEvent,
      onError: (_) => _onTransportLost(LiveCallFailure.network),
      onDone: () {},
    );

    final echoFuture = _microphone
        .echoCancellationAvailable()
        .catchError((_) => false);
    try {
      await transport.connect().timeout(connectTimeout);
    } on LiveCallException catch (error) {
      return _fail(
        _failureCopy(error.failure, serverOwned: serverOwnedTransport),
        generation,
      );
    } on TimeoutException {
      return _fail(
        _failureCopy(
          LiveCallFailure.network,
          serverOwned: serverOwnedTransport,
        ),
        generation,
      );
    } catch (_) {
      return _fail(_failureCopy(LiveCallFailure.configuration), generation);
    }
    if (generation != _generation) return;

    // Explicit speech boundaries only when the Worker confirmed them for this
    // session; anything else keeps the provider's automatic detection.
    _manual = transport.manualActivity;
    _activityOpen = false;
    _clearPreroll();
    _logEventTiming('activity_mode', <String, int>{'manual': _manual ? 1 : 0});
    _echoCancellationAvailable = await echoFuture;
    if (generation != _generation) return;
    _duplex =
        _duplexFactory?.call(_echoCancellationAvailable) ??
        LiveCallDuplexGuard(
          echoCancellationAvailable: _echoCancellationAvailable,
        );

    try {
      _framesCaptured = 0;
      _callClock
        ..reset()
        ..start();
      await _audio.start();
      final stream = await _microphone.start();
      if (generation != _generation) {
        await _microphone.stop();
        return;
      }
      _mic = stream.listen(
        _onMicData,
        onError: (_) => _onTransportLost(LiveCallFailure.network),
      );
    } catch (_) {
      return _fail(_audioCopy, generation);
    }
    if (generation != _generation) return;

    // Read the route once the call is live: the platform only selects its
    // communication output when playback and capture are actually running, so
    // a route read at connect time reports the idle default (the earpiece on a
    // real phone) for a call that plays through the loudspeaker.
    try {
      _outputRoute = await _microphone.outputRoute();
    } catch (_) {
      _outputRoute = 'unknown';
    }
    if (generation != _generation) return;
    if (kDebugMode) {
      // Content-free diagnostics: the audio route and whether the platform
      // cancels echo decide how the guard behaves. No audio, no transcripts.
      debugPrint(
        'live_call: echo_cancellation=$_echoCancellationAvailable '
        'route=$_outputRoute',
      );
    }

    _status = LiveCallStatus.active;
    _notify();
  }

  /// Mute stops capture at the recorder, so nothing is sent while muted; the
  /// session stays open so the model can finish its turn.
  Future<void> setMuted(bool muted) async {
    if (_disposed || _muted == muted) return;
    if (!isActive) return;
    final generation = _generation;
    _muted = muted;
    _status = muted ? LiveCallStatus.muted : LiveCallStatus.active;
    if (muted) {
      // An open voice turn is closed (the person stopped talking to us) and
      // nothing captured before the mute is kept for the next turn.
      _closeActivity(_nowMs(), reason: 'mute');
      _clearPreroll();
      _localSpeech = false;
      _candidateOnsetMs = null;
      _setMicLevel(0);
      _voiceFrames = 0;
      // A reply the person was waiting for still plays while muted; only held
      // audio waiting on their words is released, since nothing more is coming.
      _releaseHeld();
    }
    _notify();
    if (muted) {
      final mic = _mic;
      _mic = null;
      // Not awaited: a wedged stream cancel must never keep capture running.
      // `stop()` below is what actually releases the recorder.
      unawaited(mic?.cancel() ?? Future<void>.value());
      await _microphone.stop();
      return;
    }
    try {
      final stream = await _microphone.start();
      if (generation != _generation || !isActive) {
        await _microphone.stop();
        return;
      }
      _mic = stream.listen(
        _onMicData,
        onError: (_) => _onTransportLost(LiveCallFailure.network),
      );
    } catch (_) {
      await end(status: LiveCallStatus.failed, message: _audioCopy);
    }
  }

  /// Ends the call and releases the microphone, playback and the session.
  /// Idempotent: safe from the screen, app backgrounding, sign-out and dispose.
  String? _captureId;

  Future<void> saveLastExchange(WorkerApi api) async {
    final captureId = _captureId;
    _captureId = null;
    if (captureId == null || !isActive || _lines.length < 2) return;
    final user = _lines[_lines.length - 2];
    final reply = _lines.last;
    if (!user.fromUser || reply.fromUser || user.interim || reply.interim)
      return;
    String bounded(String value, int max) =>
        String.fromCharCodes(value.trim().runes.take(max ~/ 2));
    await api.saveVoiceExchange(
      captureId,
      bounded(user.text, 400),
      bounded(reply.text, 600),
    );
  }

  Future<void> end({
    LiveCallStatus status = LiveCallStatus.ended,
    String? message,
  }) async {
    if (_disposed) return;
    // No cue may survive the end of the call.
    _haptics.endCall();
    // Leave the live state before releasing devices: the UI answers the tap
    // immediately and nothing can observe a half-torn-down call as live.
    _status = status;
    _speaking = false;
    _audible = false;
    _providerTurnId = null;
    _providerTurnComplete = false;
    _playbackDrained = false;
    _playbackTurnId++;
    _interruptedProviderTurnId = null;
    _closedCancelledTurnId = null;
    _interruptPending = false;
    _localSpeech = false;
    _waitingForFirstWords = false;
    _thinking = false;
    _paused = false;
    _pausedReply = null;
    _routeProblem = false;
    _silentRouteTimer?.cancel();
    _silentRouteTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _stalled = false;
    _activityOpen = false;
    _clearPreroll();
    _clearHeld();
    _setMicLevel(0);
    _finalizeUserLine();
    _finalizeModelLine();
    _clearTurnCaptionTracking();
    _stopSyncTimer();
    _muted = false;
    if (message != null) _message = message;
    _generation++;
    // `end()` is reachable from `dispose()` and other widget life-cycle phases,
    // where notifying listeners synchronously is not allowed. The state above is
    // already final; listeners hear about it on the next microtask.
    _notifySoon();
    await _release();
  }

  /// One release at a time: concurrent ends share it, and `start()` can wait on
  /// it before opening the next call.
  Future<void> _release() => _releaseFuture ??= _releaseNow().whenComplete(
    () => _releaseFuture = null,
  );

  Future<LiveCallPlaybackHealth?> _readPlaybackHealth() async {
    try {
      return await _audio.health();
    } catch (_) {
      return null;
    }
  }

  Future<void> _releaseNow() async {
    final events = _events;
    final mic = _mic;
    final transport = _transport;
    _events = null;
    _mic = null;
    _transport = null;
    _audio.onPlaybackProgress = null;
    _audio.onPlaybackDrained = null;
    _stopSyncTimer();
    final duplex = _duplex;
    final health = await _readPlaybackHealth();
    if (kDebugMode && _turnSamples.isNotEmpty) {
      final summary = StringBuffer('live_call: call_summary');
      debugCallSummary.forEach((k, v) => summary.write(' $k=$v'));
      debugPrint(summary.toString());
    }
    if (kDebugMode && duplex != null) {
      // Content-free diagnostics: frame counts and interruption count only,
      // never audio or transcripts. Useful on a device run without provider
      // logging.
      debugPrint(
        'live_call: at_ms=${_callClock.elapsedMilliseconds} '
        'route=$_outputRoute echo_cancellation=$_echoCancellationAvailable '
        'echo_delay_ms=${duplex.echoDelayMs} '
        'frames_admitted=${duplex.admittedFrames} '
        'frames_filtered=${duplex.filteredFrames} '
        'frames_captured=$_framesCaptured '
        'replayed=${duplex.replayedFrames} barge_ins=${duplex.bargeIns} '
        'interruptions=$_interruptions '
        'playback_underruns=${health?.underruns ?? 0} '
        'playback_dropped=${health?.droppedChunks ?? 0} '
        'playback_queued_ms=${health?.queuedMs ?? 0} '
        'playback_stalls=${health?.stalls ?? 0} '
        'playback_played_ms=${health?.playedMs ?? 0} '
        'playback_flush_ms=${health?.flushMs ?? 0} '
        'queued_ahead_ms=${duplex.scheduledAheadMs}',
      );
    }
    _haptics.endCall();
    _callClock.stop();
    duplex?.reset();
    _duplex = null;
    _echoCancellationAvailable = true;
    // Subscription cancels and the network close are not awaited: a wedged
    // platform stream or socket must never keep the microphone or the speaker
    // open. The device releases below are awaited, and they are what actually
    // stops capture and playback.
    unawaited(events?.cancel() ?? Future<void>.value());
    unawaited(mic?.cancel() ?? Future<void>.value());
    try {
      await _microphone.stop();
    } catch (_) {}
    try {
      await _audio.release();
    } catch (_) {}
    final closing = transport?.close();
    if (closing != null) unawaited(closing);
    _speaking = false;
    _audible = false;
    _localSpeech = false;
    _waitingForFirstWords = false;
    _thinking = false;
    _setMicLevel(0);
    _providerTurnId = null;
    _providerTurnComplete = false;
    _playbackDrained = false;
    _playbackTurnId++;
  }

  void _onMicData(Uint8List pcm) {
    if (_disposed || _muted || _releasing || !isActive) return;
    // Counted here, not in the guard: on a phone with a platform echo canceller
    // the guard does not gate anything, and a device run still needs to show
    // that capture reached the app at all.
    _framesCaptured++;
    final arrived = _nowMs();
    // Local TTS can leak into Android's echo-cancelled microphone as a new
    // question. Keep recording, but resume speech detection after the drain.
    if (_reviewedPlaybackTurn != null ||
        arrived < _reviewedEchoUntilMs ||
        (_manual &&
            _outputRoute == 'speaker' &&
            arrived < _speakerEchoUntilMs)) {
      return;
    }
    final previous = _lastMicFrameAtMs;
    _lastMicFrameAtMs = arrived;
    if (previous != null && _localSpeech) {
      _micGapMaxMs = math.max(_micGapMaxMs, arrived - previous);
    }
    if (_manual) {
      // Outside a turn the frame waits in the pre-roll; confirming speech on
      // this frame opens the turn and flushes it (this frame included). Inside
      // a turn it streams at once. Frames that arrive after the turn closed
      // are never sent.
      final wasOpen = _activityOpen;
      if (!wasOpen) _addPreroll(pcm);
      _trackLocalSpeech(pcm);
      if (wasOpen && _activityOpen) _sendTurnFrame(pcm);
      return;
    }
    // Local detection runs on every captured frame before the echo guard can
    // withhold it. Frames still go to the provider immediately afterwards, so
    // the opening words of an interruption are never held back.
    _trackLocalSpeech(pcm);
    final duplex = _duplex;
    if (duplex != null && duplex.gating) {
      // With no platform echo canceller the guard withholds the companion's own
      // playback and forwards the user, replaying the withheld window once a
      // barge-in is confirmed so the first words are not lost. With a platform
      // canceller every frame is forwarded unchanged, on the path below.
      final frames = duplex.admit(pcm);
      if (frames.isEmpty) return;
      final transport = _transport;
      if (transport == null) return;
      for (final frame in frames) {
        _frameSent(frame.lengthInBytes);
        unawaited(transport.sendAudio(frame));
      }
      return;
    }
    final transport = _transport;
    if (transport == null) return;
    _frameSent(pcm.lengthInBytes);
    unawaited(transport.sendAudio(pcm));
  }

  void _addPreroll(Uint8List pcm) {
    _preroll.add(pcm);
    _prerollBytes += pcm.lengthInBytes;
    while (_prerollBytes > _maxPrerollBytes && _preroll.length > 1) {
      _prerollBytes -= _preroll.removeAt(0).lengthInBytes;
    }
  }

  void _clearPreroll() {
    _preroll.clear();
    _prerollBytes = 0;
  }

  void _sendTurnFrame(Uint8List pcm) {
    final transport = _transport;
    if (transport == null) return;
    _frameSent(pcm.lengthInBytes);
    _activityFramesSent++;
    unawaited(transport.sendAudio(pcm));
  }

  /// Opens a voice turn: `activityStart`, then the pre-roll in capture order.
  /// Sent before any local barge-in work so Gemini can cancel its old turn
  /// as early as the phone stops playing it.
  void _openActivity(int now, {required bool replyInFlight}) {
    if (!_manual || _activityOpen) return;
    final transport = _transport;
    if (transport == null) return;
    _activityOpen = true;
    _activityStarts++;
    _activityStartAtMs ??= now;
    _activityEndAtMs = null;
    _activityFramesSent = 0;
    // The turn this start can cancel: the reply playing now, or the one
    // being generated. Nothing in flight: no acknowledgement is expected.
    final target = !replyInFlight
        ? null
        : (_speaking && _providerTurnId != null)
        ? _providerTurnId
        : _providerCurrentTurn;
    final window = _ActivityWindow(
      index: ++_windowCount,
      utteranceId: _utteranceId,
      startAtMs: now,
      targetTurn: target,
    );
    final reopened = _eosAtMs != null || (replyInFlight && !_speaking);
    if (reopened) _reopenedWindows++;
    _windows.add(window);
    if (_windows.length > 32) _windows.removeAt(0);
    _pendingStartWriteWindows.add(window);
    unawaited(transport.sendActivityStart());
    final frames = List<Uint8List>.of(_preroll);
    _clearPreroll();
    for (final frame in frames) {
      _sendTurnFrame(frame);
    }
    _logEventTiming('activity_start', <String, int>{
      'window': window.index,
      'target_turn': target ?? -1,
      'utterance_id': _utteranceId,
      'at_ms': now,
      'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
      'preroll_frames': frames.length,
      'during_reply': _speaking ? 1 : 0,
      'reopened': reopened ? 1 : 0,
      'mic_active': (_mic != null && !_muted) ? 1 : 0,
    });
  }

  /// Closes the open voice turn exactly once.
  void _closeActivity(int now, {required String reason}) {
    if (!_manual || !_activityOpen) return;
    _activityOpen = false;
    _activityEnds++;
    _activityEndAtMs = now;
    final window = _windows.isEmpty ? null : _windows.last;
    window?.endAtMs = now;
    _clearPreroll();
    if (window != null) _pendingEndWriteWindows.add(window);
    unawaited(_transport?.sendActivityEnd() ?? Future<void>.value());
    _logEventTiming('activity_end', <String, int>{
      'utterance_id': _utteranceId,
      'at_ms': now,
      'window': window?.index ?? -1,
      'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
      'window_start_ms': _onsetKnown && window != null
          ? window.startAtMs - _speechOnsetMs!
          : -1,
      'since_start_ms': window == null ? -1 : now - window.startAtMs,
      'silence_ms': _lastVoiceFrameAtMs == null
          ? -1
          : now - _lastVoiceFrameAtMs!,
      'frames_sent': _activityFramesSent,
      'mic_active': (_mic != null && !_muted) ? 1 : 0,
      'eos': reason == 'eos' ? 1 : 0,
      'mute': reason == 'mute' ? 1 : 0,
      'route': reason == 'route' ? 1 : 0,
      'typed': reason == 'typed' ? 1 : 0,
    });
  }

  void _onActivityWrite(String signal) {
    final now = _nowMs();
    if (signal == 'activityStart') {
      final w = _pendingStartWriteWindows.isEmpty
          ? null
          : _pendingStartWriteWindows.removeAt(0);
      w?.startWriteAtMs = now;
      _logEventTiming('activity_start_write', <String, int>{
        'window': w?.index ?? -1,
        'utterance_id': w?.utteranceId ?? _utteranceId,
        'target_turn': w?.targetTurn ?? -1,
        'at_ms': now,
        'queue_ms': w == null ? -1 : now - w.startAtMs,
        'mic_active': (_mic != null && !_muted) ? 1 : 0,
      });
      return;
    }
    if (signal == 'activityEnd') {
      final w = _pendingEndWriteWindows.isEmpty
          ? null
          : _pendingEndWriteWindows.removeAt(0);
      w?.endWriteAtMs = now;
      if (w == null || w.utteranceId == _utteranceId) {
        _firstActivityEndWriteAtMs ??= now;
        // The latest write is the one that closes the words just spoken; an
        // earlier window's write says nothing about a reopened utterance.
        _activityEndWriteAtMs = now;
      }
      _logEventTiming('activity_end_write', <String, int>{
        'window': w?.index ?? -1,
        'utterance_id': w?.utteranceId ?? _utteranceId,
        'at_ms': now,
        'queue_ms': w?.endAtMs == null ? -1 : now - w!.endAtMs!,
        'since_eos_ms': _eosAtMs == null ? -1 : now - _eosAtMs!,
        'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
        'window_start_ms': _onsetKnown && w != null
            ? w.startAtMs - _speechOnsetMs!
            : -1,
        'window_end_ms': _onsetKnown && w?.endAtMs != null
            ? w!.endAtMs! - _speechOnsetMs!
            : -1,
        'mic_active': (_mic != null && !_muted) ? 1 : 0,
      });
      return;
    }
    if (signal == 'interrupt') {
      _logEventTiming('interrupt_write', <String, int>{
        'utterance_id': _utteranceId,
        'provider_turn_id': _providerTurnId ?? -1,
        'at_ms': now,
      });
      return;
    }
    _logEventTiming('cancel_write', <String, int>{
      'utterance_id': _utteranceId,
      'window': _windows.isEmpty ? -1 : _windows.last.index,
      'at_ms': now,
      'cancel_gen': signal == 'cancelGeneration' ? 1 : 0,
      'stream_end': signal == 'audioStreamEnd' ? 1 : 0,
    });
  }

  /// Attributes one provider acknowledgement to the activity window that
  /// targeted its turn. Exactly one candidate: matched, nonnegative duration.
  /// None, several, or a turn already acknowledged: unknown, logged as such.
  void _matchAck(int? turnId, int now) {
    if (turnId == null) {
      _acksUnattributed++;
      _logEventTiming('interrupt_ack_unknown', <String, int>{'no_turn': 1});
      return;
    }
    final candidates = [
      for (final w in _windows)
        if (w.targetTurn == turnId && w.ackAtMs == null && w.startAtMs <= now)
          w,
    ];
    if (candidates.length != 1) {
      final duplicate =
          candidates.isEmpty &&
          _windows.any((w) => w.targetTurn == turnId && w.ackAtMs != null);
      if (duplicate) {
        _acksDuplicate++;
      } else if (candidates.isEmpty) {
        _acksUnattributed++;
      } else {
        _acksAmbiguous++;
      }
      _logEventTiming('interrupt_ack_unknown', <String, int>{
        'provider_turn_id': turnId,
        'duplicate': duplicate ? 1 : 0,
        'candidates': candidates.length,
      });
      return;
    }
    final window = candidates.single;
    window.ackAtMs = now;
    _acksMatched++;
    if (window.utteranceId == _utteranceId && _interruptAckAtMs == null) {
      _interruptAckAtMs = now;
      _interruptAckWindowStartMs = window.startAtMs;
    }
    _logEventTiming('interrupt_ack', <String, int>{
      'window': window.index,
      'utterance_id': window.utteranceId,
      'provider_turn_id': turnId,
      'playback_turn_id': _playbackTurnId,
      'at_ms': now,
      'since_activity_start_ms': now - window.startAtMs,
    });
  }

  /// Counts a frame that actually left for the provider. Frames sent while
  /// speech is still a candidate belong to the utterance it becomes.
  void _frameSent([int bytes = 0]) {
    if (_speaking) _framesSentDuringPlayback++;
    if (_candidateOnsetMs != null && !_localSpeech) {
      _candidateFirstSentAtMs ??= _nowMs();
      _candidateFramesSent++;
      _candidateBytesSent += bytes;
      return;
    }
    if (_speechOnsetMs == null || _eosAtMs != null || !_localSpeech) return;
    final now = _nowMs();
    _framesSinceOnset++;
    _bytesSinceOnset += bytes;
    _firstFrameSentAtMs ??= now;
    _lastFrameSentAtMs = now;
  }

  int _candidateBytesSent = 0;

  void _trackLocalSpeech(Uint8List pcm) {
    final now = _nowMs();
    final rms = _rms(pcm);
    final frameSamples = pcm.lengthInBytes ~/ 2;
    final echo = _duplex?.referenceRms(frameSamples) ?? 0;
    // The platform canceller removes most of the speaker from the microphone (25-40 dB).
    // Residual speaker bleed on a device with hardware AEC is small (< 200 RMS).
    // With AEC enabled, a small margin (0.08 of reference echo) reliably rejects ordinary
    // speaker bleed and haptics without masking quiet (350-500 RMS) or normal user speech.
    // Without platform AEC (e.g. emulator), the duplex guard filters frames and a higher
    // factor prevents raw speaker audio from triggering self-interruption.
    final echoFactor = _echoCancellationAvailable ? 0.08 : 1.2;
    final int threshold;
    final playing = _speaking;
    if (playing &&
        _echoCancellationAvailable &&
        _residualFrames >= _residualLearnFrames) {
      // Double-talk with a platform canceller: what is left of the speaker
      // was measured on this microphone, so the threshold follows that
      // residual instead of the idle floor. A softer reference term still
      // tracks loud passages, and two voiced frames over 160 ms are still
      // required, so steady bleed and a haptic tick cannot cut the reply.
      threshold = math
          .max(
            _playbackSpeechFloor,
            math.max(
              _noiseFloor * 3,
              math.max(_residualFloor * 3 + 60, echo * 0.06 + 90),
            ),
          )
          .round();
    } else {
      threshold = math
          .max(
            _absoluteSpeechFloor,
            math.max(_noiseFloor * 3, echo * echoFactor + 120),
          )
          .round();
    }
    final softThreshold = math.max(
      _softSpeechFloor,
      (_noiseFloor * 2.2).round(),
    );
    final soft = !playing && rms >= softThreshold && rms < threshold;
    // A soft speaker's confirmed utterance stays open on soft frames, so a
    // quiet voice is not cut into pieces by the end-of-speech debounce.
    final voice = rms >= threshold || (soft && _localSpeech);
    if (!voice && soft) {
      _softFrames++;
      _softOnsetMs ??= now;
      _softMin = _softFrames == 1 ? rms : math.min(_softMin, rms);
      _softMax = _softFrames == 1 ? rms : math.max(_softMax, rms);
      _softPeak = math.max(_softPeak, rms);
      if (now - _lastLevelMs >= _levelPublishMs) {
        _lastLevelMs = now;
        _setMicLevel((rms / 3000).clamp(0.0, 1.0));
      }
      final voiceLike = _softMax >= _softMin * 1.35;
      if (_softFrames >= _softConfirmFrames && !voiceLike) {
        // A steady background (fan, hum): learn it so it stops counting.
        _noiseFloor = (_noiseFloor * 0.97 + rms * 0.03).clamp(40.0, 600.0);
      }
      // A closed window whose answer is pending needs the longer hold, so a
      // quiet residual blip cannot send another activityStart.
      final softHold = _reopenNeedsHold ? _reopenHoldMs : _softConfirmMs;
      if (_softFrames >= _softConfirmFrames &&
          now - _softOnsetMs! >= softHold &&
          voiceLike) {
        _candidateOnsetMs = _softOnsetMs;
        _softConfirmed++;
        _confirmSpeech(now);
        _lastVoiceMs = now;
        _softFrames = 0;
        _softOnsetMs = null;
      } else if (_reopenNeedsHold &&
          _softFrames >= _softConfirmFrames &&
          voiceLike) {
        _noteReopenHeld(now, _softOnsetMs!);
      }
      return;
    }
    if (!voice) {
      _softFrames = 0;
      _softOnsetMs = null;
    }
    if (playing && !voice) {
      // Residual tracks quiet playback frames only, so the person's own
      // words never raise it. Fast to learn, slow to forget.
      _residualFloor = _residualFrames == 0
          ? rms.toDouble()
          : _residualFloor * 0.9 + rms * 0.1;
      _residualFrames++;
      if (rms >= threshold * 0.6 && rms >= 120) {
        _nearMissFrames++;
        _nearMissMaxRms = math.max(_nearMissMaxRms, rms);
        _nearMissThreshold = threshold;
        if (_nearMissFrames >= 3 && !_nearMissLogged) {
          // Voice-like level for ~200 ms under the threshold while a reply
          // plays: a possible missed interruption. Levels only, no audio.
          _nearMissLogged = true;
          _logEventTiming('barge_in_near_miss', <String, int>{
            'max_rms': _nearMissMaxRms,
            'threshold': _nearMissThreshold,
            'residual': _residualFloor.round(),
            'echo_ref': echo,
            'aec': _echoCancellationAvailable ? 1 : 0,
          });
        }
      } else {
        _nearMissFrames = 0;
      }
    }

    if (voice) {
      _lastVoiceMs = now;
      if (_localSpeech) _lastVoiceFrameAtMs = now;
      _candidateOnsetMs ??= now;
      _bargeInOnset = _speaking;
      _voiceFrames++;
      // Publish a level for the waveform at most every 80 ms: this is a view
      // update, never a gate on forwarding or playback.
      if (now - _lastLevelMs >= _levelPublishMs) {
        _lastLevelMs = now;
        _setMicLevel((rms / 3000).clamp(0.0, 1.0));
      }
      // Two voiced frames spanning the hold: rejects single-frame spikes such
      // as a haptic tick at both 64 ms and coarse ~245 ms capture cadence.
      // After an activityEnd whose answer is pending, the hold is longer: a
      // brief pause or residual blip must not reopen the window and make the
      // provider drop the pending replacement.
      final holdMs = _reopenNeedsHold ? _reopenHoldMs : _speechHoldMs;
      if (!_localSpeech &&
          _voiceFrames >= 2 &&
          now - _candidateOnsetMs! >= holdMs) {
        _confirmSpeech(now);
      } else if (!_localSpeech && _reopenNeedsHold && _voiceFrames >= 2) {
        _noteReopenHeld(now, _candidateOnsetMs!);
      }
      return;
    }

    _voiceFrames = 0;
    _reopenHoldLogged = false;
    if (!_localSpeech) {
      // Not confirmed: a false alarm, never an utterance.
      _candidateOnsetMs = null;
      _candidateFirstSentAtMs = null;
      _candidateFramesSent = 0;
      _candidateBytesSent = 0;
      _bargeInOnset = false;
      if (!_speaking) {
        _noiseFloor = (_noiseFloor * 0.95 + rms * 0.05).clamp(40.0, 600.0);
      }
    }
    if (now - _lastLevelMs >= _levelPublishMs) {
      _lastLevelMs = now;
      _setMicLevel(0);
    }
    if (_localSpeech && now - _lastVoiceMs >= _silenceHoldMs) {
      _finishLocalUtterance(now);
    }
  }

  /// Speech now would reopen a window that already wrote `activityEnd` while
  /// the answer to it is still pending. An `activityStart` makes Gemini drop
  /// that answer, so only sustained speech may do it: a brief pause, residual
  /// echo or a stale callback lasts far less than [_reopenHoldMs].
  bool get _reopenNeedsHold =>
      _manual &&
      !_activityOpen &&
      _eosAtMs != null &&
      !_speaking &&
      (_thinking || _held.isNotEmpty);

  /// Counts (once per candidate) and logs a blip held back from reopening a
  /// closed window. Content-free: ids and durations only.
  void _noteReopenHeld(int now, int onset) {
    if (_reopenHoldLogged) return;
    _reopenHoldLogged = true;
    _reopenSuppressed++;
    _logEventTiming('activity_reopen_held', <String, int>{
      'utterance_id': _utteranceId,
      'window': _windows.isEmpty ? -1 : _windows.last.index,
      'provider_turn_id': _providerCurrentTurn,
      'playback_turn_id': _playbackTurnId,
      'voiced_ms': now - onset,
      'hold_ms': _reopenHoldMs,
      'since_eos_ms': _eosAtMs == null ? -1 : now - _eosAtMs!,
    });
  }

  /// Local speech is confirmed. Either a new utterance begins (new id, fresh
  /// timing), or the person resumed after a pause before any reply arrived, in
  /// which case it is the same request and keeps its id and onset.
  void _confirmSpeech(int now) {
    final replyInFlight = _speaking || _thinking || _held.isNotEmpty;
    final wasGenerating = !_speaking && (_thinking || _held.isNotEmpty);
    final onset = _candidateOnsetMs ?? now;
    final firstSent = _candidateFirstSentAtMs;
    final framesSent = _candidateFramesSent;
    final bytesSent = _candidateBytesSent;
    _candidateOnsetMs = null;
    _candidateFirstSentAtMs = null;
    _candidateFramesSent = 0;
    _candidateBytesSent = 0;
    _reopenHoldLogged = false;
    final continuing =
        !_speaking &&
        _eosAtMs != null &&
        _speechOnsetMs != null &&
        _commandUtteranceId != _utteranceId &&
        onset - _eosAtMs! <= _resumeWindowMs &&
        (_thinking || _held.isNotEmpty);
    if (continuing) {
      // Mid-request pause longer than the local hold. Nothing is cancelled by
      // turn id here: the provider usually treats both halves as one request.
      // A reply that arrives while the person is still talking is held, and is
      // dropped only if the provider says it interrupted that reply.
      _eosAtMs = null;
      _thinking = false;
      _resumedWhileWaiting = true;
    } else {
      // A new question while the previous answer is still being prepared
      // (not playing yet): that answer is superseded. Without this, its
      // audio could be held for 1.5 s, released over the new question and
      // heard as a mixed reply when the provider was slow to interrupt it.
      if (!_speaking && (_thinking || _held.isNotEmpty)) {
        _supersedePendingReply(reason: 'speech');
      }
      _beginUtterance(onset, known: true);
      _firstFrameSentAtMs = firstSent;
      _lastFrameSentAtMs = firstSent;
      _framesSinceOnset = framesSent;
      _bytesSinceOnset = bytesSent;
      _speechDetectedMs = now;
    }
    _localSpeech = true;
    _waitingForFirstWords = true;
    _lastVoiceFrameAtMs = now;
    _pendingCutoffInterruptSent = false;
    if (_speaking &&
        (_lastLocalCutoffAtMs == null || now - _lastLocalCutoffAtMs! >= 600)) {
      _pendingCutoffInterruptSent = true;
      _sendInterruptForActiveTurn(
        _currentPlaybackPositionMs(),
        turnId: _providerTurnId,
      );
    }
    _openActivity(now, replyInFlight: replyInFlight);
    _logSpeechDetected();
    // A new question over an answer still being generated: optionally tell
    // the provider now rather than waiting for its own detection.
    if (!continuing && wasGenerating) _assistCancel(now, playing: false);
    // A queued reply may be still playing after the provider finished sending,
    // when no provider interruption event will ever arrive.
    if (_speaking) _localBargeIn();
    _notify();
  }

  /// Starts a new utterance: fresh id and timing. The previous user line is
  /// closed once a reply has started, so the new words never merge into the
  /// question that was already answered.
  void _beginUtterance(
    int? onset, {
    required bool known,
    LiveCallTurnKind? kind,
  }) {
    // A request that never got an audible reply is still a sample: report it
    // before its timing is reset, so slow and failed turns are not hidden.
    if (!_turnTimingLogged && _utteranceId > 0) {
      _logTurnTiming(outcome: 'no_reply');
    }
    // Capture the words on screen before the per-utterance reset clears them:
    // a late final correction of an interrupted question is identifiable only
    // while its text is still known.
    final previousCaption = _caption.text.trim();
    final interrupting = _speaking || _thinking || _held.isNotEmpty;
    _turnKind =
        kind ??
        (interrupting
            ? LiveCallTurnKind.afterInterrupt
            : _audibleReplies == 0 && _utteranceId == 0
            ? LiveCallTurnKind.fresh
            : LiveCallTurnKind.followUp);
    _turnTimingLogged = false;
    // Finalize before the id changes so the closed line records the utterance
    // it actually belongs to.
    if (_replySinceUserLine || _closeLineOnNextUtterance || _lateUserLineOpen) {
      _finalizeUserLine();
      _replySinceUserLine = false;
      _closeLineOnNextUtterance = false;
    }
    _resetUtteranceTiming();
    _lastCaptionWindowIndex = null;
    _utteranceId++;
    _speechOnsetMs = onset;
    _onsetKnown = known && onset != null;
    final stale = previousCaption.isNotEmpty
        ? previousCaption
        : _lastUserLineText;
    _caption.beginUtterance(staleSource: interrupting ? stale : null);
    _captionFreshUtterance = true;
    _streamEndDue = false;
    if (_dropUntilNewUtterance) {
      // The stop's own acknowledgement may still be streaming; keep its turn
      // dropped, but let the reply to these new words through.
      _dropUntilNewUtterance = false;
    }
  }

  /// Natural pause: the user's utterance is one coherent request, so the screen
  /// can move from Hearing you to Thinking without waiting for the provider.
  void _finishLocalUtterance(int now) {
    _localSpeech = false;
    _voiceFrames = 0;
    _candidateOnsetMs = null;
    _reopenHoldLogged = false;
    _bargeInOnset = false;
    _setMicLevel(0);
    // After the final frame and the end-of-speech debounce (700 ms of
    // silence), so natural pauses inside a sentence stay in one turn.
    _closeActivity(now, reason: 'eos');
    if (_blocked || !isActive) return;
    if (_eosAtMs == null) {
      _eosAtMs = now;
      _eosCount++;
      _logEventTiming('eos', <String, int>{
        'utterance_id': _utteranceId,
        'window': _windows.isEmpty ? -1 : _windows.last.index,
        'eos_index': _eosCount,
        'at_ms': now,
        'mic_active': (_mic != null && !_muted) ? 1 : 0,
        'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
        'first_interim_ms': _onsetKnown && _firstInterimAtMs != null
            ? _firstInterimAtMs! - _speechOnsetMs!
            : -1,
      });
      _assistStreamEnd(now);
    }
    _thinking = !_speaking;
    _submittedAtMs ??= now;
    _maybeApplyCommand();
    _resolveHeld();
    if (_thinking && !_paused) _armStallTimer();
    _notify();
  }

  /// Stops a reply as soon as local speech is confirmed. Idempotent with a later
  /// provider `interrupted` event, which only adds its own timing.
  void _localBargeIn() {
    if (!_speaking) {
      _pendingCutoffInterruptSent = false;
      return;
    }
    final now = _nowMs();
    if (_lastLocalCutoffAtMs != null && now - _lastLocalCutoffAtMs! < 600) {
      _pendingCutoffInterruptSent = false;
      return;
    }
    final playedMs = _currentPlaybackPositionMs();
    final interruptedTurn = _providerTurnId;
    final alreadySent = _pendingCutoffInterruptSent;
    _pendingCutoffInterruptSent = false;
    _lastLocalCutoffAtMs = now;
    _localCutoffs++;
    _interruptions++;
    _cutoffAtMs = now;
    _thinking = false;
    _bargeInOnset = false;
    // Drop the cancelled turn's late chunks, but leave the user's interim line
    // open across the provider's `turnComplete` for that turn.
    final providerStillSending = !_providerTurnComplete;
    _cancelledAudioBlocked = true;
    _interruptedProviderTurnId = interruptedTurn ?? 0;
    // Whatever the provider sends next belongs to a newer turn.
    _providerCurrentTurn = math.max(
      _providerCurrentTurn,
      _interruptedProviderTurnId! + 1,
    );
    if (!_providerTurnComplete) _interruptPending = true;
    _rememberCutReply(now);
    if (!alreadySent) {
      _sendInterruptForActiveTurn(playedMs, turnId: interruptedTurn);
    }
    _stopPlayback();
    // Only a reply the provider has not finished sending can still be
    // generating; a queued reply after `turnComplete` needs no cancel.
    if (providerStillSending) _assistCancel(now, playing: true);
    _notice = _interruptedCopy;
    _logBargeIn(provider: false);
    _notify();
  }

  /// Flag-gated experiment (automatic sessions only): ask the provider to
  /// drop the reply it may still be generating, once per utterance. The
  /// local cutoff and turn-id blocking stay exactly as they are; this only
  /// adds an earlier provider-side cancel. Content-free log.
  void _assistCancel(int now, {required bool playing}) {
    if (interruptAssist == LiveCallInterruptAssist.off || _manual) return;
    if (_assistCancelAtMs != null) return;
    final transport = _transport;
    if (transport == null) return;
    _assistCancelAtMs = now;
    _assistCancels++;
    _streamEndDue = interruptAssist == LiveCallInterruptAssist.cancelStreamEnd;
    unawaited(transport.cancelGeneration());
    _logEventTiming('assist_cancel', <String, int>{
      'utterance_id': _utteranceId,
      'provider_turn_id': _providerTurnId ?? -1,
      'playing': playing ? 1 : 0,
      'since_onset_ms': _onsetKnown && _speechOnsetMs != null
          ? now - _speechOnsetMs!
          : -1,
    });
  }

  void _assistStreamEnd(int now) {
    if (!_streamEndDue || _manual) return;
    _streamEndDue = false;
    final transport = _transport;
    if (transport == null) return;
    _assistStreamEndAtMs = now;
    _assistStreamEnds++;
    unawaited(transport.sendAudioStreamEnd());
    _logEventTiming('assist_stream_end', <String, int>{
      'utterance_id': _utteranceId,
      'since_onset_ms': _onsetKnown && _speechOnsetMs != null
          ? now - _speechOnsetMs!
          : -1,
    });
  }

  /// Silences the device now and invalidates pending drain callbacks.
  void _stopPlayback() {
    if (_reviewedPlaybackTurn != null) _endReviewedPlayback();
    _haptics.endTurn();
    _silentRouteTimer?.cancel();
    _playbackTurnId++;
    _providerTurnComplete = false;
    _playbackDrained = false;
    _duplex?.flushPlayback();
    unawaited(_audio.clear());
    _speaking = false;
    _audible = false;
    _audibleSinceMs = null;
    _turnReceivedBytes = 0;
    _freezeSyncOnInterrupt();
    _finalizeModelLine();
  }

  /// Keeps the last complete sentence the person actually heard, estimated
  /// from audible time against the audio received for that reply. Transcript
  /// text only; the cancelled audio itself is never kept or replayed.
  void _rememberCutReply(int now) {
    final line = _openModelLine;
    final text = line == null ? _lastModelText() : _lines[line].text;
    if (text == null || text.trim().isEmpty) return;
    var fraction = 1.0;
    final since = _audibleSinceMs;
    final receivedMs = _turnReceivedBytes ~/ 48; // 24 kHz mono PCM16
    if (since != null && receivedMs > 0) {
      fraction = ((now - since) / receivedMs).clamp(0.0, 1.0);
    } else if (since == null && _audio.reportsAudibleStart) {
      fraction = 0;
    }
    _cutReplyUtteranceId = _utteranceId;
    _cutReplyHeard = _lastCompleteThought(text, fraction);
  }

  String? _lastModelText() {
    for (var i = _lines.length - 1; i >= 0; i--) {
      if (!_lines[i].fromUser) return _lines[i].text;
      if (i < _lines.length - 2) break;
    }
    return null;
  }

  static String? _lastCompleteThought(String text, double fraction) {
    final heardChars = (text.length * fraction).floor();
    if (heardChars <= 0) return null;
    final heard = text.substring(0, heardChars);
    final boundary = RegExp(r'[.!?;](\s|$)');
    var end = -1;
    for (final match in boundary.allMatches(heard)) {
      end = match.start + 1;
    }
    final upTo = end > 0 ? heard.substring(0, end) : heard;
    final sentences = upTo.trim().split(RegExp(r'(?<=[.!?;])\s+'));
    final last = sentences.isEmpty ? '' : sentences.last.trim();
    return last.isEmpty ? null : last;
  }

  static int _rms(Uint8List pcm) {
    final samples = pcm.lengthInBytes ~/ 2;
    if (samples == 0) return 0;
    var sum = 0;
    for (var i = 0; i < samples; i++) {
      final offset = i * 2;
      var sample = pcm[offset] | (pcm[offset + 1] << 8);
      if (sample >= 0x8000) sample -= 0x10000;
      sum += sample * sample;
    }
    return math.sqrt(sum / samples).round();
  }

  // ---- Spoken commands -----------------------------------------------------

  /// Runs a standalone "stop" or "continue" once per utterance, only after the
  /// person paused (local end of speech) or the provider closed their input, so
  /// a provisional fragment can never run a command twice or mid-sentence.
  void _maybeApplyCommand() {
    if (_commandUtteranceId == _utteranceId) return;
    if (_eosAtMs == null && _providerEosAtMs == null) return;
    if (_localSpeech) return;
    final text = _utteranceText;
    if (text.trim().isEmpty) return;
    switch (classifyLiveCallCommand(text)) {
      case LiveCallVoiceCommand.stop:
        _applyStop();
      case LiveCallVoiceCommand.resume when _paused:
        _applyResume();
      case LiveCallVoiceCommand.resume:
      case LiveCallVoiceCommand.none:
        if (_paused) {
          // A different question while paused: answer it, forget the pause.
          _commandUtteranceId = _utteranceId;
          _paused = false;
          _pausedReply = null;
          _notice = null;
        }
    }
  }

  void _applyStop() {
    _commandUtteranceId = _utteranceId;
    if (_speaking) {
      // A stop recognized while a reply is audible (no local cutoff fired,
      // for example a quiet "stop") silences it now.
      final playedMs = _currentPlaybackPositionMs();
      final interruptedTurn = _providerTurnId;
      _cancelledAudioBlocked = true;
      _interruptedProviderTurnId = interruptedTurn ?? 0;
      if (!_providerTurnComplete) _interruptPending = true;
      _sendInterruptForActiveTurn(playedMs, turnId: interruptedTurn);
      _rememberCutReply(_nowMs());
      _stopPlayback();
    }
    if (_cutReplyUtteranceId == _utteranceId && _cutReplyHeard != null) {
      _pausedReply = _cutReplyHeard;
    }
    _paused = true;
    _thinking = false;
    _clearHeld(countAsDropped: true);
    _dropUntilNewUtterance = true;
    final seen = _maxSeenTurnId;
    if (seen != null) {
      _dropTurnFloor = math.max(_dropTurnFloor ?? seen, seen);
    }
    _haptics.endTurn();
    _notice = _pausedCopy;
    _closeLineOnNextUtterance = true;
    _logEventTiming('command', <String, int>{
      'utterance_id': _utteranceId,
      'stop': 1,
      'has_paused_reply': _pausedReply == null ? 0 : 1,
    });
    _notify();
  }

  void _applyResume() {
    _commandUtteranceId = _utteranceId;
    _paused = false;
    _pausedReply = null;
    _notice = _resumingCopy;
    _closeLineOnNextUtterance = true;
    _logEventTiming('command', <String, int>{
      'utterance_id': _utteranceId,
      'stop': 0,
    });
    _notify();
  }

  // ---- Held reply audio ----------------------------------------------------

  /// Whether new reply audio must wait: the person is still talking, or a
  /// short utterance has no transcript yet and could still be a "stop".
  bool _shouldHold() {
    if (_speaking) return false;
    if (_localSpeech && _speechDetectedMs != null) {
      // Only real local mic evidence holds a reply. A provider-only "heard
      // you" is answered by the provider's own reply: it decided the person
      // finished.
      final since = _heldSinceMs;
      return since == null || _nowMs() - since < _maxHoldWhileTalkingMs;
    }
    final eos = _eosAtMs;
    if (eos == null || _commandUtteranceId == _utteranceId) return false;
    if (_utteranceText.trim().isNotEmpty) return false;
    final spokenMs = _onsetKnown && _lastVoiceFrameAtMs != null
        ? _lastVoiceFrameAtMs! - _speechOnsetMs!
        : _shortUtteranceMs + 1;
    if (spokenMs > _shortUtteranceMs) return false;
    // Only where a "stop" is plausible: the words cut a reply off, or the call
    // is paused. A short question at an idle moment is never delayed.
    final couldBeStop = _paused || _cutReplyUtteranceId == _utteranceId;
    if (!couldBeStop) return false;
    return _nowMs() - eos < _commandWaitMs;
  }

  void _hold(Uint8List pcm, int? turnId) {
    if (_heldBytes + pcm.lengthInBytes > _maxHeldBytes) {
      _droppedChunks++;
      return;
    }
    _held.add((pcm, turnId));
    _heldSinceMs ??= _nowMs();
    _heldBytes += pcm.lengthInBytes;
    _heldChunks++;
    _scheduleHoldCheck();
  }

  void _scheduleHoldCheck() {
    if (_holdTimer != null) return;
    final now = _nowMs();
    final int wait;
    if (_localSpeech && _speechDetectedMs != null) {
      wait = _maxHoldWhileTalkingMs - (now - (_heldSinceMs ?? now));
    } else {
      final eos = _eosAtMs;
      if (eos == null) return;
      wait = _commandWaitMs - (now - eos);
    }
    _holdTimer = Timer(Duration(milliseconds: math.max(0, wait) + 10), () {
      _holdTimer = null;
      if (_disposed || !isActive) return;
      _resolveHeld();
      _notify();
    });
  }

  /// Plays held audio once nothing requires it to wait.
  void _resolveHeld() {
    if (_held.isEmpty) return;
    if (_shouldHold()) {
      _scheduleHoldCheck();
      return;
    }
    _releaseHeld();
  }

  void _releaseHeld() {
    final chunks = List<(Uint8List, int?)>.of(_held);
    _clearHeld();
    for (final (pcm, turnId) in chunks) {
      if (_isStale(turnId) || _shouldDrop(turnId)) {
        _droppedChunks++;
        continue;
      }
      _play(pcm, turnId);
    }
  }

  void _clearHeld({bool countAsDropped = false}) {
    if (countAsDropped) _droppedChunks += _held.length;
    _held.clear();
    _heldBytes = 0;
    _heldSinceMs = null;
    _holdTimer?.cancel();
    _holdTimer = null;
  }

  /// Audio of a turn cancelled by an interruption.
  bool _isStale(int? turnId) =>
      turnId != null &&
      ((_interruptedProviderTurnId != null &&
              turnId <= _interruptedProviderTurnId!) ||
          (_closedCancelledTurnId != null &&
              turnId <= _closedCancelledTurnId!));

  /// Like [_shouldDrop] for transcription words, without recording a floor.
  bool _shouldDropWords(int turnId) {
    if (_dropUntilNewUtterance) return true;
    final floor = _dropTurnFloor;
    return floor != null && turnId <= floor;
  }

  /// Audio answering a "stop": never played.
  bool _shouldDrop(int? turnId) {
    if (_dropUntilNewUtterance) {
      if (turnId != null) {
        _dropTurnFloor = math.max(_dropTurnFloor ?? turnId, turnId);
      }
      return true;
    }
    final floor = _dropTurnFloor;
    return floor != null && turnId != null && turnId <= floor;
  }

  // ---- Provider events -----------------------------------------------------

  void _onEvent(LiveCallEvent event) {
    if (_disposed || _releasing) return;
    // Once the call is over nothing may still add to the transcript, and only
    // the provider's own close can change the outcome.
    if (_isTerminal &&
        event is! LiveCallEnded &&
        event is! LiveCallEndingSoon) {
      return;
    }
    switch (event) {
      case LiveCallSafetyStop(:final guidance):
        if (guidance == null) {
          unawaited(_endForUnverifiableSpeech());
        } else {
          unawaited(_endForCrisis('', relayGuidance: guidance));
        }
      case LiveCallAudio(:final pcm, :final turnId):
        _onReplyAudio(pcm, turnId);
      case LiveCallInterrupted(:final turnId):
        if (turnId != null && turnId == _reviewedPlaybackTurn) {
          _endReviewedPlayback();
        }
        _onProviderInterrupted(turnId);
      case LiveCallTurnComplete(:final turnId):
        _onTurnComplete(turnId);
      case LiveCallUserSpeech(
        :final text,
        :final finished,
        :final interim,
        :final turnId,
        :final replace,
      ):
        _onUserTranscript(
          text,
          finished: finished,
          interim: interim,
          turnId: turnId,
          replace: replace,
        );
      case LiveCallModelSpeech(
        :final text,
        :final finished,
        :final turnId,
        :final verifiedCitation,
        :final spokenLeadText,
        :final localPlayback,
        :final replace,
      ):
        // A transcript of the replacement turn can lead its audio. Once it is
        // here, any earlier suspect turn is a different, superseded reply.
        if (turnId != null && _suspectTurn != null && turnId > _suspectTurn!) {
          _blockSuspectTurn();
        }
        if (turnId != null && (_isStale(turnId) || _shouldDropWords(turnId))) {
          // Words of a cancelled reply or of a dropped stop acknowledgement,
          // bound to their own turn: never shown, never on another line.
          _staleWordsDropped++;
          return;
        }
        if (_dropUntilNewUtterance ||
            (_dropTurnFloor != null &&
                _maxSeenTurnId != null &&
                _maxSeenTurnId! <= _dropTurnFloor! &&
                !_speaking)) {
          // The words of a dropped acknowledgement are not shown either.
          return;
        }
        if (turnId == null &&
            _cancelledAudioBlocked &&
            !_speaking &&
            _held.isEmpty) {
          // Late words of the reply that was just cut off, from a transport
          // without turn ids: they were never heard, and must not be glued
          // onto the replacement's line. With a turn id, a newer turn is the
          // replacement itself and its words are shown the moment they
          // arrive, even before its first audio (they used to wait, or be
          // lost, whenever the transcript outran the audio).
          _staleWordsDropped++;
          return;
        }
        if ((verifiedCitation != null || localPlayback) && turnId != null) {
          _reviewedPlaybackTurn = turnId;
          _clearPreroll();
        }
        _appendModelSpeech(
          text,
          finished: finished,
          turnId: turnId,
          verifiedCitation: verifiedCitation,
          spokenLeadText: spokenLeadText,
          replace: replace,
        );
      case LiveCallEndingSoon():
        unawaited(
          end(status: LiveCallStatus.disconnected, message: _timeLimitCopy),
        );
      case LiveCallEnded(:final failure):
        // A normal provider close is the connection limit, not a fault.
        _onTransportLost(failure ?? LiveCallFailure.closed);
    }
  }

  void _onReplyAudio(Uint8List pcm, int? turnId) {
    if (_blocked) return;
    if (turnId != null) {
      _maxSeenTurnId = math.max(_maxSeenTurnId ?? turnId, turnId);
      _providerCurrentTurn = math.max(_providerCurrentTurn, turnId);
    }
    void logDropped(int reasonCode) {
      final key = '${turnId ?? -1}:$reasonCode';
      if (_loggedDropKeys.length < 200 && _loggedDropKeys.add(key)) {
        _logEventTiming('audio_dropped', <String, int>{
          'utterance_id': _utteranceId,
          'window': _windows.isEmpty ? -1 : _windows.last.index,
          'provider_turn_id': turnId ?? -1,
          'playback_turn_id': _playbackTurnId,
          'at_ms': _nowMs(),
          'reason_code': reasonCode,
        });
      }
    }

    // Late chunks of the interrupted reply must not resume playback after the
    // flush. Only that turn is blocked: a newer turn id is the replacement.
    if (_isStale(turnId)) {
      _droppedChunks++;
      _staleAudioBytes += pcm.lengthInBytes;
      _lastStaleAudioAtMs = _nowMs();
      logDropped(1);
      return;
    }
    final suspect = _suspectTurn;
    if (suspect != null && turnId != null) {
      if (turnId == suspect && (_localSpeech || _suspectDropped)) {
        // The old answer, generated before the provider heard the new
        // question: drop it and everything else of that turn.
        _suspectDropped = true;
        _suspectTurn = null;
        _suspectDrops++;
        _cancelPendingReply(reason: 'speech');
        _droppedChunks++;
        _staleAudioBytes += pcm.lengthInBytes;
        _lastStaleAudioAtMs = _nowMs();
        logDropped(2);
        return;
      }
      if (turnId > suspect) _blockSuspectTurn();
      if (turnId >= suspect) _suspectTurn = null;
    }
    if (turnId != null &&
        _interruptedProviderTurnId != null &&
        turnId > _interruptedProviderTurnId!) {
      _cancelledAudioBlocked = false;
      _interruptedProviderTurnId = null;
    }
    if (_shouldDrop(turnId)) {
      _droppedChunks++;
      logDropped(3);
      return;
    }
    if (_firstReplyAudioReceivedAtMs == null) {
      _firstReplyAudioReceivedAtMs = _nowMs();
      _logEventTiming('first_reply_audio', <String, int>{
        'utterance_id': _utteranceId,
        'window': _windows.isEmpty ? -1 : _windows.last.index,
        'provider_turn_id': turnId ?? -1,
        'playback_turn_id': _playbackTurnId,
        'at_ms': _firstReplyAudioReceivedAtMs!,
        'since_eos_ms': _eosAtMs == null
            ? -1
            : _firstReplyAudioReceivedAtMs! - _eosAtMs!,
        'since_activity_end_ms': _activityEndAtMs == null
            ? -1
            : _firstReplyAudioReceivedAtMs! - _activityEndAtMs!,
        'since_activity_end_write_ms': _activityEndWriteAtMs == null
            ? -1
            : _firstReplyAudioReceivedAtMs! - _activityEndWriteAtMs!,
      });
    }
    _replySinceUserLine = true;
    if (_stalled || _stallTimer != null) {
      _stalled = false;
      _stallTimer?.cancel();
      _stallTimer = null;
    }
    if (_shouldHold()) {
      _hold(pcm, turnId);
      _notify();
      return;
    }
    if (_held.isNotEmpty) _releaseHeld();
    _play(pcm, turnId);
  }

  void _play(Uint8List pcm, int? turnId) {
    if (turnId != null && turnId != _providerTurnId) {
      // A new provider turn began before the prior drain callback reached
      // Dart. Its callback must not complete this turn.
      _providerTurnId = turnId;
      _playbackTurnId++;
      _providerTurnComplete = false;
      _playbackDrained = false;
      _turnReceivedBytes = 0;
    } else if (_providerTurnComplete) {
      _playbackTurnId++;
      _providerTurnComplete = false;
      _playbackDrained = false;
    }
    if (!_speaking) {
      _playbackTurnId++;
      _providerTurnComplete = false;
      _playbackDrained = false;
    }
    if (_playbackTurnId != _syncPlaybackTurnId) {
      _finishPreviousSyncLine();
      _syncPlaybackTurnId = _playbackTurnId;
      _syncProviderTurnId = turnId;
      _syncTurnBytes = 0;
      _syncTurnComplete = false;
      _syncDrained = false;
      _syncAudible = false;
      _syncAudibleAtMs = null;
      _syncNativePlayedMs = 0;
      _syncNativeProgressAtMs = null;
      _syncHasNativeProgress = false;
      _syncRevealedChars = 0;
      _syncLeadText = null;
      _syncLeadDisplayLength = 0;
      _syncCheckpoints.clear();
      _stopSyncTimer();
      final openModel = _openModelLine;
      if (openModel != null &&
          openModel < _lines.length &&
          (_openModelLineTurn == null ||
              turnId == null ||
              _openModelLineTurn == turnId)) {
        _syncLineId = _lines[openModel].id;
      } else if (_lastModelLineId != null &&
          (_lastModelLineTurn == null ||
              turnId == null ||
              _lastModelLineTurn == turnId)) {
        _syncLineId = _lastModelLineId;
      } else {
        _syncLineId = null;
      }
      _visibleLinesVersion++;
    }
    _syncFallbackTimer?.cancel();
    _syncFallbackTimer = null;
    _syncTurnBytes += pcm.lengthInBytes;
    // Every reply is announced to the sink before its first chunk, so the
    // platform reports playback start once per reply, with this id.
    if (_playbackTurnId != _announcedReplyTurn) {
      _announcedReplyTurn = _playbackTurnId;
      _audio.beginReply(_playbackTurnId);
    }
    _duplex?.playbackChunk(pcm);
    _audio.add(pcm);
    _firstReplyPlayedAtMs ??= _nowMs();
    _turnReceivedBytes += pcm.lengthInBytes;
    _thinking = false;
    if (_cutoffAtMs != null && _firstNewAudioAtMs == null) {
      _firstNewAudioAtMs = _nowMs();
      _logBargeIn(provider: _providerInterruptAtMs != null);
    }
    if (_paused) {
      // A reply after a pause (continue or a new question) ends the pause.
      _paused = false;
      _pausedReply = null;
    }
    // A new audible-bound reply supersedes "interrupted", "paused" and
    // "continuing": none of them is true any more.
    if (!_speaking) _notice = null;
    if (!_speaking) {
      _speaking = true;
      _audible = false;
      _audibleSinceMs = null;
      // Speech state from before this reply must not block the next barge-in
      // (a stale flag used to skip the local cutoff entirely).
      _localSpeech = false;
      _voiceFrames = 0;
      _candidateOnsetMs = null;
      _bargeInOnset = false;
      _nearMissFrames = 0;
      _nearMissMaxRms = 0;
      _nearMissLogged = false;
      _speakingSinceMs = _callClock.elapsedMilliseconds;
      _armSilentRouteCheck();
      _notify();
    }
  }

  void _onProviderInterrupted(int? turnId) {
    final cancelled = turnId ?? _providerTurnId ?? 0;
    _providerInterruptAtMs ??= _nowMs();
    if (_manual) _matchAck(turnId, _nowMs());
    if (turnId != null && _suspectTurn != null && turnId >= _suspectTurn!) {
      // The provider cancelled the old answer itself.
      _suspectTurn = null;
    }
    if (turnId != null) {
      _completedProviderTurns.add(turnId);
      _providerCurrentTurn = math.max(_providerCurrentTurn, turnId + 1);
    }
    // Held audio of the cancelled reply is never played.
    if (_held.isNotEmpty) {
      final before = _held.length;
      _held.removeWhere((chunk) {
        final id = chunk.$2;
        return id == null || id <= cancelled;
      });
      _droppedChunks += before - _held.length;
      _heldBytes = _held.fold(0, (sum, c) => sum + c.$1.lengthInBytes);
    }
    final playingNewer =
        _speaking &&
        turnId != null &&
        _providerTurnId != null &&
        turnId < _providerTurnId!;
    if (playingNewer) {
      // A late interruption of an older turn: the replacement keeps playing.
      _logBargeIn(provider: true);
      return;
    }
    _cancelledAudioBlocked = true;
    _interruptedProviderTurnId = math.max(
      _interruptedProviderTurnId ?? cancelled,
      cancelled,
    );
    if (!_speaking) {
      // A local cutoff already stopped the audio, or nothing was playing. This
      // event only adds timing: it must not reopen Hearing you after the
      // person finished, which used to leave the call stuck there.
      _logBargeIn(provider: true);
      _notify();
      return;
    }
    _interruptPending = !_providerTurnComplete;
    _cutoffAtMs = _nowMs();
    _interruptions++;
    _logInterruption();
    _logBargeIn(provider: true);
    _rememberCutReply(_nowMs());
    _stopPlayback();
    _notice = _interruptedCopy;
    // The provider heard the person start talking. If the local detector
    // missed it (very quiet speech), the provider's word is the fallback for
    // Hearing you; the next 700 ms of local silence moves on to Thinking.
    if (!_localSpeech) {
      if (_replySinceUserLine || _speechOnsetMs == null) {
        _beginUtterance(
          null,
          known: false,
          kind: LiveCallTurnKind.afterInterrupt,
        );
      }
      _providerHeard();
    }
    _notify();
  }

  void _onTurnComplete(int? turnId) {
    if (turnId != null) {
      _completedProviderTurns.add(turnId);
      _providerCurrentTurn = math.max(_providerCurrentTurn, turnId + 1);
    }
    if (turnId != null && turnId == _interruptedProviderTurnId) {
      // The cancelled reply is closed; the guard has done its job. Nothing
      // about the current or replacement turn changes.
      _cancelledTurnCompleteAtMs ??= _nowMs();
      _logEventTiming('cancelled_turn_complete', <String, int>{
        'utterance_id': _utteranceId,
        'provider_turn_id': turnId,
        'since_onset_ms': _onsetKnown
            ? _cancelledTurnCompleteAtMs! - _speechOnsetMs!
            : -1,
        'stale_audio_ms': _staleAudioBytes ~/ 48,
      });
      _interruptPending = false;
      _cancelledAudioBlocked = false;
      _closedCancelledTurnId = math.max(
        _closedCancelledTurnId ?? turnId,
        turnId,
      );
      _interruptedProviderTurnId = null;
      return;
    }
    if (turnId == null && _interruptPending) {
      // Without turn ids the first completion after an interruption closes the
      // cancelled turn. It must not close the person's barge-in line.
      _interruptPending = false;
      _cancelledAudioBlocked = false;
      _interruptedProviderTurnId = null;
      if (!_speaking) return;
      _providerTurnComplete = true;
      _syncTurnComplete = true;
      final playbackTurnId = _playbackTurnId;
      unawaited(_audio.waitForPlaybackDrain(playbackTurnId));
      _finishTurnIfReady(playbackTurnId);
      _updateSyncReveal();
      return;
    }
    if (turnId != null && _dropTurnFloor != null && turnId <= _dropTurnFloor!) {
      // The acknowledgement of a stop finished without being played.
      _finalizeModelLine();
      return;
    }
    // A completion from a superseded provider turn must not end the turn
    // that is currently speaking.
    if (turnId != null &&
        _providerTurnId != null &&
        turnId < _providerTurnId!) {
      return;
    }
    _haptics.endTurn();
    _interruptPending = false;
    _finalizeModelLine();
    _syncTurnComplete = true;
    _syncFallbackTimer?.cancel();
    _syncFallbackTimer = null;
    if (_syncTurnBytes == 0) {
      _syncDrained = true;
    }
    _updateSyncReveal();
    _finalizeUserLine();
    _replySinceUserLine = false;
    if (_interruptedProviderTurnId == null) _cancelledAudioBlocked = false;
    if (turnId != null) _providerTurnId = turnId;
    if (_held.isNotEmpty) {
      // The whole reply arrived while held; it still plays once released.
      _notify();
      return;
    }
    if (!_speaking && turnId != null && turnId == _reviewedPlaybackTurn) {
      _endReviewedPlayback();
    }
    if (_speaking) {
      _providerTurnComplete = true;
      final playbackTurnId = _playbackTurnId;
      unawaited(_audio.waitForPlaybackDrain(playbackTurnId));
      _finishTurnIfReady(playbackTurnId);
    } else if (_thinking && _firstReplyAudioReceivedAtMs == null) {
      // The provider closed a turn with no audio: stop waiting.
      _thinking = false;
      _notify();
    } else {
      _notify();
    }
  }

  void _clearTurnCaptionTracking() {
    _openUserLineTurn = null;
    _maxSeenUserTurnId = null;
    _userLineIdByTurn.clear();
    _userRawByTurn.clear();
    _modelLineIdByTurn.clear();
    _modelRawByTurn.clear();
    _lineTurnById.clear();
    _completedProviderTurns.clear();
    _pendingCutoffInterruptSent = false;
  }

  int _currentPlaybackPositionMs() =>
      _speaking ? _currentSyncPlayedMs().clamp(0, maxRelayPlayedMs) : 0;

  void _sendInterruptForActiveTurn(int playedMs, {int? turnId}) {
    final target = turnId ?? _providerTurnId;
    if (target == null) return;
    unawaited(
      _transport?.sendInterrupt(
            turnId: target,
            playedMs: playedMs.clamp(0, maxRelayPlayedMs),
          ) ??
          Future<void>.value(),
    );
  }

  void _onUserTranscript(
    String text, {
    required bool finished,
    bool interim = false,
    int? turnId,
    bool replace = false,
  }) {
    if (turnId != null) {
      _onTurnUserTranscript(
        text,
        finished: finished,
        interim: interim,
        turnId: turnId,
        replace: replace,
      );
      return;
    }
    final now = _nowMs();
    if (interim) _interimEvents++;
    final hasWords = text.trim().isNotEmpty;
    final missedLocally =
        hasWords &&
        _speechDetectedMs == null &&
        !_localSpeech &&
        _eosAtMs == null;
    if (hasWords) {
      final belongsToCurrent =
          _speechOnsetMs != null || _localSpeech || _utteranceId > 0;
      // A late final correction of the previous line is not a new question.
      final lateLine = _lateCorrectionLine(text);
      final newUtterance =
          lateLine == null &&
          !_localSpeech &&
          (!belongsToCurrent ||
              (_replySinceUserLine && !_speaking && _held.isEmpty));
      if (newUtterance) {
        // Words the local detector did not catch. The onset is unknown, so
        // timings relative to it are reported as unknown, never as zero.
        _beginUtterance(null, known: false);
      }
    }
    if (finished) {
      _providerEosAtMs ??= now;
      // The provider closed input the local detector never opened.
      if (_localSpeech && _speechDetectedMs == null) {
        _finishLocalUtterance(now);
      }
    }
    final accepted = _appendUserSpeech(
      text,
      finished: finished,
      interim: interim,
    );
    if (accepted && hasWords) {
      if (missedLocally) {
        // The provider heard words the local detector missed (quiet speech).
        _localMisses++;
        _logEventTiming('local_detect_missed', <String, int>{
          'utterance_id': _utteranceId,
          'interim': interim ? 1 : 0,
        });
      }
      if (!_localSpeech &&
          !_speaking &&
          _eosAtMs == null &&
          _speechDetectedMs == null &&
          !finished) {
        // Provider-only words, still open: the fallback for Hearing you.
        _providerHeard();
      }
      if (interim) {
        _firstInterimFieldAtMs ??= now;
      } else {
        _firstFinalTranscriptAtMs ??= now;
      }
      if (_firstInterimAtMs == null) {
        _firstInterimAtMs = now;
        final window = _windows.isEmpty ? null : _windows.last;
        _logEventTiming('first_interim', <String, int>{
          'interim_field': interim ? 1 : 0,
          'utterance_id': _utteranceId,
          'window': window?.index ?? -1,
          'provider_turn_id': _providerTurnId ?? -1,
          'playback_turn_id': _playbackTurnId,
          'at_ms': now,
          'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
          'frames_sent': _framesSinceOnset,
          // Separates provider transcription latency from our own end-of-speech
          // debounce and socket write.
          'since_activity_end_write_ms': _activityEndWriteAtMs == null
              ? -1
              : now - _activityEndWriteAtMs!,
          'window_start_ms': _onsetKnown && window != null
              ? window.startAtMs - _speechOnsetMs!
              : -1,
          'window_end_ms': _onsetKnown && window?.endAtMs != null
              ? window!.endAtMs! - _speechOnsetMs!
              : -1,
          'window_end_write_ms': _onsetKnown && window?.endWriteAtMs != null
              ? window!.endWriteAtMs! - _speechOnsetMs!
              : -1,
          'silence_ms': _lastVoiceFrameAtMs == null
              ? -1
              : now - _lastVoiceFrameAtMs!,
        });
      }
      if (finished &&
          !_speaking &&
          !_paused &&
          !_blocked &&
          isActive &&
          _speechDetectedMs == null) {
        // Provider closed an utterance the local detector never opened (e.g. a
        // quiet single-chunk final transcript): move straight to Thinking.
        _thinking = true;
        _submittedAtMs ??= now;
        _armStallTimer();
      }
    }
    _maybeApplyCommand();
    _resolveHeld();
    _notify();
  }

  void _providerHeard() {
    _localSpeech = true;
    _thinking = false;
    _lastVoiceMs = _nowMs();
  }

  void _onPlaybackDrained(int turnId) {
    if (_disposed || _releasing || turnId != _playbackTurnId) return;
    _playbackDrained = true;
    _syncDrained = true;
    _syncTurnComplete = true;
    _updateSyncReveal();
    _finishTurnIfReady(turnId);
  }

  void _onPlaybackProgress(int turnId, int playedMs) {
    if (_disposed || _releasing || !isActive || turnId != _playbackTurnId) {
      return;
    }
    _syncAudible = true;
    _syncAudibleAtMs ??= _nowMs();
    _syncHasNativeProgress = true;
    if (playedMs > _syncNativePlayedMs) {
      _syncNativePlayedMs = playedMs;
    }
    _syncNativeProgressAtMs = _nowMs();
    _ensureSyncTimer();
    if (_updateSyncReveal()) _notify();
  }

  void _stopSyncTimer() {
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncFallbackTimer?.cancel();
    _syncFallbackTimer = null;
  }

  void _resetSyncState({bool clearFrozen = false}) {
    _stopSyncTimer();
    _syncLineId = null;
    _syncPlaybackTurnId = null;
    _syncProviderTurnId = null;
    _syncTurnBytes = 0;
    _syncTurnComplete = false;
    _syncDrained = false;
    _syncAudible = false;
    _syncAudibleAtMs = null;
    _syncNativePlayedMs = 0;
    _syncNativeProgressAtMs = null;
    _syncHasNativeProgress = false;
    _syncRevealedChars = 0;
    _syncLeadText = null;
    _syncLeadDisplayLength = 0;
    _syncCheckpoints.clear();
    if (clearFrozen) _frozenSyncLengths.clear();
    _visibleLinesVersion++;
  }

  void _finishPreviousSyncLine() {
    if (_syncLineId == null) return;
    _stopSyncTimer();
    _syncLineId = null;
    _visibleLinesVersion++;
  }

  void _freezeSyncOnInterrupt() {
    final lineId = _syncLineId;
    if (lineId == null) return;
    if (_audio.reportsAudibleStart && _syncTurnBytes > 0) {
      _frozenSyncLengths[lineId] = _syncRevealedChars;
    }
    _syncLineId = null;
    _stopSyncTimer();
    _visibleLinesVersion++;
  }

  void _armSyncFallbackTimer(int lineId) {
    if (_syncFallbackTimer != null) return;
    _syncFallbackTimer = Timer(const Duration(milliseconds: 350), () {
      _syncFallbackTimer = null;
      if (_disposed || !isActive) return;
      if (_syncLineId != lineId || _syncTurnBytes > 0 || _syncTurnComplete) {
        return;
      }
      _syncTurnComplete = true;
      _syncDrained = true;
      if (_updateSyncReveal()) _notify();
    });
  }

  void _ensureSyncTimer() {
    if (_syncTimer != null ||
        !_audio.reportsAudibleStart ||
        _syncLineId == null ||
        (_syncTurnComplete && _syncDrained)) {
      return;
    }
    _syncTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      if (_disposed || !isActive || _syncLineId == null) {
        _syncTimer?.cancel();
        _syncTimer = null;
        return;
      }
      if (_updateSyncReveal()) {
        _notify();
      }
      if (_syncTurnComplete && _syncDrained) {
        _syncTimer?.cancel();
        _syncTimer = null;
      }
    });
  }

  int _currentSyncPlayedMs() {
    if (!_syncAudible) return 0;
    if (_syncHasNativeProgress) {
      final at = _syncNativeProgressAtMs;
      final extra = at == null ? 0 : math.min(120, math.max(0, _nowMs() - at));
      return _syncNativePlayedMs + extra;
    }
    final since = _syncAudibleAtMs;
    return since == null ? 0 : math.max(0, _nowMs() - since);
  }

  bool _updateSyncReveal() {
    final lineId = _syncLineId;
    if (lineId == null) return false;
    LiveCallLine? targetLine;
    for (var i = _lines.length - 1; i >= 0; i--) {
      if (_lines[i].id == lineId) {
        targetLine = _lines[i];
        break;
      }
    }
    if (targetLine == null) {
      _stopSyncTimer();
      return false;
    }
    final fullText = targetLine.text;
    if (fullText.isEmpty) return false;
    final previous = _syncRevealedChars;
    int next = previous;
    if (!_audio.reportsAudibleStart) {
      next = fullText.length;
      _syncTimer?.cancel();
      _syncTimer = null;
    } else if (_syncTurnBytes == 0) {
      if (_syncTurnComplete || _syncDrained) {
        next = fullText.length;
        _syncTimer?.cancel();
        _syncTimer = null;
      }
    } else if (!_syncAudible) {
      if (_syncTurnComplete && _syncDrained) {
        next = fullText.length;
        _syncTimer?.cancel();
        _syncTimer = null;
      }
    } else if (_syncTurnComplete && _syncDrained) {
      next = fullText.length;
      _syncTimer?.cancel();
      _syncTimer = null;
    } else {
      final receivedAudioMs = _syncTurnBytes / 48.0;
      var msPerWeight = 58.0;
      if (receivedAudioMs >= 500 && _syncCheckpoints.isNotEmpty) {
        for (var i = _syncCheckpoints.length - 1; i >= 0; i--) {
          final cp = _syncCheckpoints[i];
          if (cp.audioMs >= 500 && cp.chars >= 12 && cp.chars <= fullText.length) {
            final weight = spokenTextWeight(fullText.substring(0, cp.chars));
            if (weight > 0) {
              msPerWeight = (cp.audioMs / weight).clamp(40.0, 95.0);
              break;
            }
          }
        }
      }
      final leadWeight = (_syncLeadText != null && _syncLeadText!.isNotEmpty)
          ? spokenTextWeight(_syncLeadText!)
          : 0.0;
      final bodyText = _syncLeadDisplayLength > 0
          ? fullText.substring(_syncLeadDisplayLength.clamp(0, fullText.length))
          : fullText;
      final totalWeight = leadWeight + spokenTextWeight(bodyText);
      final totalDurationMs = _syncTurnComplete
          ? receivedAudioMs
          : math.max(receivedAudioMs, totalWeight * msPerWeight);
      final fraction = totalDurationMs <= 0
          ? 1.0
          : (_currentSyncPlayedMs() / totalDurationMs).clamp(0.0, 1.0);
      final targetChars = revealSpokenWordLength(
        fullText,
        fraction,
        leadText: _syncLeadText,
        leadDisplayLength: _syncLeadDisplayLength,
      );
      if (targetChars > previous) {
        if (targetChars - previous <= 16) {
          next = targetChars;
        } else {
          final step = math.max(1, ((targetChars - previous) * 0.4).ceil());
          next = revealWordBoundaryLength(fullText, previous + step);
        }
      }
    }
    if (next == previous) return false;
    _syncRevealedChars = next;
    _visibleLinesVersion++;
    return true;
  }

  void _finishTurnIfReady(int turnId) {
    if (turnId != _playbackTurnId ||
        !_providerTurnComplete ||
        !_playbackDrained ||
        !_speaking) {
      return;
    }
    _speaking = false;
    if (_manual &&
        _outputRoute == 'speaker' &&
        !_localSpeech &&
        !_activityOpen) {
      // Drop residual speaker echo and its pre-roll after a natural drain.
      _speakerEchoUntilMs = _nowMs() + 220;
      _clearPreroll();
      _candidateOnsetMs = null;
      _voiceFrames = 0;
    }
    if (_reviewedPlaybackTurn != null &&
        _reviewedPlaybackTurn == _providerTurnId) {
      _endReviewedPlayback();
    }
    _audible = false;
    _audibleSinceMs = null;
    _silentRouteTimer?.cancel();
    _notify();
  }

  void _endReviewedPlayback() {
    _reviewedPlaybackTurn = null;
    _reviewedEchoUntilMs = _nowMs() + 220;
  }

  bool _appendUserSpeech(
    String text, {
    bool finished = false,
    bool interim = false,
  }) {
    final incoming = text.trim();
    if (incoming.isEmpty && !finished) {
      // Preserve a whitespace-only delta's trailing boundary on an open line.
      if (!interim && _openUserLine != null && text.isNotEmpty) {
        _caption.addFinal(text, finished: false);
      }
      return false;
    }
    final now = _nowMs();
    final previousTranscriptAt = _lastTranscriptAtMs;
    var openedNew = false;
    if (_openUserLine == null) {
      final late = _lateCorrectionLine(incoming);
      if (late != null) {
        _openUserLine = late;
        _lateUserLineOpen = true;
        _lateLineTimer?.cancel();
        _caption.seed(_lines[late].text);
        _linesVersion++;
        _lines[late] = _lines[late].copyWith(interim: true);
      } else {
        if (incoming.isEmpty) return false;
        final lateStart = _replySinceUserLine || _speaking;
        // This line is already a fresh one: the utterance that confirms these
        // words locally a moment later must not close it again (it used to
        // split "Thank" from "Thank you, that helps." after a typed message).
        _closeLineOnNextUtterance = false;
        _replySinceUserLine = false;
        // User and model transcription can arrive out of order. When the reply
        // started before the person's words arrived, keep the transcript in
        // spoken order by placing their line before that reply.
        var at = _lines.length;
        if (lateStart && _openModelLine != null) at = _openModelLine!;
        _linesVersion++;
        _lines.insert(
          at,
          LiveCallLine(fromUser: true, text: '', interim: true, id: ++_lineIds),
        );
        _openUserLine = at;
        openedNew = true;
        if (_openModelLine != null && _openModelLine! >= at) {
          _openModelLine = _openModelLine! + 1;
        }
        if (!_captionFreshUtterance) _caption.beginUtterance();
        _captionFreshUtterance = false;
        _lateUserLineOpen = lateStart;
      }
    }
    final window = _windows.isEmpty ? null : _windows.last.index;
    final newWindow =
        window != null &&
        _lastCaptionWindowIndex != null &&
        window != _lastCaptionWindowIndex;
    final kind = interim
        ? _caption.addInterim(incoming)
        // Finals are deltas; keep their whitespace so a mid-word fragment
        // ("He" + "llo") joins without inventing a word break. A window opened
        // after a natural pause is a word break even if the provider omits it.
        : _caption.addFinal(text, finished: finished, separated: newWindow);
    _lastCaptionKind = kind;
    if (kind != CaptionChunkKind.stale && window != null) {
      _lastCaptionWindowIndex = window;
    }
    _captionChunks++;
    if (kind == CaptionChunkKind.stale) {
      // A late correction of the interrupted question, not the new one. If it
      // was the chunk that opened the line, do not leave an empty bubble.
      if (openedNew &&
          _openUserLine != null &&
          _lines[_openUserLine!].text.trim().isEmpty) {
        final at = _openUserLine!;
        _lines.removeAt(at);
        _openUserLine = null;
        if (_openModelLine != null && _openModelLine! > at) {
          _openModelLine = _openModelLine! - 1;
        }
        _linesVersion++;
      }
      _staleCaptionChunks++;
      _logEventTiming('caption_stale', <String, int>{
        'utterance_id': _utteranceId,
        'window': _windows.isEmpty ? -1 : _windows.last.index,
        'interim': interim ? 1 : 0,
        'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
      });
      _notify();
      return false;
    }
    _lastTranscriptAtMs = now;
    _captionUpdates++;
    final shown = _caption.text;
    if (shown.trim().isNotEmpty) _waitingForFirstWords = false;
    _utteranceText = shown;
    _linesVersion++;
    _lines[_openUserLine!] = _lines[_openUserLine!].copyWith(
      text: shown,
      interim: true,
    );
    _touchCaptionLinger(now);
    if (_lateUserLineOpen) _armLateLineFinalize();
    _logEventTiming('caption_chunk', <String, int>{
      'utterance_id': _utteranceId,
      'window': _windows.isEmpty ? -1 : _windows.last.index,
      'kind': kind.index,
      'interim_field': interim ? 1 : 0,
      'finished': finished ? 1 : 0,
      'chunk': _captionChunks,
      'text_len': shown.length,
      'raw_len': text.length,
      'lead_space':
          text.isNotEmpty &&
              (text.codeUnitAt(0) == 0x20 || text.codeUnitAt(0) == 0x09)
          ? 1
          : 0,
      'since_onset_ms': _onsetKnown ? now - _speechOnsetMs! : -1,
      'since_prev_chunk_ms': previousTranscriptAt == null
          ? -1
          : now - previousTranscriptAt,
      'since_activity_end_write_ms': _activityEndWriteAtMs == null
          ? -1
          : now - _activityEndWriteAtMs!,
    });
    // Act on the first match instead of waiting for the transcript to finish:
    // the model may already be answering.
    if (_safety.isCrisis(shown)) {
      unawaited(_endForCrisis(shown));
    }
    return incoming.isNotEmpty;
  }

  /// Returns the index of the previous user line when [incoming] is a late
  /// correction of it, rather than words from a new question. The utterance id
  /// is the identity: a new question has already begun a fresh utterance.
  int? _lateCorrectionLine(String incoming) {
    final index = _lastUserLineIndex;
    final at = _lastUserLineFinalizedAtMs;
    if (index == null || at == null) return null;
    if (_utteranceId != _lastUserLineUtteranceId) return null;
    if (_nowMs() - at > _lateCorrectionWindowMs) return null;
    if (index >= _lines.length || !_lines[index].fromUser) return null;
    final base = _lines[index].text.trim();
    final next = incoming.trim();
    if (base.isEmpty || next.isEmpty) return null;
    final a = next.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final b = base.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (a.startsWith(b) || b.startsWith(a)) return index;
    final aw = a.split(' ');
    final bw = b.split(' ');
    var n = 0;
    while (n < aw.length && n < bw.length && aw[n] == bw[n]) {
      n++;
    }
    return n >= 2 && n * 2 >= bw.length ? index : null;
  }

  /// Keeps a caption that landed while the reply was already playing on screen
  /// long enough to read, then lets it go. Not a rule that can hide first words:
  /// the words are visible the frame they arrive.
  void _touchCaptionLinger(int now) {
    _captionLingerUntilMs = now + _captionLingerMs;
    _captionLingerTimer?.cancel();
    _captionLingerTimer = Timer(
      const Duration(milliseconds: _captionLingerMs),
      () {
        if (_disposed) return;
        _captionLingerUntilMs = null;
        _notify();
      },
    );
  }

  void _armLateLineFinalize() {
    _lateLineTimer?.cancel();
    _lateLineTimer = Timer(const Duration(milliseconds: 1800), () {
      if (_disposed || _openUserLine == null) return;
      _finalizeUserLine();
      _notify();
    });
  }

  /// A new spoken question while the previous answer is still being prepared.
  /// Audio already held for that answer proves it belongs to the old question:
  /// cancel it now. Otherwise the pending turn is only suspect: its audio is
  /// dropped while the person is still speaking the new question, and played
  /// if it first arrives after they finish (the provider may be answering both
  /// halves as one request, and must not go silent).
  ///
  /// A suspect turn becomes cancelled as soon as a *newer provider turn*
  /// appears ([_blockSuspectTurn]): that is proof the provider treated the new
  /// question as a separate reply, so late packets of the old turn must never
  /// play or join the new turn's caption.
  void _supersedePendingReply({required String reason}) {
    if (_held.isNotEmpty) {
      _cancelPendingReply(reason: reason);
      return;
    }
    _suspectTurn = _providerCurrentTurn;
    _suspectDropped = false;
  }

  /// The provider started a different turn while an earlier one was only
  /// suspect. Block that earlier turn by id so its late audio and words cannot
  /// be rendered as the replacement reply.
  void _blockSuspectTurn() {
    final suspect = _suspectTurn;
    if (suspect == null) return;
    _suspectTurn = null;
    _interruptedProviderTurnId = math.max(
      _interruptedProviderTurnId ?? suspect,
      suspect,
    );
    _dropTurnFloor = math.max(_dropTurnFloor ?? suspect, suspect);
    _logEventTiming('superseded_turn_blocked', <String, int>{
      'utterance_id': _utteranceId,
      'provider_turn_id': suspect,
    });
  }

  /// A new request supersedes the reply the provider is still preparing
  /// (nothing audible yet): its audio and words are blocked by turn id, so a
  /// late answer to the old question can never play before, after or mixed
  /// into the answer to the new one.
  void _cancelPendingReply({required String reason}) {
    final pending = _providerCurrentTurn;
    _pendingCancels++;
    _cancelledAudioBlocked = true;
    _interruptedProviderTurnId = math.max(
      _interruptedProviderTurnId ?? pending,
      pending,
    );
    _providerCurrentTurn = pending + 1;
    if (_held.isNotEmpty) {
      final before = _held.length;
      _held.removeWhere((chunk) {
        final id = chunk.$2;
        return id == null || id <= pending;
      });
      _droppedChunks += before - _held.length;
      _heldBytes = _held.fold(0, (sum, c) => sum + c.$1.lengthInBytes);
      if (_held.isEmpty) _heldSinceMs = null;
    }
    _logEventTiming('pending_reply_cancelled', <String, int>{
      'utterance_id': _utteranceId,
      'provider_turn_id': pending,
      'typed': reason == 'typed' ? 1 : 0,
    });
  }

  void _removeLineAt(int index) {
    _linesVersion++;
    final removed = _lines.removeAt(index);
    _lineTurnById.remove(removed.id);
    if (_openUserLine == index) {
      _openUserLine = null;
      _openUserLineTurn = null;
    } else if (_openUserLine != null && _openUserLine! > index) {
      _openUserLine = _openUserLine! - 1;
    }
    if (_openModelLine == index) {
      _openModelLine = null;
    } else if (_openModelLine != null && _openModelLine! > index) {
      _openModelLine = _openModelLine! - 1;
    }
    if (_lastUserLineIndex == index) {
      _lastUserLineIndex = null;
      _lastUserLineFinalizedAtMs = null;
    } else if (_lastUserLineIndex != null && _lastUserLineIndex! > index) {
      _lastUserLineIndex = _lastUserLineIndex! - 1;
    }
  }

  void _onTurnUserTranscript(
    String text, {
    required bool finished,
    required bool interim,
    required int turnId,
    required bool replace,
  }) {
    final now = _nowMs();
    if (interim) _interimEvents++;
    final nextRaw = replace ? text : '${_userRawByTurn[turnId] ?? ''}$text';
    _userRawByTurn[turnId] = nextRaw;
    final shown = nextRaw.trim();
    final hasWords = shown.isNotEmpty;
    final isLatePastTurn =
        (_openUserLineTurn != null && turnId < _openUserLineTurn!) ||
        (_maxSeenUserTurnId != null && turnId < _maxSeenUserTurnId!) ||
        _lineTurnById.values.any((seen) => seen > turnId);
    _maxSeenUserTurnId = math.max(_maxSeenUserTurnId ?? turnId, turnId);
    final turnHasReply =
        _modelLineIdByTurn.containsKey(turnId) ||
        _completedProviderTurns.contains(turnId);
    final affectsLiveTurnState = !isLatePastTurn && !turnHasReply;
    final missedLocally =
        affectsLiveTurnState &&
        hasWords &&
        _speechDetectedMs == null &&
        !_localSpeech &&
        _eosAtMs == null;

    if (affectsLiveTurnState) {
      if (hasWords) {
        final belongsToCurrent =
            _speechOnsetMs != null || _localSpeech || _utteranceId > 0;
        if (!_localSpeech &&
            (!belongsToCurrent ||
                (_replySinceUserLine && !_speaking && _held.isEmpty))) {
          _beginUtterance(null, known: false);
        }
      }
      if (finished) {
        _providerEosAtMs ??= now;
        if (_localSpeech && _speechDetectedMs == null) {
          _finishLocalUtterance(now);
        }
      }
    }

    final existingId = _userLineIdByTurn[turnId];
    final existingIdx = existingId == null
        ? -1
        : _lines.indexWhere((line) => line.id == existingId);
    if (existingIdx >= 0) {
      if (shown.isEmpty && finished) {
        _removeLineAt(existingIdx);
        _userLineIdByTurn.remove(turnId);
      } else {
        _linesVersion++;
        _lines[existingIdx] = _lines[existingIdx].copyWith(
          text: shown,
          interim: !finished,
        );
        if (existingIdx == _openUserLine) {
          _utteranceText = shown;
          if (hasWords) _waitingForFirstWords = false;
          _caption.seed(shown);
          if (finished) _finalizeUserLine();
        }
      }
    } else if (hasWords) {
      if (!isLatePastTurn &&
          _openUserLine != null &&
          _openUserLineTurn != null &&
          _openUserLineTurn != turnId) {
        _finalizeUserLine();
      }
      var at = _lines.length;
      final modelLineId = _modelLineIdByTurn[turnId];
      if (modelLineId != null) {
        final modelIdx = _lines.indexWhere((line) => line.id == modelLineId);
        if (modelIdx >= 0) at = modelIdx;
      } else {
        for (var i = 0; i < _lines.length; i++) {
          final seenTurn = _lineTurnById[_lines[i].id];
          if (seenTurn != null && seenTurn > turnId) {
            at = i;
            break;
          }
        }
        if (at == _lines.length &&
            !isLatePastTurn &&
            _openModelLine != null &&
            (_replySinceUserLine || _speaking)) {
          at = _openModelLine!;
        }
      }
      final lineId = ++_lineIds;
      _linesVersion++;
      _lines.insert(
        at,
        LiveCallLine(
          fromUser: true,
          text: shown,
          interim: !finished,
          id: lineId,
        ),
      );
      _userLineIdByTurn[turnId] = lineId;
      _lineTurnById[lineId] = turnId;
      if (_openUserLine != null && _openUserLine! >= at) {
        _openUserLine = _openUserLine! + 1;
      }
      if (_openModelLine != null && _openModelLine! >= at) {
        _openModelLine = _openModelLine! + 1;
      }
      if (_lastUserLineIndex != null && _lastUserLineIndex! >= at) {
        _lastUserLineIndex = _lastUserLineIndex! + 1;
      }
      if (affectsLiveTurnState) {
        _utteranceText = shown;
        _waitingForFirstWords = false;
        _closeLineOnNextUtterance = false;
        _replySinceUserLine = false;
        if (!finished) {
          _openUserLine = at;
          _openUserLineTurn = turnId;
          _caption.seed(shown);
        } else {
          _lastUserLineIndex = at;
          _lastUserLineText = shown;
          _lastUserLineUtteranceId = _utteranceId;
          _lastUserLineFinalizedAtMs = now;
        }
      }
    }

    if (hasWords && _safety.isCrisis(shown)) {
      unawaited(_endForCrisis(shown));
    }

    if (affectsLiveTurnState) {
      if (hasWords) {
        _lastTranscriptAtMs = now;
        _captionUpdates++;
        _touchCaptionLinger(now);
        if (missedLocally) {
          _localMisses++;
          _logEventTiming('local_detect_missed', <String, int>{
            'utterance_id': _utteranceId,
            'interim': interim ? 1 : 0,
          });
        }
        if (!_localSpeech &&
            !_speaking &&
            _eosAtMs == null &&
            _speechDetectedMs == null &&
            !finished) {
          _providerHeard();
        }
        if (interim) {
          _firstInterimFieldAtMs ??= now;
        } else {
          _firstFinalTranscriptAtMs ??= now;
        }
        _firstInterimAtMs ??= now;
        if (finished &&
            !_speaking &&
            !_paused &&
            !_blocked &&
            isActive &&
            _speechDetectedMs == null) {
          _thinking = true;
          _submittedAtMs ??= now;
          _armStallTimer();
        }
      }
      _maybeApplyCommand();
      _resolveHeld();
    }
    _notify();
  }

  void _appendModelSpeech(
    String text, {
    bool finished = false,
    int? turnId,
    String? verifiedCitation,
    String? spokenLeadText,
    bool replace = false,
  }) {
    if (text.trim().isNotEmpty) _firstModelTextAtMs ??= _nowMs();
    if (turnId != null &&
        _modelLineIdByTurn.containsKey(turnId) &&
        (_openModelLine == null || _openModelLineTurn != turnId)) {
      final existingIdx = _lines.indexWhere(
        (line) => line.id == _modelLineIdByTurn[turnId],
      );
      if (existingIdx >= 0) {
        final nextRaw = replace
            ? text.trim()
            : '${_modelRawByTurn[turnId] ?? ''}$text';
        _modelRawByTurn[turnId] = nextRaw;
        final shownText = verifiedCitation == null
            ? nextRaw
            : '$verifiedCitation. $nextRaw';
        _linesVersion++;
        _lines[existingIdx] = _lines[existingIdx].copyWith(
          text: shownText,
          interim: !finished,
        );
        if (_syncLineId == _lines[existingIdx].id) {
          if (_syncRevealedChars > shownText.length) {
            _syncRevealedChars = shownText.length;
          }
          _updateSyncReveal();
        }
        _notify();
        if (_safety.isUnsafeSpokenText(nextRaw)) {
          unawaited(_endForUnverifiableSpeech());
        }
        return;
      }
    }
    if (_openModelLine != null &&
        turnId != null &&
        _openModelLineTurn != null &&
        turnId != _openModelLineTurn) {
      // Words of a different reply never join this one's line.
      _finalizeModelLine();
    }
    if (_openModelLine == null) {
      _openModelLineTurn = turnId;
      _spokenTurn = '';
      _linesVersion++;
      final lineId = ++_lineIds;
      _lines.add(
        LiveCallLine(fromUser: false, text: '', interim: true, id: lineId),
      );
      if (turnId != null) {
        _modelLineIdByTurn[turnId] = lineId;
        _lineTurnById[lineId] = turnId;
        _modelRawByTurn[turnId] = '';
      }
      _openModelLine = _lines.length - 1;
      _lastModelLineId = lineId;
      _lastModelLineTurn = turnId;
      final matchesActiveAudio =
          _syncPlaybackTurnId == _playbackTurnId &&
          _syncTurnBytes > 0 &&
          (_syncProviderTurnId == null ||
              turnId == null ||
              _syncProviderTurnId == turnId);
      _syncLineId = lineId;
      _syncRevealedChars = 0;
      _syncLeadText = spokenLeadText;
      _syncLeadDisplayLength = verifiedCitation == null
          ? 0
          : '$verifiedCitation. '.length;
      _syncCheckpoints.clear();
      if (!matchesActiveAudio) {
        _syncPlaybackTurnId = null;
        _syncProviderTurnId = turnId;
        _syncTurnBytes = 0;
        _syncTurnComplete = false;
        _syncDrained = false;
        _syncAudible = false;
        _syncAudibleAtMs = null;
        _syncNativePlayedMs = 0;
        _syncNativeProgressAtMs = null;
        _syncHasNativeProgress = false;
        _stopSyncTimer();
      }
      _visibleLinesVersion++;
    } else if (spokenLeadText != null && _syncLeadText == null) {
      _syncLeadText = spokenLeadText;
      if (verifiedCitation != null && _syncLeadDisplayLength == 0) {
        _syncLeadDisplayLength = '$verifiedCitation. '.length;
      }
    }
    if (replace) {
      _spokenTurn = text.trim();
    } else {
      _spokenTurn += text;
    }
    if (turnId != null) _modelRawByTurn[turnId] = _spokenTurn;
    final shownText = verifiedCitation == null
        ? _spokenTurn
        : '$verifiedCitation. $_spokenTurn';
    if (_syncRevealedChars > shownText.length) {
      _syncRevealedChars = shownText.length;
    }
    _syncCheckpoints.add((chars: shownText.length, audioMs: _syncTurnBytes / 48.0));
    _linesVersion++;
    _lines[_openModelLine!] = _lines[_openModelLine!].copyWith(
      text: shownText,
      interim: true,
    );
    if (finished) _finalizeModelLine();
    if (_audio.reportsAudibleStart &&
        _syncTurnBytes == 0 &&
        !_syncTurnComplete &&
        _syncLineId != null) {
      _armSyncFallbackTimer(_syncLineId!);
    }
    _updateSyncReveal();
    _notify();
    if (_safety.isUnsafeSpokenText(_spokenTurn)) {
      unawaited(_endForUnverifiableSpeech());
    }
  }

  void _finalizeUserLine() {
    final index = _openUserLine;
    _openUserLine = null;
    _openUserLineTurn = null;
    _lateUserLineOpen = false;
    _lateLineTimer?.cancel();
    if (index == null || index >= _lines.length) return;
    final line = _lines[index];
    if (line.text.trim().isEmpty) {
      _removeLineAt(index);
      return;
    }
    _linesVersion++;
    _lines[index] = line.copyWith(interim: false);
    // Keep its identity: a late final correction can still refer to this line.
    _lastUserLineIndex = index;
    _lastUserLineText = line.text.trim();
    _lastUserLineUtteranceId = _utteranceId;
    _lastUserLineFinalizedAtMs = _nowMs();
    _caption.reset();
    _captionFreshUtterance = false;
  }

  void _finalizeModelLine() {
    final index = _openModelLine;
    _openModelLine = null;
    if (index == null || index >= _lines.length) return;
    final line = _lines[index];
    _linesVersion++;
    _lines[index] = line.copyWith(interim: false);
  }

  // ---- Route ---------------------------------------------------------------

  void _onRouteChanged(String route) {
    if (_disposed || _releasing) return;
    if (route == _outputRoute) return;
    _outputRoute = route;
    if (_manual) {
      // The capture device may have changed under the detector: close any
      // open turn, drop the pre-roll and start detection fresh.
      _closeActivity(_nowMs(), reason: 'route');
      _clearPreroll();
      _localSpeech = false;
      _voiceFrames = 0;
      _candidateOnsetMs = null;
      _setMicLevel(0);
    }
    _logEventTiming('route', <String, int>{
      'bluetooth': route == 'bluetooth' ? 1 : 0,
      'speaker': route == 'speaker' ? 1 : 0,
    });
    // A new route gets a fresh chance to play before it is called silent.
    _routeProblem = false;
    if (_speaking && !_audible) _armSilentRouteCheck();
    _notify();
  }

  void _onRouteOptions(LiveCallRouteOptions options) {
    if (_disposed || _releasing) return;
    final available = options.available.toSet().toList(growable: false);
    final changed =
        !listEquals(available, _availableRoutes) ||
        options.preference != _routePreference ||
        options.input != _inputRoute;
    if (!changed) return;
    _availableRoutes = available;
    _routePreference = options.preference;
    _inputRoute = options.input;
    _logEventTiming('route_options', <String, int>{
      'bluetooth_available': available.contains('bluetooth') ? 1 : 0,
      'headset_available': available.contains('headset') ? 1 : 0,
      'explicit_speaker': options.preference == 'speaker' ? 1 : 0,
      'input_bluetooth': options.input == 'bluetooth' ? 1 : 0,
    });
    _notify();
  }

  /// Reply audio is queued; if the device does not start playing it soon, the
  /// route is silent (a Bluetooth headset that never opened its voice link).
  void _armSilentRouteCheck() {
    _silentRouteTimer?.cancel();
    if (!_audio.reportsAudibleStart) return;
    final turn = _playbackTurnId;
    _silentRouteTimer = Timer(const Duration(milliseconds: _silentRouteMs), () {
      _silentRouteTimer = null;
      if (_disposed || !isActive) return;
      if (_speaking && !_audible && turn == _playbackTurnId) {
        _routeProblem = true;
        _logEventTiming('route_silent', <String, int>{
          'bluetooth': _outputRoute == 'bluetooth' ? 1 : 0,
        });
        _notify();
      }
    });
  }

  /// Event timing, audio route and counters only: never audio or transcripts.
  /// If `barge_ins` is greater than `interruptions` at the end of a call, the
  /// device forwarded deliberate speech but the provider did not interrupt,
  /// which is a provider-side path rather than a guard problem.
  void _logEventTiming(String name, Map<String, int> fields) {
    if (!kDebugMode) return;
    final buffer = StringBuffer('live_call: $name');
    fields.forEach((key, value) => buffer.write(' $key=$value'));
    debugPrint(buffer.toString());
  }

  void _logSpeechDetected() {
    final onset = _onsetKnown ? _speechOnsetMs : null;
    if (onset == null) return;
    _logEventTiming('speech', <String, int>{
      'soft': _softFrames >= _softConfirmFrames ? 1 : 0,
      'utterance_id': _utteranceId,
      'at_ms': _speechDetectedMs ?? -1,
      'during_reply': _bargeInOnset ? 1 : 0,
      'resumed': _resumedWhileWaiting ? 1 : 0,
      'detect_ms': _speechDetectedMs == null ? -1 : _speechDetectedMs! - onset,
      'first_frame_ms': _firstFrameSentAtMs == null
          ? -1
          : _firstFrameSentAtMs! - onset,
      'frames_sent': _framesSinceOnset,
    });
  }

  void _logBargeIn({required bool provider}) {
    final onset = _speechOnsetMs;
    final detect = _speechDetectedMs;
    final cutoff = _cutoffAtMs;
    _logEventTiming('barge_in', <String, int>{
      'reason': provider ? 1 : 0,
      'utterance_id': _utteranceId,
      'provider_turn_id': _providerTurnId ?? -1,
      'playback_turn_id': _playbackTurnId,
      'onset_ms': onset ?? -1,
      'detect_ms': onset != null && detect != null ? detect - onset : -1,
      'cutoff_ms': onset != null && cutoff != null ? cutoff - onset : -1,
      'provider_ms': onset != null && _providerInterruptAtMs != null
          ? _providerInterruptAtMs! - onset
          : -1,
      'old_audio_stop_ms': cutoff ?? -1,
      'first_new_audio_ms': onset != null && _firstNewAudioAtMs != null
          ? _firstNewAudioAtMs! - onset
          : -1,
      'first_interim_ms': onset != null && _firstInterimAtMs != null
          ? _firstInterimAtMs! - onset
          : -1,
    });
  }

  void _logInterruption() {
    if (!kDebugMode) return;
    final at = _nowMs();
    final duplex = _duplex;
    debugPrint(
      'live_call: interrupted at_ms=$at '
      'speaking_ms=${at - _speakingSinceMs} route=$_outputRoute '
      'frames_captured=$_framesCaptured '
      'echo_delay_ms=${duplex?.echoDelayMs ?? 0} '
      'frames_admitted=${duplex?.admittedFrames ?? 0} '
      'frames_filtered=${duplex?.filteredFrames ?? 0} '
      'replayed=${duplex?.replayedFrames ?? 0} '
      'barge_ins=${duplex?.bargeIns ?? 0}',
    );
  }

  /// Stop the pilot call and show local crisis guidance immediately.
  Future<void> _endForCrisis(String transcript, {String? relayGuidance}) async {
    if (_blocked) return;
    _blocked = true;
    _crisisGuidance = relayGuidance ?? LiveCallSafety.fallbackGuidance;
    await _audio.clear();
    await end(status: LiveCallStatus.ended, message: _crisisEndCopy);
    if (relayGuidance != null) return;
    final guidance = await _safety.guidanceFor(transcript);
    if (_disposed || guidance == null || guidance.trim().isEmpty) return;
    _crisisGuidance = guidance.trim();
    _notify();
  }

  /// A spoken answer cited Scripture or claimed to be God. Audio cannot be
  /// checked before it plays, so this stops it as soon as the transcript shows
  /// it and ends the call rather than continuing.
  Future<void> _endForUnverifiableSpeech() async {
    if (_blocked) return;
    _blocked = true;
    await _audio.clear();
    await end(status: LiveCallStatus.ended, message: _spokenGuardCopy);
  }

  void _onTransportLost(LiveCallFailure failure) {
    if (_disposed || _releasing) return;
    // No utterance identity survives a new socket: queued words from the old
    // one must not join whatever is said after reconnecting.
    _caption.markDisconnected();
    unawaited(
      end(
        status: LiveCallStatus.disconnected,
        message: _failureCopy(failure, serverOwned: serverOwnedTransport),
      ),
    );
  }

  /// Playback has actually become audible for this turn (never merely queued).
  /// A cue is fired only here, and only while the call is still live.
  void _onAudibleStart(int? turnId) {
    if (_disposed || _releasing || !isActive) return;
    if (turnId != null && turnId != _playbackTurnId) {
      // A finished or cancelled reply reporting late: never the current one.
      _staleAudibleEvents++;
      _logEventTiming('audible_stale', <String, int>{
        'playback_turn_id': turnId,
        'current_playback_turn_id': _playbackTurnId,
      });
      return;
    }
    if (!_speaking) return;
    _haptics.audibleStarted();
    // A reply that follows the previous one without a gap reports its own
    // start too (the old detector missed every reply after the first).
    final newReply = turnId != null && turnId != _audibleTurn;
    if (!_audible || newReply) {
      if (turnId != null) _audibleTurn = turnId;
      _audible = true;
      _audibleReplies++;
      _routeProblem = false;
      _silentRouteTimer?.cancel();
      final now = _nowMs();
      _audibleSinceMs = now;
      _syncAudible = true;
      _syncAudibleAtMs ??= now;
      _ensureSyncTimer();
      _updateSyncReveal();
      _firstAudiblePlaybackAtMs ??= now;
      if (_eosAtMs != null && _firstAudibleReplyAtMs == null) {
        _firstAudibleReplyAtMs = now - _eosAtMs!;
        _logEventTiming('first_audible_reply', <String, int>{
          'utterance_id': _utteranceId,
          'window': _windows.isEmpty ? -1 : _windows.last.index,
          'provider_turn_id': _providerTurnId ?? -1,
          'playback_turn_id': turnId ?? _playbackTurnId,
          'at_ms': now,
          'since_eos_ms': _firstAudibleReplyAtMs!,
          'since_onset_ms': _speechOnsetMs == null ? -1 : now - _speechOnsetMs!,
          'since_first_audio_ms': _firstReplyAudioReceivedAtMs == null
              ? -1
              : now - _firstReplyAudioReceivedAtMs!,
        });
      }
      if (!_turnTimingLogged) _logTurnTiming(outcome: 'audible');
      _notify();
    }
  }

  void _logTurnTiming({required String outcome}) {
    if (outcome != 'stalled') _turnTimingLogged = true;
    final timing = debugTiming;
    if (outcome == 'stalled') {
      _callStalls++;
    } else {
      _turnSamples.add(
        _TurnSample(
          turn: _utteranceId,
          outcome: outcome,
          timing: Map<String, int>.of(timing),
        ),
      );
      if (_turnSamples.length > 200) _turnSamples.removeAt(0);
    }
    if (!kDebugMode) return;
    debugPrint(
      'live_call: turn_timing outcome=$outcome '
      'mode=${_manual ? 'manual' : 'auto'} turn=$_utteranceId '
      'kind=${_turnKind.name} route=$_outputRoute '
      'utterance_id=${timing['utterance_id']} '
      'window=${_windows.isEmpty ? -1 : _windows.last.index} '
      'provider_turn_id=${timing['provider_turn_id']} '
      'playback_turn_id=${timing['playback_turn_id']} '
      'detect_ms=${timing['local_detection_ms']} '
      'first_hearing_shown_ms=${timing['first_hearing_shown_ms']} '
      'first_frame_ms=${timing['first_frame_sent_ms']} '
      'first_interim_ms=${timing['first_interim_text_ms']} '
      'eos_ms=${timing['local_eos_ms']} '
      'first_audio_ms=${timing['first_reply_audio_received_ms']} '
      'first_audible_ms=${timing['first_audible_playback_ms']} '
      'gap_first_frame_to_interim_ms=${timing['gap_first_frame_to_interim_ms']} '
      'gap_eos_to_first_reply_audio_ms=${timing['gap_eos_to_first_reply_audio_ms']} '
      'gap_first_reply_audio_to_audible_ms=${timing['gap_first_reply_audio_to_audible_ms']} '
      'gap_eos_to_audible_ms=${timing['gap_eos_to_audible_ms']} '
      'first_interim_shown_ms=${timing['first_interim_shown_ms']} '
      'client_hold_ms=${timing['client_hold_ms']} '
      'provider_interrupt_ms=${timing['provider_interrupt_ms']} '
      'stale_audio_ms=${timing['stale_audio_ms']} '
      'last_stale_audio_ms=${timing['last_stale_audio_ms']} '
      'cancelled_turn_complete_ms=${timing['cancelled_turn_complete_ms']} '
      'manual=${timing['manual_activity']} '
      'activity_start_ms=${timing['activity_start_ms']} '
      'activity_end_ms=${timing['activity_end_ms']} '
      'activity_end_write_ms=${timing['activity_end_write_ms']} '
      'window_end_write_ms=${timing['window_end_write_ms']} '
      'gap_eos_to_activity_end_write_ms=${timing['gap_eos_to_activity_end_write_ms']} '
      'gap_activity_end_write_to_first_interim_ms=${timing['gap_activity_end_write_to_first_interim_ms']} '
      'interrupt_ack_ms=${timing['interrupt_ack_ms']} '
      'gap_activity_end_to_first_reply_audio_ms=${timing['gap_activity_end_to_first_reply_audio_ms']} '
      'gap_activity_end_write_to_first_reply_audio_ms=${timing['gap_activity_end_write_to_first_reply_audio_ms']} '
      'reopened_windows=${timing['reopened_windows']} '
      'dropped_chunks=${timing['dropped_chunks']} '
      'last_frame_sent_ms=${timing['last_frame_sent_ms']} '
      'bytes_sent=${timing['bytes_sent']} '
      'gap_last_frame_to_eos_ms=${timing['gap_last_frame_to_eos_ms']} '
      'mic_gap_max_ms=${timing['mic_gap_max_ms']} '
      'first_final_transcript_ms=${timing['first_final_transcript_ms']} '
      'first_interim_field_ms=${timing['first_interim_field_ms']} '
      'transcript_after_eos_ms=${timing['transcript_after_eos_ms']} '
      'gap_interim_received_to_shown_ms=${timing['gap_interim_received_to_shown_ms']} '
      'gap_cutoff_to_provider_interrupt_ms=${timing['gap_cutoff_to_provider_interrupt_ms']} '
      'gap_provider_interrupt_to_first_reply_audio_ms=${timing['gap_provider_interrupt_to_first_reply_audio_ms']} '
      'first_model_text_ms=${timing['first_model_text_ms']} '
      'gap_model_text_to_shown_ms=${timing['gap_model_text_to_shown_ms']} '
      'gap_eos_to_first_model_text_ms=${timing['gap_eos_to_first_model_text_ms']} '
      'assist=${interruptAssist.name} '
      'assist_cancel_ms=${timing['assist_cancel_ms']} '
      'gap_assist_cancel_to_provider_interrupt_ms=${timing['gap_assist_cancel_to_provider_interrupt_ms']} '
      'assist_stream_end_ms=${timing['assist_stream_end_ms']}',
    );
  }

  /// The device refused to play audio. A silent call is worse than an honest
  /// end, so stop it.
  void _onAudioFailure() {
    if (_disposed || _releasing) return;
    unawaited(end(status: LiveCallStatus.failed, message: _audioCopy));
  }

  Future<void> _fail(String message, int generation) async {
    if (generation != _generation || _disposed) return;
    await end(status: LiveCallStatus.failed, message: message);
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  void _notifySoon() {
    if (_disposed) return;
    scheduleMicrotask(_notify);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _audio.onFailure = null;
    _audio.onAudibleStart = null;
    _audio.onPlaybackProgress = null;
    _audio.onPlaybackDrained = null;
    _stopSyncTimer();
    _captionLingerTimer?.cancel();
    _lateLineTimer?.cancel();
    _haptics.dispose();
    micLevel.dispose();
    _generation++;
    // Release the devices first, then the platform recorder, so the next call
    // starts from a clean instance.
    unawaited(_release().whenComplete(_microphone.dispose));
    super.dispose();
  }
}

const _permissionCopy =
    'Microphone access is off. Allow the microphone in '
    'Android settings, then start the call again.';
const _audioCopy =
    'The microphone or speaker could not start. Check the '
    'microphone permission and try again.';
const _interruptedCopy = 'You interrupted the companion. It is listening.';
const _pausedCopy = 'Paused. Say “continue”, or ask something new.';
const _resumingCopy = 'Continuing where you left off…';
const _typedFailedCopy = 'Your message could not be sent. Try again.';
const _timeLimitCopy =
    'The call reached its time limit and ended. Start a new call to continue.';
const _crisisEndCopy =
    'The call ended. Your life matters — please read the guidance below.';
const _spokenGuardCopy =
    'The call ended because a spoken answer could not be '
    'verified. Use text chat for verified Scripture.';

String _failureCopy(LiveCallFailure failure, {bool serverOwned = false}) =>
    serverOwned
    ? switch (failure) {
        LiveCallFailure.quota =>
          'A Live Talk limit was reached. Try again later or use text chat.',
        LiveCallFailure.configuration => 'The private voice session could not be authorized. Check your sign-in and pilot access, then try again.',
        LiveCallFailure.network => 'The private voice connection failed. Check your connection and try again.',
        LiveCallFailure.closed =>
          'The voice session ended. Start a new call to continue.',
        LiveCallFailure.serviceNotEnabled || LiveCallFailure.unknown =>
          'The private voice session could not start. Try again.',
      }
    : switch (failure) {
        LiveCallFailure.serviceNotEnabled =>
          'Firebase AI Logic is not enabled for this project yet. The lead must '
              'finish the AI Logic setup before Live Call can connect '
              '(docs/10_LIVE_CALL_PROTOTYPE.md).',
        LiveCallFailure.quota =>
          'The Live quota for this project is used up. Try again later, or use '
              'text chat.',
        LiveCallFailure.configuration =>
          'The call could not be authorized. Firebase AI Logic and App Check must '
              'be set up for this project and you must be online. See '
              'docs/10_LIVE_CALL_PROTOTYPE.md.',
        LiveCallFailure.network => 'The call lost its connection. Start a new call when you are back online.',
        LiveCallFailure.closed =>
          'The call ended. Start a new call to continue.',
        LiveCallFailure.unknown =>
          'The call could not start. Try again, or use text chat.',
      };

/// One call per app session: this provider is created inside the signed-in
/// scope, so signing out disposes it and releases the microphone and session.
final liveCallControllerProvider = ChangeNotifierProvider<LiveCallController>(
  (ref) {
    final api = ref.watch(workerApiProvider);
    final model = ref.watch(liveCallModelProvider);
    final voice = ref.watch(liveCallVoiceProvider);
    final transportMode = ref.watch(liveCallTransportModeProvider);
    final manualActivity = ref.watch(liveCallManualActivityProvider);
    final interruptAssist = ref.watch(liveCallInterruptAssistProvider);
    final hapticsPreference = ref.watch(liveCallHapticsPreferenceProvider);
    final hapticsSettings = ref.watch(liveCallHapticsSettingsProvider);
    final serverOwned = transportMode != 'firebase';
    final audio = PlatformLiveCallAudioSink();
    late final LiveCallController controller;
    controller = LiveCallController(
      serverOwnedTransport: serverOwned,
      interruptAssist: interruptAssist,
      haptics: LiveCallHapticsDriver(
        preference: hapticsPreference,
        playedMs: () async {
          try {
            return (await audio.health())?.playedMs;
          } catch (_) {
            return null;
          }
        },
      ),
      // The voice is read when each call starts, so a change in Settings
      // applies to the next call and never rebuilds a live one.
      transportFactory: () {
        final settings = ref.read(liveCallVoiceSettingsProvider);
        final chosen = settings.chosen;
        controller._captureId = null;
        final resumeId = ref.read(liveCallResumeIdProvider);
        ref.read(liveCallResumeIdProvider.notifier).state = null;
        final typedMode = ref.read(liveCallTypedModeProvider);
        final effectiveMode =
            typedMode && transportMode == 'server' ? 'session' : transportMode;
        return createLiveCallTransport(
          mode: effectiveMode,
          model: model,
          // The direct Firebase prototype applies the choice itself.
          voiceName: transportMode == 'firebase' ? chosen : voice,
          api: api,
          requestManualActivity: manualActivity,
          useReviewedReplies:
              kDebugMode &&
              !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android &&
              const bool.fromEnvironment('LIVE_CALL_REVIEWED_REPLIES'),
          language: ref.read(replyLanguageProvider),
          requestedVoice: chosen,
          // Read once per session: a fresh call has no id, so it can never
          // inherit the previous call's recap.
          resumeId: resumeId,
          capture: ref.read(voiceContinuitySettingsProvider).enabled,
          onCapture: (id) => controller._captureId = id,
          onVoiceApplied: (applied) =>
              unawaited(settings.recordApplied(applied)),
        );
      },
      microphone: RecordLiveCallMicrophone(),
      audio: audio,
      // The platform gate and App Check run on every start, so a transient
      // setup failure can be retried from the call screen.
      prepare: () async {
        final platform = LiveCallSetup.platformProblem;
        if (platform != null) return platform;
        if (transportMode == 'firebase') {
          await LiveCallSetup.activate();
          return LiveCallSetup.problem;
        }
        return null;
      },
    );
    controller.onHapticsChanged = hapticsSettings.syncFromCall;
    return controller;
  },
  dependencies: [
    voiceContinuitySettingsProvider,
    liveCallResumeIdProvider,
    liveCallTypedModeProvider,
    workerApiProvider,
    liveCallModelProvider,
    liveCallVoiceProvider,
    liveCallTransportModeProvider,
    liveCallManualActivityProvider,
    liveCallInterruptAssistProvider,
    liveCallVoiceSettingsProvider,
    liveCallHapticsPreferenceProvider,
    liveCallHapticsSettingsProvider,
    replyLanguageProvider,
  ],
);

/// One explicit speech window sent in manual activity mode. Content-free.
class _ActivityWindow {
  _ActivityWindow({
    required this.index,
    required this.utteranceId,
    required this.startAtMs,
    required this.targetTurn,
  });

  final int index;
  final int utteranceId;
  final int startAtMs;

  /// The provider turn this start could cancel; null when nothing was in
  /// flight (no acknowledgement is expected).
  final int? targetTurn;
  int? startWriteAtMs;
  int? endAtMs;
  int? endWriteAtMs;
  int? ackAtMs;
}

/// One finished request's timings, for the per-call summary. Content-free.
class _TurnSample {
  _TurnSample({
    required this.turn,
    required this.outcome,
    required this.timing,
  });

  final int turn;
  final String outcome;
  final Map<String, int> timing;
}
