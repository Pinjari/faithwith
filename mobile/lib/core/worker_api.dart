import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat_suggestions.dart';
import 'reply_feedback.dart';

const _productionWorkerUrl =
    'https://christian-companion-api.habitpause.workers.dev';
const workerBaseUrl = kDebugMode
    ? String.fromEnvironment(
        'WORKER_BASE_URL',
        defaultValue: _productionWorkerUrl,
      )
    : _productionWorkerUrl;
final workerApiProvider = Provider<WorkerApi?>((ref) => null, dependencies: []);
final streamTextChatProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('STREAM_TEXT_CHAT'),
);

/// Enables reviewed metadata for bundled suggestions. Server-supplied starters
/// already carry the Worker’s catalog version and use metadata by default.
final chatSuggestionIdsProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('CHAT_SUGGESTION_IDS'),
);
typedef Json = Map<String, dynamic>;

enum ChatStage { preparing, generating }

class ChatStreamError implements Exception {
  const ChatStreamError(this.status, {this.code});

  final int status;
  final String? code;
}

class WorkerApi {
  WorkerApi(Dio dio, Future<String?> Function() idToken) : _dio = dio {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          try {
            final token = await idToken();
            if (token == null || token.isEmpty)
              throw StateError('Sign in to continue.');
            options.headers['Authorization'] = 'Bearer $token';
            handler.next(options);
          } catch (_) {
            handler.reject(
              DioException(
                requestOptions: options,
                message: 'Please sign in again.',
              ),
            );
          }
        },
      ),
    );
  }

  static Dio createClient() => Dio(
    BaseOptions(
      baseUrl: workerBaseUrl,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 115),
      followRedirects: false,
    ),
  );

  final Dio _dio;

  Future<void> deleteChatHistory() async {
    await _dio.delete<void>('/v1/chat/history');
  }

  Future<Json> noahNotes() async => (await _dio.get<Json>('/v1/notes')).data!;

  Future<void> setNoahNotesEnabled(bool enabled) async {
    await _dio.put<void>('/v1/notes/settings', data: {'enabled': enabled});
  }

  Future<void> saveNoahNote(String content, {String? id}) async {
    if (id == null) {
      await _dio.post<Json>('/v1/notes', data: {'content': content});
    } else {
      await _dio.patch<Json>('/v1/notes/$id', data: {'content': content});
    }
  }

  Future<void> deleteNoahNote(String id) async {
    await _dio.delete<void>('/v1/notes/$id');
  }

  Future<Json> recentChat() async =>
      (await _dio.get<Json>('/v1/chat/recent')).data!;

  /// Fetches up to four rotating, approved starter questions from the Worker.
  /// Returns `null` when offline, unimplemented (404), or malformed so the UI
  /// safely falls back to its last snapshot or bundled starters.
  Future<StarterBatch?> fetchStarterSuggestions() async {
    try {
      final response = await _dio.get<dynamic>(
        '/v1/chat/suggestions',
        queryParameters: const {'kind': 'starter'},
      );
      return parseStarterSuggestionsResponse(response.data);
    } catch (_) {
      return null;
    }
  }

  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
  }) async => (await _dio.post<Json>(
    '/v1/chat',
    data: _chatRequest(message, conversationId, mood, language),
  )).data!;

  /// A tapped suggestion: the same `/v1/chat` request plus
  /// `suggestion: {id, catalogVersion}`. The Worker answers with a reviewed
  /// public reply only when the id is eligible and otherwise generates as
  /// usual; the response shape is the ordinary Chat reply either way.
  Future<Json> chatWithSuggestion(
    String message, {
    required String suggestionId,
    required String catalogVersion,
    String? conversationId,
    String? mood,
    String? language,
  }) async => (await _dio.post<Json>(
    '/v1/chat',
    data: {
      ..._chatRequest(message, conversationId, mood, language),
      'suggestion': {'id': suggestionId, 'catalogVersion': catalogVersion},
    },
  )).data!;

  Future<Json> streamChat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    required CancelToken cancelToken,
    required void Function(ChatStage) onStage,
  }) async {
    final response = await _dio.post<ResponseBody>(
      '/v1/chat',
      data: _chatRequest(message, conversationId, mood, language),
      options: Options(
        responseType: ResponseType.stream,
        headers: {'Accept': 'text/event-stream'},
      ),
      cancelToken: cancelToken,
    );
    final text = utf8.decoder.bind(response.data!.stream);
    final contentType = response.headers
        .value(Headers.contentTypeHeader)
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (contentType == 'application/json') {
      // An older Worker can return its single JSON reply to this same request.
      return _chatCompletion(jsonDecode(await text.join()));
    }
    if (contentType != 'text/event-stream') {
      cancelToken.cancel();
      throw const FormatException('Unexpected chat response type');
    }
    try {
      return await _readChatStream(text, onStage);
    } catch (_) {
      if (!cancelToken.isCancelled) cancelToken.cancel();
      rethrow;
    }
  }

  static Json _chatRequest(
    String message,
    String? conversationId,
    String? mood,
    String? language,
  ) => {
    'message': message,
    'includePrayer': true,
    'includeAudio': false,
    if (conversationId != null) 'conversationId': conversationId,
    if (mood != null) 'mood': mood.toLowerCase(),
    if (language != null) 'language': language,
  };

  static Future<Json> _readChatStream(
    Stream<String> stream,
    void Function(ChatStage) onStage,
  ) async {
    String? event;
    String? data;
    ChatStage? stage;
    Json? completion;
    await for (final line in stream.transform(const LineSplitter())) {
      if (line.startsWith(':')) continue;
      if (line.startsWith('event: ') && event == null) {
        event = line.substring(7);
      } else if (line.startsWith('data: ') && data == null) {
        data = line.substring(6);
      } else if (line.isEmpty &&
          event != null &&
          data != null &&
          completion == null) {
        final payload = jsonDecode(data);
        if (payload is! Json) throw const FormatException('Invalid chat event');
        switch (event) {
          case 'status' when stage == null && payload['stage'] == 'preparing':
            onStage(stage = ChatStage.preparing);
          case 'status' when stage != null && payload['stage'] == 'generating':
            if (stage != ChatStage.generating)
              onStage(stage = ChatStage.generating);
          case 'complete' when stage != null:
            completion = _chatCompletion(payload);
          case 'error' when stage != null:
            final status = payload['status'];
            if (status is int && status >= 400 && status <= 599) {
              final code = payload['code'];
              throw ChatStreamError(status, code: code is String ? code : null);
            }
            throw const FormatException('Invalid chat stream error');
          default:
            throw const FormatException('Unexpected chat event');
        }
        event = null;
        data = null;
      } else if (line.isNotEmpty || event != null || data != null) {
        throw const FormatException('Malformed chat stream');
      }
    }
    if (completion == null || event != null || data != null) {
      throw const FormatException('Chat stream ended before completion');
    }
    return completion;
  }

  static Json _chatCompletion(Object? payload) {
    if (payload
        case {
          'reply': final String reply,
          'conversationId': final String id,
          'crisis': bool _,
          'citations': List _,
        }
        when reply.isNotEmpty && id.isNotEmpty) {
      return payload as Json;
    }
    throw const FormatException('Invalid chat completion');
  }

  Future<Json> voice(
    String path, {
    String? conversationId,
    String? language,
  }) async => _media(
    '/v1/voice',
    'audio',
    await MultipartFile.fromFile(path, filename: 'voice.m4a'),
    conversationId,
    language,
  );

  Future<Json> vision(
    List<int> bytes, {
    String? conversationId,
    String? language,
    String? prompt,
  }) => _media(
    '/v1/vision',
    'image',
    MultipartFile.fromBytes(bytes, filename: 'study.jpg'),
    conversationId,
    language,
    prompt,
  );

  Future<Json> _media(
    String route,
    String field,
    MultipartFile file,
    String? id,
    String? language, [
    String? prompt,
  ]) async => (await _dio.post<Json>(
    route,
    data: FormData.fromMap({
      field: file,
      if (id != null) 'conversationId': id,
      if (language != null) 'language': language,
      if (prompt != null && prompt.isNotEmpty) 'prompt': prompt,
    }),
  )).data!;

  Future<Json> devotional(String language) async => (await _dio.get<Json>(
    '/v1/devotional/daily',
    queryParameters: {'lang': language},
  )).data!;

  Future<Json> profile() async => (await _dio.get<Json>('/v1/profile')).data!;
  Future<void> saveProfile(Json profile) =>
      _dio.put<void>('/v1/profile', data: profile);

  Future<List<Json>> prayers(bool answered, {int offset = 0}) async =>
      ((await _dio.get<Json>(
                '/v1/prayers',
                queryParameters: {
                  'status': answered ? 'answered' : 'active',
                  'limit': 50,
                  'offset': offset,
                },
              )).data!['prayers']
              as List)
          .cast<Json>();

  Future<void> addPrayer(String title, String body, {String? saveKey}) =>
      _dio.post<void>(
        '/v1/prayers',
        data: {
          'title': title,
          'body': body,
          if (saveKey != null) 'saveKey': saveKey,
        },
      );

  Future<Json> resolveScripture(String reference) async =>
      (await _dio.post<Json>(
        '/v1/scripture/resolve',
        data: {'reference': reference},
      )).data!;

  Future<void> updatePrayer(String id, bool answered) => _dio.patch<void>(
    '/v1/prayers/${Uri.encodeComponent(id)}',
    data: {'status': answered ? 'answered' : 'active'},
  );

  Future<void> deletePrayer(String id) =>
      _dio.delete<void>('/v1/prayers/${Uri.encodeComponent(id)}');

  /// Creates a one-use server-owned Live Call session.
  ///
  /// The returned token is kept in memory by the caller and must never be
  /// logged, sent to analytics, or included in user-visible errors. Request a
  /// fresh session for each new connection attempt.
  ///
  /// [requestManualActivity] asks for explicit speech start/end
  /// (`?activityDetection=manual`). The Worker grants it only when it is
  /// enabled server-side, and says so in the response; see
  /// [LiveCallSessionInfo.manualActivity].
  ///
  /// [voice] asks for one of the Settings voices (`?voice=<id>`). The Worker
  /// decides: it answers with the `voice` it applied, and the app shows that.
  Future<LiveCallSessionInfo> createLiveCallSession({
    bool requestManualActivity = false,
    String? voice,
    String? resumeId,
    bool capture = false,
  }) async {
    final query = <String, String>{
      if (requestManualActivity) 'activityDetection': 'manual',
      'voice': ?voice,
    };
    final response = await _dio.post<Json>(
      '/v1/live-call/session',
      queryParameters: query.isEmpty ? null : query,
      data: resumeId == null && !capture
          ? null
          : <String, dynamic>{
              'continuity': <String, dynamic>{
                'resumeId': ?resumeId,
                if (capture) 'capture': true,
              },
            },
      options: Options(contentType: Headers.jsonContentType),
    );
    final data = response.data;
    if (data == null) {
      throw const FormatException('Live call session response was empty.');
    }
    return LiveCallSessionInfo.fromJson(data);
  }

  /// Voice continuity consent and the last eligible call, all server-owned.
  ///
  /// The app requires the Worker to confirm consent before requesting capture.
  Future<void> setVoiceContinuityConsent(bool enabled) async {
    await _dio.put<void>(
      '/v1/live-call/continuity/consent',
      data: {'enabled': enabled},
    );
  }

  Future<Json?> voiceContinuityOffer() async =>
      (await _dio.get<Json>('/v1/live-call/continuity/latest')).data;

  Future<void> saveVoiceExchange(
    String captureId,
    String user,
    String reply,
  ) async {
    await _dio.put<void>(
      '/v1/live-call/continuity/latest',
      data: {
        'captureId': captureId,
        'exchange': {'user': user, 'reply': reply},
      },
    );
  }

  Future<void> deleteVoiceContinuity() async {
    await _dio.delete<void>('/v1/live-call/continuity');
  }

  Future<void> excludeLastVoiceCall() async {
    await _dio.post<void>('/v1/live-call/continuity/exclude');
  }

  /// Reports one AI reply. Returns the service's report id; succeeds only when
  /// the Worker confirms it stored the report.
  ///
  /// Signed-in contract (local Worker, owned by the lead):
  /// `POST /v1/feedback/report` with [ReplyReport.toJson] →
  /// `201 {"reportId": "<id>"}`. Any other status, or no id, means the report
  /// was not stored and the app says so.
  Future<String> reportReply(ReplyReport report) async {
    final response = await _dio.post<Json>(
      '/v1/feedback/report',
      data: report.toJson(),
      options: Options(contentType: Headers.jsonContentType),
    );
    final status = response.statusCode ?? 0;
    final id = response.data?['reportId'];
    // Only 201 Created means the Worker stored the report.
    if (status != 201 || id is! String || id.isEmpty) {
      throw const FormatException('Report was not confirmed.');
    }
    return id;
  }
}

String requestError(Object error) {
  if (error is FormatException)
    return 'The reply was interrupted. Please try again.';
  if (error is ChatStreamError) {
    switch (error.code) {
      case 'upstream_429':
        return 'The reply service is busy. Please try again in a moment.';
      case 'timeout':
        return 'The reply took too long. Please try again.';
    }
  }
  if (error is! DioException && error is! ChatStreamError) {
    return 'Something went wrong. Please try again.';
  }
  final status = switch (error) {
    DioException(:final response) => response?.statusCode,
    ChatStreamError(:final status) => status,
    _ => null,
  };
  return switch (status) {
    401 => 'Your session expired. Sign out and sign in again.',
    403 => 'This action isn’t available for your account.',
    413 => 'This file is too large.',
    415 => 'This file format isn’t supported.',
    422 => 'No readable text or clear speech was detected.',
    429 => 'You reached today’s limit. Try again tomorrow.',
    503 => 'The service is temporarily unavailable. Please try again.',
    _ => 'Could not complete the request. Please try again.',
  };
}

/// Short-lived, server-owned Live Call session credentials.
///
/// The token is one-use and must be kept in memory only. It is never logged,
/// sent to analytics, or included in user-visible errors.
class LiveCallSessionInfo {
  const LiveCallSessionInfo({
    required this.token,
    required this.model,
    required this.newSessionExpireTime,
    required this.expireTime,
    this.manualActivity = false,
    this.voice,
    this.captureId,
  });

  final String token;
  final String model;
  final DateTime newSessionExpireTime;
  final DateTime expireTime;

  /// The voice the Worker applied, when it says; null from a Worker that
  /// does not report it (today it pins Sulafat).
  final String? voice;

  /// True only for an exact `activityDetection: "manual"`; a missing or
  /// unknown value means the provider's automatic detection.
  final bool manualActivity;
  final String? captureId;

  factory LiveCallSessionInfo.fromJson(Json json) {
    if (json
        case {
          'token': final String token,
          'model': final String model,
          'newSessionExpireTime': final String newSessionExpireTime,
          'expireTime': final String expireTime,
        }
        when token.isNotEmpty && model.isNotEmpty) {
      return LiveCallSessionInfo(
        token: token,
        model: model,
        newSessionExpireTime: DateTime.parse(newSessionExpireTime),
        expireTime: DateTime.parse(expireTime),
        manualActivity: json['activityDetection'] == 'manual',
        captureId: json['captureId'] as String?,
        voice: json['voice'] is String && (json['voice'] as String).isNotEmpty
            ? json['voice'] as String
            : null,
      );
    }
    throw const FormatException('Invalid live call session response.');
  }
}

/// Journal saves have two extra server-side refusals: the free 10-prayer cap, and a save-key
/// conflict when a retry reuses the key of an earlier attempt with edited content.
String prayerSaveError(Object error) {
  if (error is DioException) {
    switch (error.response?.statusCode) {
      case 403:
        return 'Your journal is full. Free accounts can save up to 10 prayers. '
            'Mark one answered or remove one, then try again.';
      case 409:
        return 'This prayer may already be saved from the earlier attempt, '
            'with the original text. Your changes are still here and were not applied.';
    }
  }
  return requestError(error);
}
