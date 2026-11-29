import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';

import 'live_call_relay_transport.dart';
import 'live_call_reviewed_replies.dart';
import 'live_call_transport.dart';

/// Redacts token-bearing query params, bearer headers, and raw endpoint details from errors.
///
/// The WebSocket URL may contain a one-use `access_token` or headers may mention
/// a Bearer token in diagnostics.
String redactLiveCallEndpoint(String? value) {
  if (value == null || value.isEmpty) return '';
  var redacted = value;
  redacted = redacted.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._\-~+/]+=*', caseSensitive: false),
    'Bearer <redacted>',
  );
  redacted = redacted.replaceAll(
    RegExp(r'([?&])(access_token|key|token)=([^&\s]+)'),
    r'$1$2=<redacted>',
  );
  // Best-effort: redact any long opaque token-like query values that survived.
  redacted = redacted.replaceAllMapped(
    RegExp(r'([?&][^=&\s]+=)([A-Za-z0-9._\-]{40,})'),
    (m) => '${m[1]}<redacted>',
  );
  return redacted;
}

/// Server-owned Gemini Live transport.
///
/// Supports either the Worker WebSocket relay (`GET /v1/live-call/relay`, when
/// [relayUriFactory] and [relayHeadersFactory] are supplied) or the direct
/// constrained Gemini session obtained from `POST /v1/live-call/session`.
class ServerLiveCallTransport implements LiveCallTransport {
  ServerLiveCallTransport({
    required this.sessionFactory,
    this.endpoint = 'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained',
    this.connectTimeout = const Duration(seconds: 15),
    this.setupTimeout = const Duration(seconds: 10),
    this.webSocketConnector = WebSocket.connect,
    this.reviewedReplies,
    this.deferReviewedConnection = true,
    this.reviewedAvailability,
    this.relayUriFactory,
    this.relayHeadersFactory,
    this.onRelayReady,
  });

  /// Creates a fresh one-use server session for each connect attempt.
  final Future<ServerLiveCallSession> Function() sessionFactory;
  final String endpoint;
  final Duration connectTimeout;
  final Duration setupTimeout;
  final LiveCallReviewedReplies? reviewedReplies;
  final bool deferReviewedConnection;
  final Future<bool> Function()? reviewedAvailability;
  final Future<Uri> Function()? relayUriFactory;
  final Future<Map<String, String>> Function()? relayHeadersFactory;
  final void Function()? onRelayReady;
  final LiveCallWebSocketConnector webSocketConnector;

  bool get useRelay => relayUriFactory != null && relayHeadersFactory != null;

  final StreamController<LiveCallEvent> _events =
      StreamController<LiveCallEvent>.broadcast();

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Completer<void>? _setupComplete;
  LiveCallRelayClient? _relayClient;
  bool _closing = false;
  bool _setupDone = false;
  bool _manualActivity = false;
  static const _maxReviewedPcmBytes = 192000;
  BytesBuilder? _reviewedAudio;
  int _reviewGeneration = 0;
  int? _playingReviewedTurn;
  bool _remotePending = false;
  bool _deferred = false;
  ServerLiveCallSession? _deferredSession;
  Future<bool>? _remoteConnection;
  Future<bool>? _openingAudio;

  /// How many `interimInputTranscription` messages this session received.
  int interimTranscriptions = 0;

  /// The Worker confirmed manual activity for this session (it answers
  /// `activityDetection: "manual"` only when it disabled automatic detection
  /// in the locked setup or protocol 1 relay). Anything else keeps the automatic path.
  @override
  bool get manualActivity => _manualActivity;

  @override
  bool get supportsTypedMessages => !useRelay;
  final LiveCallTurnTagger _turns = LiveCallTurnTagger();

  void Function(String signal)? _onActivityWrite;

  @override
  void Function(String signal)? get onActivityWrite => _onActivityWrite;

  @override
  set onActivityWrite(void Function(String signal)? callback) {
    _onActivityWrite = callback;
    _relayClient?.onActivityWrite = callback;
  }

  @override
  Stream<LiveCallEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    if (_closing) return;
    _setupDone = false;
    _manualActivity = false;
    reviewedReplies?.reset();
    _turns.reset();
    try {
      final canDefer = reviewedReplies != null && deferReviewedConnection;
      if (canDefer &&
          await reviewedAvailability?.call().timeout(connectTimeout) == true) {
        if (_closing) return;
        _manualActivity = true;
        _deferred = true;
        return;
      }
      if (useRelay) {
        if (canDefer && reviewedAvailability == null) {
          _manualActivity = true;
          _deferred = true;
          return;
        }
        await _openRelay();
        return;
      }
      final session = await _createSession();
      if (_closing) return;
      _manualActivity = session.manualActivity;
      if (canDefer && _manualActivity) {
        _deferred = true;
        _deferredSession = session;
      } else {
        await _openSocket(session);
      }
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> _openRelay() async {
    final client = _relayClient = LiveCallRelayClient(
      relayUriFactory: relayUriFactory!,
      relayHeadersFactory: relayHeadersFactory!,
      emitEvent: (event) {
        if (!_closing && !_events.isClosed) _events.add(event);
      },
      classifyError: _classifyConnectError,
      connectTimeout: connectTimeout,
      setupTimeout: setupTimeout,
      webSocketConnector: webSocketConnector,
      onReady: onRelayReady,
      onActivityWrite: _onActivityWrite,
    );
    await client.connect();
    if (_closing) return;
    _setupDone = client.isReady;
    _manualActivity = client.isReady;
  }

  Future<ServerLiveCallSession> _createSession() async {
    try {
      return await sessionFactory().timeout(connectTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } catch (error) {
      throw LiveCallException(classifyServerSessionError(error));
    }
  }

  Future<void> _openSocket(ServerLiveCallSession session) async {
    final uri = Uri.parse(
      endpoint,
    ).replace(queryParameters: <String, String>{'access_token': session.token});
    final WebSocket socket;
    try {
      socket = await webSocketConnector(
        uri.toString(),
        compression: CompressionOptions.compressionOff,
      ).timeout(connectTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } catch (error) {
      throw LiveCallException(_classifyConnectError(error));
    }
    if (_closing) {
      try {
        await socket.close();
      } catch (_) {}
      return;
    }
    final setupComplete = _setupComplete = Completer<void>();
    _socket = socket;
    _subscription = socket.listen(
      _onMessage,
      onError: _onSocketError,
      onDone: _onSocketDone,
      cancelOnError: false,
    );

    try {
      final setup = <String, dynamic>{
        'setup': <String, dynamic>{
          'model': normalizeLiveCallModel(session.model),
        },
      };
      socket.add(jsonEncode(setup));
      await setupComplete.future.timeout(setupTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } on LiveCallException {
      rethrow;
    } catch (_) {
      throw const LiveCallException(LiveCallFailure.network);
    }
  }

  Future<bool> _ensureRemote() async {
    if (_closing) return false;
    if (_setupDone) return true;
    final opening = _remoteConnection;
    if (opening != null) return opening;
    if (!_deferred) return false;
    _deferred = false;
    final session = _deferredSession;
    _deferredSession = null;
    try {
      return await (_remoteConnection = _connectDeferred(session));
    } finally {
      _remoteConnection = null;
    }
  }

  Future<bool> _connectDeferred(ServerLiveCallSession? session) async {
    try {
      if (useRelay) {
        await _openRelay();
        return _setupDone && !_closing;
      }
      final next =
          session != null &&
              session.newSessionExpireTime.isAfter(
                DateTime.now().add(setupTimeout),
              )
          ? session
          : await _createSession();
      if (_closing) return false;
      if (!next.manualActivity)
        throw const LiveCallException(LiveCallFailure.configuration);
      await _openSocket(next);
      return _setupDone && !_closing;
    } on LiveCallException catch (error) {
      if (!_closing) _events.add(LiveCallEnded(error.failure));
      return false;
    }
  }

  @override
  Future<void> sendAudio(Uint8List pcm) async {
    final pending = _reviewedAudio;
    if (pending != null) {
      if (pending.length + pcm.length <= _maxReviewedPcmBytes) {
        pending.add(pcm);
        return;
      }
      _reviewedAudio = null;
      if (!_setupDone) {
        _openingAudio = _openStreamingTurn(
          pending.takeBytes(),
          _reviewGeneration,
        );
      } else {
        unawaited(_sendActivity({'activityStart': {}}, notify: false));
        _sendPcmSync(pending.takeBytes());
      }
    }
    final opening = _openingAudio;
    final generation = _reviewGeneration;
    if (opening != null && (!await opening || !_reviewIsCurrent(generation)))
      return;
    _sendPcmSync(pcm);
  }

  Future<bool> _openStreamingTurn(Uint8List prefix, int generation) async {
    if (!await _ensureRemote() || !_reviewIsCurrent(generation)) return false;
    await _sendActivity({'activityStart': {}}, notify: false);
    _sendPcmSync(prefix);
    return true;
  }

  void _sendPcmSync(Uint8List pcm) {
    final relay = _relayClient;
    if (relay != null) {
      unawaited(relay.sendAudio(pcm));
      return;
    }
    final socket = _socket;
    if (_closing || socket == null || !_setupDone) return;
    try {
      socket.add(
        jsonEncode(<String, dynamic>{
          'realtimeInput': <String, dynamic>{
            'audio': <String, dynamic>{
              'mimeType': 'audio/pcm;rate=16000',
              'data': base64Encode(pcm),
            },
          },
        }),
      );
    } catch (_) {
      // Send failures are surfaced through socket close/error.
    }
  }

  @override
  Future<void> sendActivityStart() async {
    _interruptReviewedTurn();
    _openingAudio = null;
    if (reviewedReplies != null &&
        _manualActivity &&
        !_remotePending &&
        (_setupDone || _deferred || _remoteConnection != null) &&
        !_closing) {
      _reviewedAudio = BytesBuilder();
      onActivityWrite?.call('activityStart');
      return;
    }
    await _sendActivity({'activityStart': {}});
  }

  @override
  Future<void> sendActivityEnd() async {
    final pending = _reviewedAudio;
    _reviewedAudio = null;
    if (pending == null) {
      final opening = _openingAudio;
      _openingAudio = null;
      final generation = _reviewGeneration;
      if (opening != null && (!await opening || !_reviewIsCurrent(generation)))
        return;
      _remotePending = true;
      await _sendActivity({'activityEnd': {}});
      return;
    }
    onActivityWrite?.call('activityEnd');
    final generation = _reviewGeneration;
    final pcm = pending.takeBytes();
    if (pcm.isEmpty) return;
    String? text;
    try {
      text = await reviewedReplies!.transcribe(pcm);
    } catch (_) {
      // The device may lack an installed English recognizer.
    }
    if (!_reviewIsCurrent(generation)) return;
    if (text != null && await _tryReviewed(text, generation, spoken: true))
      return;
    if (!_reviewIsCurrent(generation)) return;
    debugPrint(
      'live_reviewed_reply speech_fallback=${text == null ? 'recognizer' : 'lookup_or_audio'}',
    );
    if (!await _ensureRemote() || !_reviewIsCurrent(generation)) return;
    _remotePending = true;
    await _sendActivity({'activityStart': {}}, notify: false);
    _sendPcmSync(pcm);
    await _sendActivity({'activityEnd': {}}, notify: false);
  }

  @override
  Future<void> sendInterrupt({int? turnId, int playedMs = 0}) async {
    final relay = _relayClient;
    if (relay == null) return;
    await relay.sendInterrupt(turnId: turnId, playedMs: playedMs);
  }

  Future<void> _sendActivity(
    Map<String, dynamic> signal, {
    bool notify = true,
  }) async {
    final relay = _relayClient;
    if (relay != null) {
      if (_closing || !_setupDone || !_manualActivity) return;
      final key = signal.keys.first;
      if (key == 'activityStart') {
        await relay.sendActivityStart(notify: notify);
      } else if (key == 'activityEnd') {
        await relay.sendActivityEnd(notify: notify);
      }
      return;
    }
    final socket = _socket;
    if (_closing || socket == null || !_setupDone || !_manualActivity) return;
    try {
      socket.add(jsonEncode(<String, dynamic>{'realtimeInput': signal}));
      if (notify) onActivityWrite?.call(signal.keys.first);
    } catch (_) {
      // Send failures are surfaced through socket close/error.
    }
  }

  /// Empty `clientContent` with `turnComplete: false`: per the Live API a
  /// client content message interrupts the current generation, and with no
  /// turns and no completion it asks for no new reply. Automatic sessions
  /// only (manual sessions cancel with `activityStart`).
  @override
  Future<void> cancelGeneration() async {
    final socket = _socket;
    if (_closing || socket == null || !_setupDone || _manualActivity) return;
    try {
      socket.add(
        jsonEncode(<String, dynamic>{
          'clientContent': <String, dynamic>{'turnComplete': false},
        }),
      );
      onActivityWrite?.call('cancelGeneration');
    } catch (_) {
      // Send failures are surfaced through socket close/error.
    }
  }

  /// `realtimeInput.audioStreamEnd`, which the Live API allows only while
  /// automatic activity detection is on.
  @override
  Future<void> sendAudioStreamEnd() async {
    final socket = _socket;
    if (_closing || socket == null || !_setupDone || _manualActivity) return;
    try {
      socket.add(
        jsonEncode(<String, dynamic>{
          'realtimeInput': <String, dynamic>{'audioStreamEnd': true},
        }),
      );
      onActivityWrite?.call('audioStreamEnd');
    } catch (_) {
      // Send failures are surfaced through socket close/error.
    }
  }

  /// One typed user turn as `clientContent` with `turnComplete`. Only the
  /// person's own words are sent; instructions stay in the server-owned setup.
  /// Whether the constrained endpoint accepts `clientContent` for this token
  /// is a server-side fact to confirm on the device (see the hand-off).
  @override
  Future<bool> sendText(String text) async {
    _interruptReviewedTurn();
    _reviewedAudio = null;
    final generation = _reviewGeneration;
    if (_manualActivity &&
        !_remotePending &&
        reviewedReplies != null &&
        await _tryReviewed(text, generation, spoken: false))
      return true;
    if (!_reviewIsCurrent(generation)) return false;
    return _sendProviderText(text, generation);
  }

  Future<bool> _sendProviderText(
    String text,
    int generation, {
    bool reviewedHandoff = false,
  }) async {
    if (useRelay) return false;
    final message = text.trim();
    if (message.isEmpty ||
        !await _ensureRemote() ||
        !_reviewIsCurrent(generation)) {
      return false;
    }
    final socket = _socket!;
    try {
      if (reviewedHandoff) {
        // Manual activity lets Gemini generate from the complete handoff.
        for (final input in [
          {'activityStart': {}},
          {'text': message},
          {'activityEnd': {}},
        ]) {
          socket.add(jsonEncode({'realtimeInput': input}));
        }
      } else {
        socket.add(
          jsonEncode({
            'clientContent': {
              'turns': [
                {
                  'role': 'user',
                  'parts': [
                    {'text': message},
                  ],
                },
              ],
              'turnComplete': true,
            },
          }),
        );
      }
      _remotePending = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  void _interruptReviewedTurn() {
    _reviewGeneration++;
    if (_playingReviewedTurn == null) return;
    _playingReviewedTurn = null;
    _events.add(LiveCallInterrupted(turnId: _turns.interrupted()));
  }

  bool _reviewIsCurrent(int generation) =>
      !_closing && generation == _reviewGeneration;

  Future<bool> _tryReviewed(
    String message,
    int generation, {
    required bool spoken,
  }) async {
    final reviewed = reviewedReplies!;
    if (message.trim().isEmpty || message.length > 400) return false;
    LiveReviewedStarter? starter;
    try {
      starter = await reviewed.lookup(message);
    } catch (_) {
      debugPrint('live_reviewed_reply lookup_failed');
      return false;
    }
    if (starter == null || !_reviewIsCurrent(generation)) return false;
    var answer = reviewed.next(starter);
    final cached = answer != null;
    var followUpRoute = 'gemini_text';
    if (answer == null) {
      try {
        answer = await reviewed.followUp?.call(
          starter.question,
          reviewed.earlier(starter),
        );
      } catch (_) {
        followUpRoute = 'unavailable';
        answer =
            'I’m having trouble getting a fresh reply right now. You can try asking again in a moment.';
      }
      if (!_reviewIsCurrent(generation)) return false;
      if (answer == null) {
        // Older Workers still use the voice socket for the handoff.
        final sent = await _sendProviderText(
          reviewed.handoff(starter),
          generation,
          reviewedHandoff: true,
        );
        if (sent && spoken) {
          _events.add(LiveCallUserSpeech(message, finished: true));
        }
        if (sent) {
          debugPrint(
            'live_reviewed_reply source=${spoken ? 'speech' : 'typed'} route=gemini previous=4',
          );
        }
        return sent;
      }
    }
    final lead = cached ? '${reviewed.spokenCitation(starter)}. ' : null;
    final audio = await _synthesizeReviewed('${lead ?? ''}$answer');
    if (!_reviewIsCurrent(generation)) return false;
    final canSpeak = audio != null && audio.isNotEmpty;
    if (cached && !canSpeak) {
      debugPrint('live_reviewed_reply synthesis_failed');
      return false;
    }
    if (spoken) _events.add(LiveCallUserSpeech(message, finished: true));
    if (cached) reviewed.markPlayed(starter, answer);
    final route = cached
        ? 'cache served=${reviewed.earlier(starter).length}'
        : '$followUpRoute previous=4';
    debugPrint('live_reviewed_reply source=${spoken ? 'speech' : 'typed'} route=$route');
    final turn = _turns.content();
    _events.add(
      LiveCallModelSpeech(
        answer,
        finished: true,
        turnId: turn,
        verifiedCitation: cached ? '${starter.reference} (BSB)' : null,
        spokenLeadText: lead,
        localPlayback: canSpeak,
      ),
    );
    if (canSpeak) {
      _playingReviewedTurn = turn;
      unawaited(_playReviewedAudio(audio, turn, generation));
    } else {
      _events.add(LiveCallTurnComplete(turnId: _turns.turnComplete()));
    }
    return true;
  }

  Future<Uint8List?> _synthesizeReviewed(String text) async {
    try {
      return await reviewedReplies!.synthesize(text);
    } catch (_) {
      return null;
    }
  }

  Future<void> _playReviewedAudio(
    Uint8List audio,
    int turn,
    int generation,
  ) async {
    const chunk = 12000;
    for (var start = 0; start < audio.length; start += chunk) {
      if (!_reviewIsCurrent(generation)) return;
      final end = (start + chunk).clamp(0, audio.length);
      _events.add(
        LiveCallAudio(Uint8List.sublistView(audio, start, end), turnId: turn),
      );
      if (end < audio.length)
        await Future<void>.delayed(const Duration(milliseconds: 165));
    }
    _playingReviewedTurn = null;
    _events.add(LiveCallTurnComplete(turnId: _turns.turnComplete()));
  }

  @override
  Future<void> close() async {
    _closing = true;
    _deferred = false;
    _deferredSession = null;
    _reviewedAudio = null;
    _playingReviewedTurn = null;
    _setupDone = false;
    final relay = _relayClient;
    _relayClient = null;
    if (relay != null) {
      await relay.close();
    }
    final completer = _setupComplete;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const LiveCallException(LiveCallFailure.closed));
    }
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  void _onSocketError(Object error) {
    if (_closing) return;
    final failure = _classifyConnectError(error);
    final completer = _setupComplete;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(LiveCallException(failure));
      return;
    }
    _events.add(LiveCallEnded(failure));
  }

  void _onSocketDone() {
    if (_closing) return;
    final completer = _setupComplete;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const LiveCallException(LiveCallFailure.network));
      return;
    }
    _events.add(const LiveCallEnded(LiveCallFailure.closed));
  }

  void _onMessage(dynamic raw) {
    if (_closing) return;
    final Map<String, dynamic> message;
    try {
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) return;
        message = decoded;
      } else if (raw is List<int>) {
        final decoded = jsonDecode(utf8.decode(raw));
        if (decoded is! Map<String, dynamic>) return;
        message = decoded;
      } else {
        return;
      }
    } catch (_) {
      return;
    }

    if (message.containsKey('setupComplete')) {
      _setupDone = true;
      final completer = _setupComplete;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
      return;
    }

    final serverContent = message['serverContent'];
    if (serverContent is Map<String, dynamic>) {
      _handleServerContent(serverContent);
      return;
    }

    final goAway = message['goAway'];
    if (goAway is Map<String, dynamic>) {
      _events.add(const LiveCallEndingSoon(null));
    }
  }

  void _handleServerContent(Map<String, dynamic> content) {
    final interrupted = content['interrupted'] == true;
    if (interrupted) {
      // The socket is ordered and Gemini discards the interrupted generation,
      // so content after this belongs to the replacement reply. See
      // [LiveCallTurnTagger] for why the id cannot wait for `turnComplete`.
      _events.add(LiveCallInterrupted(turnId: _turns.interrupted()));
    }

    // Low-latency interim text while the person is still speaking, when the
    // model sends it. Counted (names only) so a device log shows whether the
    // configured model emits it at all.
    final interimTranscription = content['interimInputTranscription'];
    if (interimTranscription is Map<String, dynamic>) {
      final text = interimTranscription['text'];
      if (text is String && text.isNotEmpty) {
        interimTranscriptions++;
        _events.add(LiveCallUserSpeech(text, interim: true));
      }
    }

    final inputTranscription = content['inputTranscription'];
    if (inputTranscription is Map<String, dynamic>) {
      final text = inputTranscription['text'];
      if (text is String && text.isNotEmpty) {
        _events.add(
          LiveCallUserSpeech(
            text,
            finished: inputTranscription['finished'] == true,
          ),
        );
      }
    }

    final outputTranscription = content['outputTranscription'];
    if (outputTranscription is Map<String, dynamic>) {
      final text = outputTranscription['text'];
      if (text is String && text.isNotEmpty) {
        _events.add(
          LiveCallModelSpeech(
            text,
            finished: outputTranscription['finished'] == true,
            turnId: _turns.content(),
          ),
        );
      }
    }

    final modelTurn = content['modelTurn'];
    if (modelTurn is Map<String, dynamic>) {
      final parts = modelTurn['parts'];
      if (parts is List) {
        for (final part in parts) {
          if (part is! Map<String, dynamic>) continue;
          final inlineData = part['inlineData'];
          if (inlineData is! Map<String, dynamic>) continue;
          final mimeType = inlineData['mimeType'];
          if (mimeType is String && !mimeType.startsWith('audio/pcm')) {
            continue;
          }
          final data = inlineData['data'];
          if (data is! String || data.isEmpty) continue;
          try {
            _events.add(
              LiveCallAudio(
                Uint8List.fromList(base64Decode(data)),
                turnId: _turns.content(),
              ),
            );
          } catch (_) {
            // Malformed audio chunk: ignore, do not expose payload.
          }
        }
      }
    }

    if (content['turnComplete'] == true) {
      final active = _turns.current;
      final completed = _turns.turnComplete();
      if (completed == active) _remotePending = false;
      _events.add(LiveCallTurnComplete(turnId: completed));
    }
  }

  static LiveCallFailure _classifyConnectError(Object error) {
    if (error is LiveCallException) return error.failure;
    if (error is WebSocketException && error.httpStatusCode != null) {
      return classifyRelayConnectError(error);
    }
    final redacted = redactLiveCallEndpoint(error.toString()).toLowerCase();
    if (redacted.contains('400') ||
        redacted.contains('401') ||
        redacted.contains('403') ||
        redacted.contains('404') ||
        redacted.contains('unauthorized') ||
        redacted.contains('forbidden') ||
        redacted.contains('permission')) {
      return LiveCallFailure.configuration;
    }
    if (redacted.contains('429') ||
        redacted.contains('quota') ||
        redacted.contains('resource_exhausted')) {
      return LiveCallFailure.quota;
    }
    if (redacted.contains('503') || redacted.contains('unavailable')) {
      return LiveCallFailure.network;
    }
    if (redacted.contains('socket') ||
        redacted.contains('network') ||
        redacted.contains('connection') ||
        redacted.contains('timed out') ||
        redacted.contains('timeout')) {
      return LiveCallFailure.network;
    }
    return LiveCallFailure.unknown;
  }
}

/// Credentials returned by the app backend for a server-owned Live Call.
class ServerLiveCallSession {
  const ServerLiveCallSession({
    required this.token,
    required this.model,
    required this.newSessionExpireTime,
    required this.expireTime,
    this.manualActivity = false,
    this.voice,
  });

  /// The Worker answered `activityDetection: "manual"` for this session.
  final bool manualActivity;

  /// The voice the Worker applied, when it reports one.
  final String? voice;
  final String token;
  final String model;
  final DateTime newSessionExpireTime;
  final DateTime expireTime;
}

String normalizeLiveCallModel(String model) {
  final trimmed = model.trim();
  if (trimmed.isEmpty) return trimmed;
  return trimmed.startsWith('models/') ? trimmed : 'models/$trimmed';
}

LiveCallFailure classifyServerSessionError(Object error) {
  if (error is LiveCallException) return error.failure;
  final raw = error.toString();
  // DioException.toString() can include URL; redact before classifying.
  final redacted = redactLiveCallEndpoint(raw).toLowerCase();
  if (redacted.contains('status code of 401') || redacted.contains('401')) {
    return LiveCallFailure.configuration;
  }
  if (redacted.contains('status code of 404') || redacted.contains('404')) {
    return LiveCallFailure.configuration;
  }
  if (redacted.contains('status code of 503') || redacted.contains('503')) {
    return LiveCallFailure.network;
  }
  if (redacted.contains('status code of 429') || redacted.contains('429')) {
    return LiveCallFailure.quota;
  }
  if (redacted.contains('socket') ||
      redacted.contains('timeout') ||
      redacted.contains('network')) {
    return LiveCallFailure.network;
  }
  return LiveCallFailure.unknown;
}
