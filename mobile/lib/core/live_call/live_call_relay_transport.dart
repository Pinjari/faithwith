import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'live_call_transport.dart';

/// Maximum binary WebSocket audio payload accepted per frame by `/v1/live-call/relay`.
const int maxRelayAudioFrameBytes = 32000;

/// Maximum playback offset accepted by the Worker relay `interrupt` control.
const int maxRelayPlayedMs = 300000;

typedef LiveCallWebSocketConnector =
    Future<WebSocket> Function(
      String url, {
      Iterable<String>? protocols,
      Map<String, dynamic>? headers,
      CompressionOptions compression,
    });

/// Wire-level WebSocket client for `GET /v1/live-call/relay` (protocol 1).
///
/// Authenticates the upgrade with Firebase bearer headers, waits for the
/// `ready` handshake, streams 16 kHz mono PCM16LE binary frames (even byte
/// count, up to [maxRelayAudioFrameBytes]), sends manual `activity.start` /
/// `activity.end` / `interrupt` JSON controls, maps string UUID `turnId`s to
/// session-local monotonic ints, and emits 24 kHz PCM16LE binary reply chunks.
class LiveCallRelayClient {
  LiveCallRelayClient({
    required this.relayUriFactory,
    required this.relayHeadersFactory,
    required this.emitEvent,
    required this.classifyError,
    this.connectTimeout = const Duration(seconds: 15),
    this.setupTimeout = const Duration(seconds: 10),
    this.webSocketConnector = WebSocket.connect,
    this.onReady,
    this.onActivityWrite,
  });

  final Future<Uri> Function() relayUriFactory;
  final Future<Map<String, String>> Function() relayHeadersFactory;
  final void Function(LiveCallEvent event) emitEvent;
  final LiveCallFailure Function(Object error) classifyError;
  final Duration connectTimeout;
  final Duration setupTimeout;
  final LiveCallWebSocketConnector webSocketConnector;
  final void Function()? onReady;
  void Function(String signal)? onActivityWrite;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Completer<void>? _readyCompleter;
  bool _ready = false;
  bool _closing = false;
  bool _endedEmitted = false;
  LiveCallFailure? _terminalFailure;

  int _nextTurnId = 0;
  final Map<String, int> _turnIds = <String, int>{};
  final Map<int, String> _uuidByTurnId = <int, String>{};
  int? _activeAudioTurnId;
  final Set<int> _interruptedTurns = <int>{};
  final Set<int> _completedTurns = <int>{};
  final Set<int> _sentInterrupts = <int>{};
  final Set<int> _emittedCompleted = <int>{};
  final Set<int> _emittedInterrupted = <int>{};

  bool get isReady => _ready && !_closing;

  Future<void> connect() async {
    if (_closing || _socket != null) return;
    _ready = false;
    _terminalFailure = null;
    _resetTurnState();

    final Uri uri;
    final Map<String, String> headers;
    try {
      uri = await relayUriFactory().timeout(connectTimeout);
      headers = await relayHeadersFactory().timeout(connectTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } catch (error) {
      throw LiveCallException(classifyError(error));
    }
    if (_closing) return;

    final WebSocket socket;
    try {
      socket = await webSocketConnector(
        uri.toString(),
        headers: headers,
        compression: CompressionOptions.compressionOff,
      ).timeout(connectTimeout);
    } on TimeoutException {
      throw const LiveCallException(LiveCallFailure.network);
    } catch (error) {
      throw LiveCallException(_classifyRelayConnectError(error, classifyError));
    }

    if (_closing) {
      try {
        await socket.close();
      } catch (_) {}
      return;
    }

    final ready = _readyCompleter = Completer<void>();
    _socket = socket;
    _subscription = socket.listen(
      _onMessage,
      onError: _onSocketError,
      onDone: _onSocketDone,
      cancelOnError: false,
    );

    try {
      await ready.future.timeout(setupTimeout);
      if (!_closing) onReady?.call();
    } on TimeoutException {
      await close();
      throw const LiveCallException(LiveCallFailure.network);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> sendActivityStart({bool notify = true}) async {
    _sendJson(const {'type': 'activity.start'});
    if (notify && _ready && !_closing && _socket != null) {
      onActivityWrite?.call('activityStart');
    }
  }

  Future<void> sendActivityEnd({bool notify = true}) async {
    _sendJson(const {'type': 'activity.end'});
    if (notify && _ready && !_closing && _socket != null) {
      onActivityWrite?.call('activityEnd');
    }
  }

  Future<void> sendInterrupt({int? turnId, int playedMs = 0}) async {
    final socket = _socket;
    if (_closing || socket == null || !_ready || turnId == null) return;
    final uuid = _uuidByTurnId[turnId];
    if (uuid == null ||
        _interruptedTurns.contains(turnId) ||
        !_sentInterrupts.add(turnId)) {
      return;
    }
    _interruptedTurns.add(turnId);
    if (_activeAudioTurnId == turnId) _activeAudioTurnId = null;
    final clampedMs = playedMs < 0
        ? 0
        : (playedMs > maxRelayPlayedMs ? maxRelayPlayedMs : playedMs);
    try {
      socket.add(
        jsonEncode(<String, dynamic>{
          'type': 'interrupt',
          'turnId': uuid,
          'playedMs': clampedMs,
        }),
      );
      onActivityWrite?.call('interrupt');
    } catch (_) {
      // Send failures surface through socket close/error.
    }
  }

  Future<void> sendAudio(Uint8List pcm) async {
    final socket = _socket;
    if (_closing || socket == null || !_ready) return;
    final evenLength = pcm.lengthInBytes & ~1;
    if (evenLength <= 0) return;
    try {
      for (var offset = 0; offset < evenLength; offset += maxRelayAudioFrameBytes) {
        final end = offset + maxRelayAudioFrameBytes > evenLength
            ? evenLength
            : offset + maxRelayAudioFrameBytes;
        socket.add(Uint8List.sublistView(pcm, offset, end));
      }
    } catch (_) {
      // Send failures surface through socket close/error.
    }
  }

  Future<void> close() async {
    _closing = true;
    _ready = false;
    _resetTurnState();
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(const LiveCallException(LiveCallFailure.closed));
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

  void _resetTurnState() {
    _nextTurnId = 0;
    _turnIds.clear();
    _uuidByTurnId.clear();
    _activeAudioTurnId = null;
    _interruptedTurns.clear();
    _completedTurns.clear();
    _sentInterrupts.clear();
    _emittedCompleted.clear();
    _emittedInterrupted.clear();
  }

  int _idForTurn(String uuid) => _turnIds.putIfAbsent(uuid, () {
    final id = _nextTurnId++;
    _uuidByTurnId[id] = uuid;
    return id;
  });

  void _sendJson(Map<String, dynamic> payload) {
    final socket = _socket;
    if (_closing || socket == null || !_ready) return;
    try {
      socket.add(jsonEncode(payload));
    } catch (_) {
      // Send failures surface through socket close/error.
    }
  }

  void _onMessage(dynamic raw) {
    if (_closing) return;
    if (raw is List<int>) {
      if (!_ready) return;
      final turnId = _activeAudioTurnId;
      if (turnId == null ||
          _interruptedTurns.contains(turnId) ||
          _completedTurns.contains(turnId)) {
        return;
      }
      final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
      if (bytes.isEmpty) return;
      emitEvent(LiveCallAudio(bytes, turnId: turnId));
      return;
    }
    if (raw is! String) return;

    final Map<String, dynamic> message;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      message = decoded;
    } catch (_) {
      return;
    }

    switch (message['type']) {
      case 'ready':
        final protocol = message['protocol'];
        final activityDetection = message['activityDetection'];
        final valid = protocol == 1 && activityDetection == 'manual';
        final ready = _readyCompleter;
        if (!valid) {
          if (ready != null && !ready.isCompleted) {
            ready.completeError(
              const LiveCallException(LiveCallFailure.configuration),
            );
          }
          return;
        }
        _ready = true;
        if (ready != null && !ready.isCompleted) {
          ready.complete();
        }
      case 'turn.started':
        final uuid = message['turnId'];
        if (uuid is! String || uuid.isEmpty) return;
        final id = _idForTurn(uuid);
        if (!_interruptedTurns.contains(id) && !_completedTurns.contains(id)) {
          _activeAudioTurnId = id;
        }
      case 'transcript':
        final uuid = message['turnId'];
        final role = message['role'];
        final text = message['text'];
        final isFinal = message['final'] == true;
        if (uuid is! String || uuid.isEmpty || text is! String) return;
        final id = _idForTurn(uuid);
        if (role == 'user') {
          emitEvent(
            LiveCallUserSpeech(
              text,
              finished: isFinal,
              turnId: id,
              replace: isFinal,
            ),
          );
        } else if (role == 'assistant') {
          if (_interruptedTurns.contains(id) || _completedTurns.contains(id)) {
            return;
          }
          if (!_interruptedTurns.contains(id) &&
              !_completedTurns.contains(id)) {
            _activeAudioTurnId ??= id;
          }
          emitEvent(
            LiveCallModelSpeech(
              text,
              finished: isFinal,
              turnId: id,
              replace: isFinal,
            ),
          );
        }
      case 'turn.completed':
        final uuid = message['turnId'];
        if (uuid is! String || uuid.isEmpty) return;
        final id = _idForTurn(uuid);
        _completedTurns.add(id);
        if (_activeAudioTurnId == id) _activeAudioTurnId = null;
        if (_emittedCompleted.add(id)) {
          emitEvent(LiveCallTurnComplete(turnId: id));
        }
      case 'turn.interrupted':
        final uuid = message['turnId'];
        if (uuid is! String || uuid.isEmpty) return;
        final id = _idForTurn(uuid);
        _interruptedTurns.add(id);
        if (_activeAudioTurnId == id) _activeAudioTurnId = null;
        if (_emittedInterrupted.add(id)) {
          emitEvent(LiveCallInterrupted(turnId: id));
        }
      case 'safety.stop':
        if (!_ready || _endedEmitted) return;
        _endedEmitted = true;
        final guidance = message['guidance'];
        emitEvent(
          LiveCallSafetyStop(
            guidance is String && guidance.isNotEmpty && guidance.length <= 2000
                ? guidance
                : null,
          ),
        );
      case 'error':
        final failure = _classifyRelayErrorCode(message['code'] as String?);
        final ready = _readyCompleter;
        if (ready != null && !ready.isCompleted) {
          ready.completeError(LiveCallException(failure));
          return;
        }
        _terminalFailure ??= failure;
        _emitEndedOnce(failure);
    }
  }

  void _emitEndedOnce(LiveCallFailure failure) {
    if (_closing || _endedEmitted) return;
    _endedEmitted = true;
    emitEvent(LiveCallEnded(failure));
  }

  void _onSocketError(Object error) {
    if (_closing) return;
    final failure = _classifyRelayConnectError(error, classifyError);
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(LiveCallException(failure));
      return;
    }
    _terminalFailure ??= failure;
    _emitEndedOnce(failure);
  }

  void _onSocketDone() {
    if (_closing) return;
    final failure = _terminalFailure;
    _terminalFailure = null;
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(
        LiveCallException(failure ?? LiveCallFailure.network),
      );
      return;
    }
    _emitEndedOnce(failure ?? LiveCallFailure.closed);
  }

  static LiveCallFailure _classifyRelayErrorCode(String? code) => switch (code) {
    'session_expired' => LiveCallFailure.closed,
    'invalid_audio' || 'invalid_event' => LiveCallFailure.configuration,
    'provider_unavailable' || 'relay_error' => LiveCallFailure.network,
    _ => LiveCallFailure.unknown,
  };

  static LiveCallFailure _classifyRelayConnectError(
    Object error,
    LiveCallFailure Function(Object error) fallback,
  ) => classifyRelayConnectError(error, fallback: fallback);
}

LiveCallFailure classifyRelayConnectError(
  Object error, {
  LiveCallFailure Function(Object error)? fallback,
}) {
  if (error is LiveCallException) return error.failure;
  if (error is WebSocketException) {
    final status = error.httpStatusCode;
    if (status != null) {
      if (status == 400 ||
          status == 401 ||
          status == 403 ||
          status == 404 ||
          status == 426) {
        return LiveCallFailure.configuration;
      }
      if (status == 429) return LiveCallFailure.quota;
      if (status >= 500) return LiveCallFailure.network;
    }
  }
  if (fallback != null) return fallback(error);
  final raw = error.toString().toLowerCase();
  if (raw.contains('400') ||
      raw.contains('401') ||
      raw.contains('403') ||
      raw.contains('404') ||
      raw.contains('unauthorized') ||
      raw.contains('forbidden') ||
      raw.contains('permission') ||
      raw.contains('sign in')) {
    return LiveCallFailure.configuration;
  }
  if (raw.contains('429') ||
      raw.contains('quota') ||
      raw.contains('resource_exhausted')) {
    return LiveCallFailure.quota;
  }
  if (raw.contains('503') ||
      raw.contains('unavailable') ||
      raw.contains('socket') ||
      raw.contains('network') ||
      raw.contains('connection') ||
      raw.contains('timed out') ||
      raw.contains('timeout')) {
    return LiveCallFailure.network;
  }
  return LiveCallFailure.unknown;
}

/// Standalone Worker Relay transport implementing [LiveCallTransport] over
/// `GET /v1/live-call/relay`.
class LiveCallRelayTransport implements LiveCallTransport {
  LiveCallRelayTransport({
    required Future<Uri> Function() relayUriFactory,
    required Future<Map<String, String>> Function() relayHeadersFactory,
    Duration connectTimeout = const Duration(seconds: 15),
    Duration setupTimeout = const Duration(seconds: 10),
    LiveCallWebSocketConnector webSocketConnector = WebSocket.connect,
    void Function()? onReady,
  }) {
    _client = LiveCallRelayClient(
      relayUriFactory: relayUriFactory,
      relayHeadersFactory: relayHeadersFactory,
      emitEvent: (event) {
        if (!_events.isClosed) _events.add(event);
      },
      classifyError: classifyRelayConnectError,
      connectTimeout: connectTimeout,
      setupTimeout: setupTimeout,
      webSocketConnector: webSocketConnector,
      onReady: onReady,
    );
  }

  final StreamController<LiveCallEvent> _events =
      StreamController<LiveCallEvent>.broadcast();
  late final LiveCallRelayClient _client;
  bool _closing = false;

  @override
  Stream<LiveCallEvent> get events => _events.stream;

  @override
  bool get manualActivity => _client.isReady;

  @override
  bool get supportsTypedMessages => false;

  @override
  void Function(String signal)? get onActivityWrite => _client.onActivityWrite;

  @override
  set onActivityWrite(void Function(String signal)? callback) {
    _client.onActivityWrite = callback;
  }

  @override
  Future<void> connect() async {
    if (_closing) return;
    await _client.connect();
  }

  @override
  Future<void> sendAudio(Uint8List pcm) => _client.sendAudio(pcm);

  @override
  Future<bool> sendText(String text) async => false;

  @override
  Future<void> sendActivityStart() => _client.sendActivityStart();

  @override
  Future<void> sendActivityEnd() => _client.sendActivityEnd();

  @override
  Future<void> sendInterrupt({int? turnId, int playedMs = 0}) =>
      _client.sendInterrupt(turnId: turnId, playedMs: playedMs);

  @override
  Future<void> cancelGeneration() async {}

  @override
  Future<void> sendAudioStreamEnd() async {}

  @override
  Future<void> close() async {
    _closing = true;
    await _client.close();
  }
}
