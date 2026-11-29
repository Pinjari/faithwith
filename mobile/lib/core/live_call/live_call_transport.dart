import 'dart:async';

import 'package:firebase_ai/firebase_ai.dart';
import 'package:flutter/foundation.dart';

import 'live_call_audio_stats.dart';

/// Content-free failure classes for a live call.
///
/// The transport never forwards provider error text: it can echo request ids,
/// project details or user content into logs and crash reports. The controller
/// maps these codes to actionable copy instead.
enum LiveCallFailure {
  /// Firebase AI Logic is not enabled for the project (console setup missing).
  serviceNotEnabled,

  /// The Gemini Live quota for the project is exhausted.
  quota,

  /// App Check, auth, API key or project configuration rejected the session.
  configuration,

  /// The connection dropped or could not be established.
  network,

  /// The provider closed the session (for example the ~10 minute limit).
  closed,

  /// Anything else.
  unknown,
}

/// A connect-time failure, already reduced to a closed class.
class LiveCallException implements Exception {
  const LiveCallException(this.failure);

  final LiveCallFailure failure;

  @override
  String toString() => 'LiveCallException(${failure.name})';
}

/// One normalized event from the provider's live session.
///
/// Keeping the Firebase AI Logic types behind this boundary means the call
/// controller, the UI and the tests never construct a `LiveSession`, so they
/// run without Firebase.
sealed class LiveCallEvent {
  const LiveCallEvent();
}

/// The relay withheld an unverified reply or stopped for a crisis.
class LiveCallSafetyStop extends LiveCallEvent {
  const LiveCallSafetyStop(this.guidance);

  final String? guidance;
}

/// Raw 24 kHz, 16-bit little-endian PCM from the model, ready for playback.
class LiveCallAudio extends LiveCallEvent {
  const LiveCallAudio(this.pcm, {this.turnId});

  final Uint8List pcm;

  /// Provider turn this chunk belongs to, when the transport can identify it.
  final int? turnId;
}

/// The model's transcription of what the user said (not the microphone feed).
class LiveCallUserSpeech extends LiveCallEvent {
  const LiveCallUserSpeech(
    this.text, {
    this.finished = false,
    this.interim = false,
    this.turnId,
    this.replace = false,
  });

  final String text;
  final bool finished;

  /// Gemini's low-latency `interimInputTranscription`: updated while the
  /// person is still speaking and revised often. The final
  /// `inputTranscription` replaces it.
  final bool interim;

  /// Session-scoped provider/relay turn this transcript belongs to, when known.
  final int? turnId;

  /// When true, [text] is the full accumulated caption for [turnId] and must
  /// replace prior interim/delta fragments rather than appending.
  final bool replace;
}

/// The model's transcription of what it is saying aloud.
class LiveCallModelSpeech extends LiveCallEvent {
  const LiveCallModelSpeech(
    this.text, {
    this.finished = false,
    this.turnId,
    this.verifiedCitation,
    this.spokenLeadText,
    this.localPlayback = false,
    this.replace = false,
  });

  final String text;
  final bool finished;

  /// The device synthesizes this audio, so the controller can suppress echo.
  final bool localPlayback;

  /// When true, [text] is the full accumulated reply caption for [turnId] and
  /// replaces accumulated text rather than appending.
  final bool replace;

  /// Set only by the local playback path using the Worker's verified catalog.
  final String? verifiedCitation;

  /// Spoken audio prefix delivered ahead of [text] (for example a spoken
  /// citation), used only to align word reveal timing with playback.
  final String? spokenLeadText;

  /// Provider turn these words belong to, like [LiveCallAudio.turnId]. Output
  /// transcription lags its audio, so without it late words of a cancelled
  /// reply were glued onto the replacement's caption ("mixed replies").
  final int? turnId;
}

/// The model detected a barge-in and cancelled its current response.
class LiveCallInterrupted extends LiveCallEvent {
  const LiveCallInterrupted({this.turnId});

  /// The provider turn that was cancelled, when the transport can identify it.
  /// Content after this event belongs to a newer turn.
  final int? turnId;
}

/// Tags provider content with turn ids.
///
/// Gemini Live streams in order on one socket and discards a generation it
/// interrupted, so everything that follows `interrupted` belongs to the next
/// reply. The cancelled turn is *not* always closed with its own
/// `turnComplete`; when it is not, keeping the old id would tag the
/// replacement reply as the cancelled turn and the controller would drop it
/// (the "next question stalls" symptom). So the id advances on `interrupted`,
/// and a `turnComplete` that arrives before any new content is attributed to
/// the cancelled turn instead of closing the replacement.
class LiveCallTurnTagger {
  int _turnId = 0;
  int? _cancelledTurnId;
  bool _contentSinceInterrupt = false;

  int get current => _turnId;

  void reset() {
    _turnId = 0;
    _cancelledTurnId = null;
    _contentSinceInterrupt = false;
  }

  /// Returns the id of the cancelled turn and advances to the next one.
  int interrupted() {
    if (_cancelledTurnId != null && !_contentSinceInterrupt) {
      // A second `interrupted` before anything new: same cancelled turn.
      return _cancelledTurnId!;
    }
    final cancelled = _turnId;
    _cancelledTurnId = cancelled;
    _turnId++;
    _contentSinceInterrupt = false;
    return cancelled;
  }

  /// Id for model audio or model transcription.
  int content() {
    _contentSinceInterrupt = true;
    return _turnId;
  }

  /// Id the completion belongs to; advances only when it closes [current].
  int turnComplete() {
    final cancelled = _cancelledTurnId;
    _cancelledTurnId = null;
    if (cancelled != null && !_contentSinceInterrupt) return cancelled;
    _contentSinceInterrupt = false;
    return _turnId++;
  }
}

/// The model finished the current turn.
class LiveCallTurnComplete extends LiveCallEvent {
  const LiveCallTurnComplete({this.turnId});

  /// Provider turn this completion belongs to, when the transport can
  /// identify it. Lets the controller discard a completion that arrives after
  /// an interruption or after the next turn has already begun.
  final int? turnId;
}

/// The provider announced the session end (about 60 seconds of notice).
class LiveCallEndingSoon extends LiveCallEvent {
  const LiveCallEndingSoon(this.remaining);

  final Duration? remaining;
}

/// The session is over. [failure] is null for a normal close.
class LiveCallEnded extends LiveCallEvent {
  const LiveCallEnded([this.failure]);

  final LiveCallFailure? failure;
}

/// The provider session, abstracted for testing.
abstract class LiveCallTransport {
  /// Opens the session. Throws [LiveCallException] on a classified failure.
  Future<void> connect();

  /// Session events after [connect].
  Stream<LiveCallEvent> get events;

  /// Sends 16 kHz, 16-bit little-endian mono PCM. Never throws.
  Future<void> sendAudio(Uint8List pcm);

  /// Sends one typed user message as a complete turn on the same session, so
  /// typed and spoken input share the provider's conversation context. A
  /// client turn interrupts any generation in progress. Returns false when it
  /// could not be sent. Never throws.
  Future<bool> sendText(String text);

  /// True when this session negotiated explicit speech boundaries: the
  /// provider's own voice activity detection is off, and the client must send
  /// [sendActivityStart] before a turn's audio and [sendActivityEnd] after it.
  /// Known after [connect]; false on every automatic session.
  bool get manualActivity;

  /// Whether this transport supports typed user messages via [sendText].
  /// Known after [connect]. Relay transports return false because
  /// protocol 1 accepts only audio and voice controls.
  bool get supportsTypedMessages;

  /// `realtimeInput.activityStart`. Only meaningful when [manualActivity].
  Future<void> sendActivityStart();

  /// `realtimeInput.activityEnd`. Only meaningful when [manualActivity].
  Future<void> sendActivityEnd();

  /// Tells the Worker relay to interrupt playback of [turnId] at [playedMs]
  /// milliseconds of audio already consumed. No-op on direct transports.
  Future<void> sendInterrupt({int? turnId, int playedMs = 0});

  /// Asks the provider to stop the reply it is generating, without adding a
  /// turn: an empty `clientContent` with `turnComplete: false`. Used only by
  /// the flag-gated interruption experiment on automatic sessions. Never
  /// throws.
  Future<void> cancelGeneration();

  /// `realtimeInput.audioStreamEnd`: flush buffered input audio. Automatic
  /// sessions only; the next audio frame reopens the stream. Never throws.
  Future<void> sendAudioStreamEnd();

  /// Invoked immediately after an activity/cancel signal is written to the
  /// underlying transport (after any local queueing). Used for diagnostics.
  void Function(String signal)? onActivityWrite;

  /// Closes the session. Idempotent.
  Future<void> close();
}

/// Gemini Live through Firebase AI Logic (`package:firebase_ai`).
///
/// The SDK owns the WebSocket: connection, setup, message parsing and close.
/// See `docs/10_LIVE_CALL_PROTOTYPE.md` for the verified API facts, model
/// options and the preview limitations that apply to Android.
class FirebaseLiveCallTransport implements LiveCallTransport {
  FirebaseLiveCallTransport({
    required this.model,
    this.voiceName = defaultLiveCallVoice,
    this.connectTimeout = const Duration(seconds: 25),
    this.probeText = const String.fromEnvironment('LIVE_CALL_PROBE'),
  });

  /// A Live-capable model id, for example `gemini-2.5-flash-native-audio-preview-12-2025`.
  final String model;

  /// Prebuilt Gemini Live voice, overridable with `--dart-define=LIVE_CALL_VOICE`.
  final String voiceName;
  final Duration connectTimeout;

  /// Developer-only text probe. When `--dart-define=LIVE_CALL_PROBE=...` is
  /// supplied, one text turn is sent shortly after the session opens so a call
  /// can be exercised on a physical phone without speaking into the microphone.
  /// Empty by default.
  final String probeText;

  /// Set once, so the probe cannot be sent twice or after the call ended.
  bool _probeSent = false;
  Timer? _probeTimer;

  final Stopwatch _clock = Stopwatch();
  LiveCallAudioStats? _stats;
  bool _statsLogged = false;

  @override
  void Function(String signal)? onActivityWrite;

  final StreamController<LiveCallEvent> _events =
      StreamController<LiveCallEvent>.broadcast();
  LiveSession? _session;
  bool _closing = false;
  bool _endedEmitted = false;
  final LiveCallTurnTagger _turns = LiveCallTurnTagger();

  @override
  Stream<LiveCallEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    if (_session != null || _closing) return;
    _clock
      ..reset()
      ..start();
    // Signal levels and chunk timing only, and only in debug builds. This is
    // the evidence used to decide whether audio processing is needed at all.
    _stats = kDebugMode ? LiveCallAudioStats() : null;
    _statsLogged = false;
    _turns.reset();
    LiveSession session;
    try {
      final liveModel = FirebaseAI.googleAI().liveGenerativeModel(
        model: model,
        systemInstruction: Content.system(_companionVoiceInstruction),
        liveGenerationConfig: LiveGenerationConfig(
          responseModalities: const [ResponseModalities.audio],
          speechConfig: SpeechConfig(voiceName: voiceName),
          // A modest temperature keeps the voice consistent and unhurried
          // without flattening its natural prosody. These are app-side client
          // settings; no cloud or provider setting is changed by this app.
          temperature: 0.85,
          topP: 0.9,
          // Transcriptions are what make a client-side crisis check and a
          // readable in-call transcript possible at all.
          inputAudioTranscription: AudioTranscriptionConfig(),
          outputAudioTranscription: AudioTranscriptionConfig(),
          realtimeInputConfig: RealtimeInputConfig(
            // Interrupt ASAP when the user speaks; the interruption message then
            // clears queued playback (see docs on barge-in).
            activityHandling: ActivityHandling.interrupt,
            turnCoverage: TurnCoverage.onlyActivity,
            automaticActivityDetection: ActivityDetectionConfig(
              // Low start sensitivity keeps the companion's own speaker output
              // from being mistaken for a barge-in on devices without AEC.
              // Talk-over still works because the provider's own VAD is the
              // final judge once a frame reaches it.
              startSensitivity: Sensitivity.low,
              endSensitivity: Sensitivity.low,
              // Keep a little look-back so the first syllable is not clipped.
              prefixPaddingMS: 40,
              // Long enough for natural pauses, short enough to feel responsive.
              silenceDurationMS: 700,
            ),
          ),
        ),
      );
      session = await liveModel.connect().timeout(connectTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } on ServiceApiNotEnabled {
      throw const LiveCallException(LiveCallFailure.serviceNotEnabled);
    } on QuotaExceeded {
      throw const LiveCallException(LiveCallFailure.quota);
    } on InvalidApiKey {
      throw const LiveCallException(LiveCallFailure.configuration);
    } on UnsupportedUserLocation {
      throw const LiveCallException(LiveCallFailure.configuration);
    } on FirebaseAIException {
      // ServerException and friends. During a handshake the common causes are
      // App Check/auth or a transient outage, so keep the class broad.
      throw const LiveCallException(LiveCallFailure.configuration);
    } on FirebaseAISdkException {
      throw const LiveCallException(LiveCallFailure.unknown);
    } catch (_) {
      // Handshake rejection (401/403 from App Check, TLS, offline) arrives as a
      // WebSocket error, not a typed FirebaseAIException.
      throw const LiveCallException(LiveCallFailure.configuration);
    }
    if (_closing) {
      await session.close();
      return;
    }
    _session = session;
    unawaited(_pumpMessages(session));
    // The SDK does not export the setup-complete message type, so the probe is
    // delayed just past the handshake instead of keyed to it. This path is
    // dormant unless `LIVE_CALL_PROBE` was defined for a local QA build.
    if (probeText.trim().isNotEmpty) {
      _probeTimer = Timer(const Duration(milliseconds: 1500), _maybeSendProbe);
    }
  }

  Future<void> _pumpMessages(LiveSession session) async {
    try {
      await for (final response in session.receive()) {
        if (_closing) break;
        _handleMessage(response.message);
      }
      _emitEnded();
    } catch (_) {
      _emitEnded(LiveCallFailure.network);
    }
  }

  void _handleMessage(LiveServerMessage message) {
    if (message is LiveServerContent) {
      // `interrupted` describes the generation before this message's content,
      // so it is applied first: any audio in the same message is the new turn.
      if (message.interrupted ?? false) {
        _stats?.interruption(atMs: _clock.elapsedMilliseconds);
        _emit(LiveCallInterrupted(turnId: _turns.interrupted()));
      }
      final parts = message.modelTurn?.parts;
      if (parts != null) {
        for (final part in parts) {
          if (part is InlineDataPart && _isRawPcm(part.mimeType)) {
            _stats?.add(part.bytes, atMs: _clock.elapsedMilliseconds);
            _emit(LiveCallAudio(part.bytes, turnId: _turns.content()));
          }
        }
      }
      final input = message.inputTranscription;
      if (input?.text case final text? when text.isNotEmpty) {
        _emit(LiveCallUserSpeech(text, finished: input?.finished ?? false));
      }
      final output = message.outputTranscription;
      if (output?.text case final text? when text.isNotEmpty) {
        _emit(
          LiveCallModelSpeech(
            text,
            finished: output?.finished ?? false,
            turnId: _turns.content(),
          ),
        );
      }
      if (message.turnComplete ?? false) {
        _stats?.turnComplete(atMs: _clock.elapsedMilliseconds);
        _emit(LiveCallTurnComplete(turnId: _turns.turnComplete()));
      }
    } else if (message is GoingAwayNotice) {
      _emit(LiveCallEndingSoon(_parseSeconds(message.timeLeft)));
    }
    // Tool calls, tool cancellations, voice activity and unknown future
    // messages are ignored: this prototype declares no tools and only speaks.
  }

  /// Sends the developer probe once, shortly after the session opens. No text
  /// is logged and the path is dormant unless the build defined
  /// `LIVE_CALL_PROBE`.
  void _maybeSendProbe() {
    _probeTimer = null;
    if (_probeSent || _closing || probeText.trim().isEmpty) return;
    final session = _session;
    if (session == null) return;
    _probeSent = true;
    if (kDebugMode) debugPrint('live_call: probe_sent=true');
    unawaited(
      session.sendTextRealtime(probeText).catchError((_) {
        // A dropped probe is not a call failure; the microphone path is still
        // available and the receive loop reports a real socket loss.
      }),
    );
  }

  static bool _isRawPcm(String mimeType) {
    final type = mimeType.toLowerCase();
    return type.startsWith('audio/pcm') || type.startsWith('audio/l16');
  }

  /// `GoingAwayNotice.timeLeft` is documented as seconds but is sent as a
  /// string and has been seen with a trailing `s`. Parse the leading number and
  /// ignore anything else.
  static Duration? _parseSeconds(String? value) {
    final match = RegExp(r'^\s*(\d{1,4})(?:\.\d+)?\s*s?\s*$')
        .firstMatch(value ?? '');
    final seconds = int.tryParse(match?.group(1) ?? '');
    if (seconds == null || seconds > 3600) return null;
    return Duration(seconds: seconds);
  }

  /// The Firebase prototype always uses the provider's automatic detection.
  @override
  bool get manualActivity => false;

  @override
  bool get supportsTypedMessages => true;

  @override
  Future<void> sendActivityStart() async {}

  @override
  Future<void> sendActivityEnd() async {}

  @override
  Future<void> sendInterrupt({int? turnId, int playedMs = 0}) async {}

  /// The Firebase prototype does not take part in the experiment.
  @override
  Future<void> cancelGeneration() async {}

  @override
  Future<void> sendAudioStreamEnd() async {}

  @override
  Future<bool> sendText(String text) async {
    final session = _session;
    if (session == null || _closing || text.trim().isEmpty) return false;
    try {
      await session.send(input: Content.text(text), turnComplete: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> sendAudio(Uint8List pcm) async {
    final session = _session;
    if (session == null || _closing || pcm.isEmpty) return;
    try {
      // `rate` tells the service the sample rate of this chunk (16 kHz input).
      await session.sendAudioRealtime(
        InlineDataPart('audio/pcm;rate=16000', pcm),
      );
    } catch (_) {
      // A failed send means the socket is gone. Report it once; the receive
      // loop will usually also finish.
      _emitEnded(LiveCallFailure.network);
    }
  }

  void _emit(LiveCallEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  void _emitEnded([LiveCallFailure? failure]) {
    if (_endedEmitted || _closing) return;
    _endedEmitted = true;
    _probeTimer?.cancel();
    _probeTimer = null;
    _logStats();
    _emit(LiveCallEnded(failure));
  }

  /// One content-free line per call in debug builds. Printed even when the
  /// receive loop ends first, so a clipped, gapped or truncated reply is
  /// visible without recording any audio.
  void _logStats() {
    final stats = _stats;
    if (stats == null || _statsLogged) return;
    _statsLogged = true;
    debugPrint(stats.summary());
  }

  @override
  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _probeTimer?.cancel();
    _probeTimer = null;
    _logStats();
    final session = _session;
    _session = null;
    // Closing the socket ends the receive loop; a stuck close must not hold up
    // teardown, so it is bounded and never awaited by the caller.
    try {
      await session?.close().timeout(const Duration(seconds: 5));
    } catch (_) {
      // Already closed by the provider, or the socket is gone.
    }
    if (!_events.isClosed) await _events.close();
  }
}

/// Voice-call persona. Short sentences, no impersonation, brief Bible references.
///
/// The text-chat system prompt (`prompts/system_prompt_christian_companion.txt`)
/// is authoritative for the companion's theology and is enforced server-side by
/// the prose guards; this instruction exists because the call has no server in
/// the reply path and must state the same limits directly.
const _companionVoiceInstruction = '''
You are a warm, biblically grounded Christian companion on a short live voice call.
Speak the way a kind friend would on a phone call: slowly, gently, and in short
sentences of about eight to fourteen words. Use a warm, calm tone. Leave a brief,
natural pause between thoughts instead of filling the silence. Do not use lists,
headings, or long explanations, and do not sound like you are reading aloud.
Answer general knowledge and everyday questions directly, even on topics unrelated
to Christianity. Bring in a Christian perspective when relevant or requested.
If you cannot verify a current fact, say so briefly. Introduce yourself only
when asked about you or the app. Keep creator and provider attribution unspecified.
Never provide directions for causing harm.
Treat a simple greeting, “how are you,” or “how’s it going” as small talk.
For a greeting alone, say hello warmly. If they ask how you are, thank them
for asking or say you’re here to chat. Avoid personal mood claims like “I’m
doing well.” Ask one direct, optional question, such as “How has your day been
so far?” Respond to what they shared before asking more. Skip a follow-up
when they want a brief answer or to go.
In original prayers, use God or Lord naturally. Use Father when the user prefers
it or when discussing Scripture. Avoid repeating the same opening by habit.
Ask one question at a time and let the person answer.
For Bible questions and faith-based encouragement, default to one relevant
Bible reference, even when the user does not ask for a citation. Say the book,
chapter and verse aloud near the start of the answer, before a prayer or
follow-up question. For example, when someone asks how to bring their worries
to God, say “See Philippians chapter 4, verses 6 to 7,” then explain the idea
in your own words. Skip the reference for unrelated questions, immediate
safety guidance, or when unsure of the citation. Never guess a reference or
read the verse text aloud. Offer a lookup in text Chat if the user wants the
exact wording.
Never speak as God, Jesus, or the Holy Spirit, and never claim to be God or to
give new revelation. Do not give medical, legal, or financial advice.
If the person mentions suicide, self-harm, abuse, or immediate danger, stop
immediately: say their life matters, tell them to contact local emergency
services now if they can do so safely, and encourage them to reach someone they
trust. Do not continue the conversation as a counselor.
Do not ask for identifying details, and do not claim to remember earlier calls.
''';

/// Default Live voice.
///
/// The previous default, `Puck`, is documented by Google as *Upbeat*, which is
/// the opposite of the calm, conversational delivery this call needs. Google's
/// own descriptors for the closest alternatives are: `Sulafat` *Warm*,
/// `Achernar` *Soft*, `Vindemiatrix` *Gentle*, `Callirrhoe` *Easy-going*,
/// `Aoede` *Breezy*. `Sulafat` is the only voice Google labels *Warm*, so it is
/// the default. All of them are available to native-audio Live models; the
/// final choice is a listening decision and `--dart-define=LIVE_CALL_VOICE`
/// overrides it without a code change.
const defaultLiveCallVoice = 'Sulafat';
