import 'dart:convert';
import 'dart:io' show File, FileMode, Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute, kDebugMode, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'bible/bible_models.dart';
import 'chat_suggestions.dart';
import 'chat_time.dart';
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

class CreditPlanDefaults {
  static const int freeDailyCredits = 3;
  static const int plusWeeklyCredits = 140;
  static const int plusDailyCapCredits = 40;
  static const int textCost = 1;
  static const int mediaCost = 2;
}

class CreditBalance {
  const CreditBalance({
    required this.totalAvailable,
    required this.planRemaining,
    required this.planLimit,
    this.dailyCapRemaining,
    this.dailyCapLimit,
    this.bonusRemaining = 0,
    this.planResetAt,
    this.dailyCapResetAt,
    this.costText,
    this.costMedia,
  });

  final int totalAvailable;
  final int planRemaining;
  final int planLimit;
  final int? dailyCapRemaining;
  final int? dailyCapLimit;
  final int bonusRemaining;
  final DateTime? planResetAt;
  final DateTime? dailyCapResetAt;
  final int? costText;
  final int? costMedia;

  factory CreditBalance.fromJson(Json json) => CreditBalance(
    totalAvailable: (json['totalAvailable'] as num?)?.toInt() ?? 0,
    planRemaining: (json['planRemaining'] as num?)?.toInt() ?? 0,
    planLimit: (json['planLimit'] as num?)?.toInt() ?? 0,
    dailyCapRemaining: (json['dailyCapRemaining'] as num?)?.toInt(),
    dailyCapLimit: (json['dailyCapLimit'] as num?)?.toInt(),
    bonusRemaining: (json['bonusRemaining'] as num?)?.toInt() ?? 0,
    planResetAt: parseServerTimestamp(json['planResetAt'] ?? json['resetAt']),
    dailyCapResetAt: parseServerTimestamp(json['dailyCapResetAt']),
    costText: (json['costText'] as num? ?? json['textCost'] as num?)?.toInt(),
    costMedia:
        (json['costMedia'] as num? ?? json['mediaCost'] as num?)?.toInt(),
  );
}

class CreditPackInfo {
  const CreditPackInfo({
    required this.id,
    required this.productId,
    required this.freeCredits,
    required this.plusCredits,
  });

  final String id;
  final String productId;
  final int freeCredits;
  final int plusCredits;

  factory CreditPackInfo.fromJson(Json json) => CreditPackInfo(
    id: json['id'] as String? ?? '',
    productId: json['productId'] as String? ?? '',
    freeCredits: (json['freeCredits'] as num?)?.toInt() ?? 0,
    plusCredits: (json['plusCredits'] as num?)?.toInt() ?? 0,
  );
}

class TierLimits {
  const TierLimits({
    required this.dailyText,
    required this.monthlyText,
    required this.dailyMedia,
    required this.monthlyMedia,
    required this.activePrayers,
  });

  final int dailyText;
  final int monthlyText;
  final int dailyMedia;
  final int monthlyMedia;
  final int activePrayers;

  static const defaultFree = TierLimits(
    dailyText: 5,
    monthlyText: 100,
    dailyMedia: 1,
    monthlyMedia: 20,
    activePrayers: 10,
  );

  static const defaultPlus = TierLimits(
    dailyText: 25,
    monthlyText: 500,
    dailyMedia: 5,
    monthlyMedia: 100,
    activePrayers: 100,
  );

  factory TierLimits.fromJson(Json? json, TierLimits fallback) {
    if (json == null) return fallback;
    return TierLimits(
      dailyText: (json['dailyText'] as num?)?.toInt() ?? fallback.dailyText,
      monthlyText:
          (json['monthlyText'] as num?)?.toInt() ?? fallback.monthlyText,
      dailyMedia: (json['dailyMedia'] as num?)?.toInt() ?? fallback.dailyMedia,
      monthlyMedia:
          (json['monthlyMedia'] as num?)?.toInt() ?? fallback.monthlyMedia,
      activePrayers:
          (json['activePrayers'] as num?)?.toInt() ?? fallback.activePrayers,
    );
  }
}

class UsageSnapshot {
  const UsageSnapshot({
    required this.plan,
    required this.isPro,
    required this.dailyTextRemaining,
    required this.dailyTextLimit,
    required this.monthlyTextRemaining,
    required this.monthlyTextLimit,
    required this.dailyMediaRemaining,
    required this.dailyMediaLimit,
    required this.monthlyMediaRemaining,
    required this.monthlyMediaLimit,
    this.activePrayersCount = 0,
    this.activePrayersLimit = 10,
    this.dailyResetAt,
    this.monthlyResetAt,
    this.credits,
  });

  final String plan;
  final bool isPro;
  final int dailyTextRemaining;
  final int dailyTextLimit;
  final int monthlyTextRemaining;
  final int monthlyTextLimit;
  final int dailyMediaRemaining;
  final int dailyMediaLimit;
  final int monthlyMediaRemaining;
  final int monthlyMediaLimit;
  final int activePrayersCount;
  final int activePrayersLimit;
  final DateTime? dailyResetAt;
  final DateTime? monthlyResetAt;
  final CreditBalance? credits;

  int get effectiveTextRemaining => dailyTextRemaining < monthlyTextRemaining
      ? dailyTextRemaining
      : monthlyTextRemaining;

  int get effectiveMediaRemaining => dailyMediaRemaining < monthlyMediaRemaining
      ? dailyMediaRemaining
      : monthlyMediaRemaining;

  factory UsageSnapshot.fromJson(Json json) {
    final isPlus = json['plan'] == 'plus' || json['isPro'] == true;
    final defaults = isPlus ? TierLimits.defaultPlus : TierLimits.defaultFree;
    final remText = (json['remainingText'] as num?)?.toInt();
    final remMedia = (json['remainingMedia'] as num?)?.toInt();
    final creditsJson = json['credits'];
    return UsageSnapshot(
      plan: isPlus ? 'plus' : 'free',
      isPro: isPlus,
      dailyTextRemaining:
          (json['dailyTextRemaining'] as num?)?.toInt() ??
          remText ??
          defaults.dailyText,
      dailyTextLimit:
          (json['dailyTextLimit'] as num?)?.toInt() ?? defaults.dailyText,
      monthlyTextRemaining:
          (json['monthlyTextRemaining'] as num?)?.toInt() ??
          remText ??
          defaults.monthlyText,
      monthlyTextLimit:
          (json['monthlyTextLimit'] as num?)?.toInt() ?? defaults.monthlyText,
      dailyMediaRemaining:
          (json['dailyMediaRemaining'] as num?)?.toInt() ??
          remMedia ??
          defaults.dailyMedia,
      dailyMediaLimit:
          (json['dailyMediaLimit'] as num?)?.toInt() ?? defaults.dailyMedia,
      monthlyMediaRemaining:
          (json['monthlyMediaRemaining'] as num?)?.toInt() ??
          remMedia ??
          defaults.monthlyMedia,
      monthlyMediaLimit:
          (json['monthlyMediaLimit'] as num?)?.toInt() ?? defaults.monthlyMedia,
      activePrayersCount: (json['activePrayersCount'] as num?)?.toInt() ?? 0,
      activePrayersLimit:
          (json['activePrayersLimit'] as num?)?.toInt() ??
          defaults.activePrayers,
      dailyResetAt: parseServerTimestamp(json['dailyResetAt']),
      monthlyResetAt: parseServerTimestamp(json['monthlyResetAt']),
      credits: creditsJson is Map<String, dynamic>
          ? CreditBalance.fromJson(creditsJson)
          : null,
    );
  }
}

class BillingStatus {
  const BillingStatus({
    required this.sellingEnabled,
    required this.pricePhase,
    required this.launchPrices,
    required this.plan,
    required this.isPro,
    required this.status,
    this.store,
    this.storefront,
    this.proExpiresAt,
    this.periodStart,
    this.periodEnd,
    this.willRenew = false,
    this.timezone,
    this.activeTimezone = 'UTC',
    this.safetySuppressed = false,
    this.safetySuppressedUntil,
    this.paywallSeen = false,
    this.offerEligible = false,
    this.firstChatOfferEligible = false,
    this.verificationDegraded = false,
    this.freeLimits = TierLimits.defaultFree,
    this.plusLimits = TierLimits.defaultPlus,
    this.usage,
    this.creditsEnabled = false,
    this.creditPacks = const [],
    this.plusWeeklyCredits,
    this.plusDailyCapCredits,
    this.textCreditCost,
    this.mediaCreditCost,
  });

  final bool sellingEnabled;
  final String pricePhase;
  final Map<String, double> launchPrices;
  final String plan;
  final bool isPro;
  final String status;
  final String? store;
  final String? storefront;
  final DateTime? proExpiresAt;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final bool willRenew;
  final String? timezone;
  final String activeTimezone;
  final bool safetySuppressed;
  final DateTime? safetySuppressedUntil;
  final bool paywallSeen;
  final bool offerEligible;
  final bool firstChatOfferEligible;
  final bool verificationDegraded;
  final TierLimits freeLimits;
  final TierLimits plusLimits;
  final UsageSnapshot? usage;
  final bool creditsEnabled;
  final List<CreditPackInfo> creditPacks;
  final int? plusWeeklyCredits;
  final int? plusDailyCapCredits;
  final int? textCreditCost;
  final int? mediaCreditCost;

  BillingStatus copyWith({
    String? plan,
    bool? isPro,
    bool? paywallSeen,
    bool? firstChatOfferEligible,
    UsageSnapshot? usage,
  }) => BillingStatus(
    sellingEnabled: sellingEnabled,
    pricePhase: pricePhase,
    launchPrices: launchPrices,
    plan: plan ?? this.plan,
    isPro: isPro ?? this.isPro,
    status: status,
    store: store,
    storefront: storefront,
    proExpiresAt: proExpiresAt,
    periodStart: periodStart,
    periodEnd: periodEnd,
    willRenew: willRenew,
    timezone: timezone,
    activeTimezone: activeTimezone,
    safetySuppressed: safetySuppressed,
    safetySuppressedUntil: safetySuppressedUntil,
    paywallSeen: paywallSeen ?? this.paywallSeen,
    offerEligible: offerEligible,
    firstChatOfferEligible:
        firstChatOfferEligible ?? this.firstChatOfferEligible,
    verificationDegraded: verificationDegraded,
    freeLimits: freeLimits,
    plusLimits: plusLimits,
    usage: usage ?? this.usage,
    creditsEnabled: creditsEnabled,
    creditPacks: creditPacks,
    plusWeeklyCredits: plusWeeklyCredits,
    plusDailyCapCredits: plusDailyCapCredits,
    textCreditCost: textCreditCost,
    mediaCreditCost: mediaCreditCost,
  );

  factory BillingStatus.fromJson(Json json) {
    final launchRaw = json['launchPrices'];
    final launchMap = <String, double>{};
    if (launchRaw is Map) {
      for (final entry in launchRaw.entries) {
        if (entry.value is num) {
          launchMap['${entry.key}'.toUpperCase()] = (entry.value as num)
              .toDouble();
        }
      }
    }
    final limitsJson = json['limits'] as Map?;
    final plusJson = limitsJson?['plus'] as Map?;
    final creditConfig =
        (json['creditConfig'] ?? json['creditsConfig']) as Map?;
    final usageJson = json['usage'];
    final rawPacks = json['creditPacks'];
    final creditPacks = rawPacks is List
        ? List<CreditPackInfo>.unmodifiable([
            for (final item in rawPacks)
              if (item is Map<String, dynamic>) CreditPackInfo.fromJson(item),
          ])
        : const <CreditPackInfo>[];
    return BillingStatus(
      sellingEnabled: json['sellingEnabled'] == true,
      pricePhase: json['pricePhase'] == 'reduced' ? 'reduced' : 'launch',
      launchPrices: launchMap,
      plan: json['plan'] == 'plus' || json['isPro'] == true ? 'plus' : 'free',
      isPro: json['isPro'] == true,
      status: json['status'] as String? ?? 'none',
      store: json['store'] as String?,
      storefront: json['storefront'] as String?,
      proExpiresAt: parseServerTimestamp(json['proExpiresAt']),
      periodStart: parseServerTimestamp(json['periodStart']),
      periodEnd: parseServerTimestamp(json['periodEnd']),
      willRenew: json['willRenew'] == true,
      timezone: json['timezone'] as String?,
      activeTimezone: json['activeTimezone'] as String? ?? 'UTC',
      safetySuppressed: json['safetySuppressed'] == true,
      safetySuppressedUntil: parseServerTimestamp(
        json['safetySuppressedUntil'],
      ),
      paywallSeen: json['paywallSeen'] == true,
      offerEligible: json['offerEligible'] == true,
      firstChatOfferEligible: json['firstChatOfferEligible'] == true,
      verificationDegraded: json['verificationDegraded'] == true,
      freeLimits: TierLimits.fromJson(
        limitsJson?['free'] as Json?,
        TierLimits.defaultFree,
      ),
      plusLimits: TierLimits.fromJson(
        limitsJson?['plus'] as Json?,
        TierLimits.defaultPlus,
      ),
      usage: usageJson is Map<String, dynamic>
          ? UsageSnapshot.fromJson(usageJson)
          : null,
      creditsEnabled: json['creditsEnabled'] == true,
      creditPacks: creditPacks,
      plusWeeklyCredits:
          (creditConfig?['plusWeeklyCredits'] as num? ??
                  plusJson?['weeklyCredits'] as num?)
              ?.toInt(),
      plusDailyCapCredits:
          (creditConfig?['plusDailyCapCredits'] as num? ??
                  plusJson?['dailyCapCredits'] as num?)
              ?.toInt(),
      textCreditCost:
          (creditConfig?['textCost'] as num? ??
                  creditConfig?['textCreditCost'] as num?)
              ?.toInt(),
      mediaCreditCost:
          (creditConfig?['mediaCost'] as num? ??
                  creditConfig?['mediaCreditCost'] as num?)
              ?.toInt(),
    );
  }
}

class QuotaExceededException implements Exception {
  const QuotaExceededException({
    required this.limitKind,
    required this.plan,
    required this.offerEligible,
    required this.isMedia,
    this.code,
    this.packsAvailable = false,
    this.resetAt,
    this.usage,
    this.message,
  });

  final String limitKind; // 'daily' | 'monthly' | 'weekly' | 'daily_cap'
  final String plan; // 'free' | 'plus'
  final bool offerEligible;
  final bool isMedia;
  final String? code;
  final bool packsAvailable;
  final DateTime? resetAt;
  final UsageSnapshot? usage;
  final String? message;

  static String normalizeLimitKind(String raw) => switch (raw) {
    'monthly' => 'monthly',
    'weekly' => 'weekly',
    'daily_cap' => 'daily_cap',
    _ => 'daily',
  };

  static QuotaExceededException? maybeFromPayload(
    Object? data, {
    required bool isMedia,
  }) {
    if (data is! Map) return null;
    final code = data['code'] as String?;
    final plan = data['plan'] == 'plus' ? 'plus' : 'free';
    final limitKindRaw = data['limitKind'];
    if (limitKindRaw is! String && code != 'credits_exhausted') return null;
    final limitKind = limitKindRaw is String
        ? normalizeLimitKind(limitKindRaw)
        : (plan == 'plus' ? 'weekly' : 'daily');
    final usageRaw = data['usage'];
    return QuotaExceededException(
      code: code,
      limitKind: limitKind,
      plan: plan,
      offerEligible: data['offerEligible'] == true,
      packsAvailable: data['packsAvailable'] == true,
      isMedia: isMedia,
      resetAt: parseServerTimestamp(data['resetAt']),
      usage: usageRaw is Map<String, dynamic>
          ? UsageSnapshot.fromJson(usageRaw)
          : null,
      message: data['error'] as String?,
    );
  }
}

class PrayerLimitException implements Exception {
  const PrayerLimitException({
    required this.plan,
    required this.activeLimit,
    required this.offerEligible,
  });

  final String plan;
  final int activeLimit;
  final bool offerEligible;

  static PrayerLimitException? maybeFromPayload(Object? data) {
    if (data is! Map) return null;
    if (data['code'] != 'prayer_limit_reached') return null;
    return PrayerLimitException(
      plan: data['plan'] == 'plus' ? 'plus' : 'free',
      activeLimit: (data['activeLimit'] as num?)?.toInt() ?? 10,
      offerEligible: data['offerEligible'] == true,
    );
  }
}

class ChatStreamError implements Exception {
  const ChatStreamError(
    this.status, {
    this.code,
    this.limitKind,
    this.resetAt,
    this.plan,
    this.offerEligible = false,
    this.packsAvailable = false,
    this.usage,
    this.message,
  });

  final int status;
  final String? code;
  final String? limitKind;
  final DateTime? resetAt;
  final String? plan;
  final bool offerEligible;
  final bool packsAvailable;
  final UsageSnapshot? usage;
  final String? message;

  QuotaExceededException? toQuotaExceeded({bool isMedia = false}) {
    if (status != 429) return null;
    final rawKind = limitKind ??
        (code == 'credits_exhausted'
            ? (plan == 'plus' ? 'weekly' : 'daily')
            : null);
    if (rawKind == null) return null;
    return QuotaExceededException(
      code: code,
      limitKind: QuotaExceededException.normalizeLimitKind(rawKind),
      plan: plan == 'plus' ? 'plus' : 'free',
      offerEligible: offerEligible,
      packsAvailable: packsAvailable,
      isMedia: isMedia,
      resetAt: resetAt,
      usage: usage,
      message: message,
    );
  }
}

class WorkerApi {
  WorkerApi(Dio dio, Future<String?> Function() idToken)
    : _dio = dio,
      _idToken = idToken {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          try {
            final token = await idToken();
            if (token == null || token.isEmpty)
              throw StateError('Sign in to continue.');
            options.headers['Authorization'] = 'Bearer $token';
            if (!kIsWeb) {
              if (Platform.isAndroid) {
                options.headers['x-companion-platform'] = 'android';
              } else if (Platform.isIOS) {
                options.headers['x-companion-platform'] = 'ios';
              }
            }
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
  final Future<String?> Function() _idToken;

  /// Whether a Worker base URL is configured for WebSocket relay connections.
  bool get hasRelayUrl => _dio.options.baseUrl.trim().isNotEmpty;

  /// WebSocket URI for `GET /v1/live-call/relay`.
  Uri liveCallRelayUri({String? voice}) {
    final rawBase = _dio.options.baseUrl.trim();
    if (rawBase.isEmpty) {
      throw StateError('Worker base URL is not configured.');
    }
    final base = Uri.parse(rawBase);
    final scheme = switch (base.scheme.toLowerCase()) {
      'https' => 'wss',
      'http' => 'ws',
      final other => other,
    };
    final baseSegments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final trimmedVoice = voice?.trim();
    final query = <String, String>{
      ...base.queryParameters,
      if (trimmedVoice != null && trimmedVoice.isNotEmpty) 'voice': trimmedVoice,
    };
    return base.replace(
      scheme: scheme,
      pathSegments: [...baseSegments, 'v1', 'live-call', 'relay'],
      queryParameters: query.isEmpty ? null : query,
    );
  }

  /// Authorization and platform headers for opening `GET /v1/live-call/relay`.
  Future<Map<String, String>> liveCallRelayHeaders() async {
    final token = await _idToken();
    if (token == null || token.isEmpty) {
      throw StateError('Sign in to continue.');
    }
    return <String, String>{
      'Authorization': 'Bearer $token',
      if (!kIsWeb && Platform.isAndroid) 'x-companion-platform': 'android',
      if (!kIsWeb && Platform.isIOS) 'x-companion-platform': 'ios',
    };
  }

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
    String? clientTurnId,
  }) async {
    try {
      return (await _dio.post<Json>(
        '/v1/chat',
        data: _chatRequest(message, conversationId, mood, language),
        options: Options(headers: _chatTurnHeaders(clientTurnId)),
      )).data!;
    } on DioException catch (error) {
      throw _rethrowTypedLimit(error, isMedia: false);
    }
  }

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
    String? clientTurnId,
  }) async {
    try {
      return (await _dio.post<Json>(
        '/v1/chat',
        data: {
          ..._chatRequest(message, conversationId, mood, language),
          'suggestion': {'id': suggestionId, 'catalogVersion': catalogVersion},
        },
        options: Options(headers: _chatTurnHeaders(clientTurnId)),
      )).data!;
    } on DioException catch (error) {
      throw _rethrowTypedLimit(error, isMedia: false);
    }
  }

  Future<Json> streamChat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
    required CancelToken cancelToken,
    required void Function(ChatStage) onStage,
  }) async {
    try {
      final response = await _dio.post<ResponseBody>(
        '/v1/chat',
        data: _chatRequest(message, conversationId, mood, language),
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            'Accept': 'text/event-stream',
            ..._chatTurnHeaders(clientTurnId),
          },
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
    } on DioException catch (error) {
      throw _rethrowTypedLimit(error, isMedia: false);
    }
  }

  static Map<String, String> _chatTurnHeaders(String? clientTurnId) => {
    if (clientTurnId != null) 'X-Client-Turn-Id': clientTurnId,
  };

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
              final usageRaw = payload['usage'];
              throw ChatStreamError(
                status,
                code: code is String ? code : null,
                limitKind: payload['limitKind'] as String?,
                resetAt: parseServerTimestamp(payload['resetAt']),
                plan: payload['plan'] as String?,
                offerEligible: payload['offerEligible'] == true,
                packsAvailable: payload['packsAvailable'] == true,
                usage: usageRaw is Map<String, dynamic>
                    ? UsageSnapshot.fromJson(usageRaw)
                    : null,
                message: payload['error'] as String?,
              );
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
  ]) async {
    try {
      return (await _dio.post<Json>(
        route,
        data: FormData.fromMap({
          field: file,
          if (id != null) 'conversationId': id,
          if (language != null) 'language': language,
          if (prompt != null && prompt.isNotEmpty) 'prompt': prompt,
        }),
      )).data!;
    } on DioException catch (error) {
      throw _rethrowTypedLimit(error, isMedia: true);
    }
  }

  static Object _rethrowTypedLimit(
    DioException error, {
    required bool isMedia,
  }) {
    final res = error.response;
    if (res?.statusCode == 429) {
      final typed = QuotaExceededException.maybeFromPayload(
        res?.data,
        isMedia: isMedia,
      );
      if (typed != null) return typed;
    }
    return error;
  }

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

  Future<void> addPrayer(String title, String body, {String? saveKey}) async {
    try {
      await _dio.post<void>(
        '/v1/prayers',
        data: {
          'title': title,
          'body': body,
          if (saveKey != null) 'saveKey': saveKey,
        },
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 403) {
        final typed = PrayerLimitException.maybeFromPayload(
          error.response?.data,
        );
        if (typed != null) throw typed;
      }
      rethrow;
    }
  }

  Future<Json> resolveScripture(String reference) async =>
      (await _dio.post<Json>(
        '/v1/scripture/resolve',
        data: {'reference': reference},
      )).data!;

  Future<void> updatePrayer(String id, bool answered) async {
    try {
      await _dio.patch<void>(
        '/v1/prayers/${Uri.encodeComponent(id)}',
        data: {'status': answered ? 'answered' : 'active'},
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 403) {
        final typed = PrayerLimitException.maybeFromPayload(
          error.response?.data,
        );
        if (typed != null) throw typed;
      }
      rethrow;
    }
  }

  Future<BillingStatus> billingStatus({String? storefront}) async =>
      BillingStatus.fromJson(
        (await _dio.get<Json>(
          '/v1/billing/status',
          queryParameters: storefront == null
              ? null
              : {'storefront': storefront},
        )).data!,
      );

  Future<BillingStatus> refreshBilling({
    String? storefront,
    String? currencyCode,
    String? platform,
  }) async => BillingStatus.fromJson(
    (await _dio.post<Json>(
      '/v1/billing/refresh',
      data: {
        if (storefront != null) 'storefront': storefront,
        if (currencyCode != null) 'currencyCode': currencyCode,
        if (platform != null) 'platform': platform,
      },
      options: Options(contentType: Headers.jsonContentType),
    )).data!,
  );

  Future<void> recordPaywallImpression({
    required String source,
    String? storefront,
    String? platform,
  }) async {
    await _dio.post<void>(
      '/v1/billing/paywall-impression',
      data: {
        'source': source,
        if (storefront != null) 'storefront': storefront,
        if (platform != null) 'platform': platform,
      },
      options: Options(contentType: Headers.jsonContentType),
    );
  }

  Future<Json> syncCredits() async =>
      (await _dio.post<Json>('/v1/billing/credits/sync')).data ?? const {};

  Future<Json> deleteAccount() async =>
      (await _dio.delete<Json>('/v1/account')).data ?? const {'deleted': true};

  Future<void> deletePrayer(String id) =>
      _dio.delete<void>('/v1/prayers/${Uri.encodeComponent(id)}');

  Future<Json?> liveCallReviewedStarter(String message) async =>
      (await _dio.post<Json>(
        '/v1/live-call/reviewed-starter',
        data: {'message': message},
        options: Options(contentType: Headers.jsonContentType),
      )).data;

  Future<bool> liveCallReviewedAvailable() async {
    try {
      final response = await _dio.get<Json>('/v1/live-call/reviewed-starter');
      return response.data?['manualActivity'] == true;
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return false;
      rethrow;
    }
  }

  Future<String?> liveCallReviewedFollowUp(
    String message,
    List<String> earlierReplies,
  ) async {
    try {
      final response = await _dio.post<Json>(
        '/v1/live-call/reviewed-follow-up',
        data: {'message': message, 'earlierReplies': earlierReplies},
        options: Options(
          contentType: Headers.jsonContentType,
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final reply = response.data?['reply'];
      if (reply is String && reply.trim().isNotEmpty) return reply;
      throw const FormatException('Live Call follow-up response was empty.');
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      rethrow;
    }
  }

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

  // ── Bible Reader API ───────────────────────────────────────────────────────

  Never _throwBibleError(DioException error, {bool featureOffOn404 = false}) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    String? code;
    if (data is Map) {
      final raw = data['code'] ?? data['error'];
      if (raw is String) code = raw;
    }
    if (status == 404) {
      if (featureOffOn404) throw const BibleFeatureDisabledException();
      throw const BibleNotFoundException();
    }
    if (status == 403 && code == 'bible_offline_not_allowed') {
      throw const BibleOfflineNotAllowedException();
    }
    if (status == 409 && code == 'bible_annotation_limit') {
      throw const BibleAnnotationLimitException();
    }
    if (status == 429) {
      if (code == 'bible_download_limit') {
        throw const BibleDownloadLimitException();
      }
      final retryHeader = error.response?.headers.value('retry-after');
      final retry = int.tryParse(retryHeader ?? '') ?? 60;
      throw BibleRateLimitException(retryAfterSeconds: retry.clamp(1, 300));
    }
    throw error;
  }

  Future<BibleVersionsCatalog> bibleVersions() async {
    try {
      final response = await _dio.get<Json>('/v1/bible/versions');
      final data = response.data;
      if (data == null) throw const BibleFormatException('Empty versions payload');
      return BibleVersionsCatalog.fromJson(data);
    } on DioException catch (e) {
      _throwBibleError(e, featureOffOn404: true);
    }
  }

  /// Returns `null` when [etag] matches and the server responds with `304`.
  Future<BibleChapter?> bibleChapter(
    String versionId,
    String book,
    int chapter, {
    String? etag,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        '/v1/bible/${Uri.encodeComponent(versionId)}/${Uri.encodeComponent(book)}/$chapter',
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            if (etag != null && etag.isNotEmpty) 'If-None-Match': etag,
          },
          validateStatus: (status) =>
              status != null && ((status >= 200 && status < 300) || status == 304),
        ),
      );
      if (response.statusCode == 304) return null;
      final resEtag = response.headers.value('etag');
      final body = response.data;
      if (body is String) {
        if (body.length > 50000) {
          return await compute(
            _parseChapterInIsolate,
            (raw: body, etag: resEtag),
          );
        }
        return parseChapterJsonString(body, etag: resEtag);
      }
      if (body is Map) {
        return BibleChapter.fromJson(
          Map<String, dynamic>.from(body),
          etag: resEtag,
        );
      }
      throw const BibleFormatException('Unexpected chapter response type');
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<BibleSearchPage> bibleSearch(
    String version,
    String query, {
    String scope = 'all',
    int limit = 25,
    String? cursor,
  }) async {
    try {
      final response = await _dio.get<Json>(
        '/v1/bible/search',
        queryParameters: {
          'version': version,
          'q': query,
          'scope': scope,
          'limit': limit.toString(),
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
      );
      final data = response.data;
      if (data == null) throw const BibleFormatException('Empty search payload');
      return BibleSearchPage.fromJson(data);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<void> bibleDownload(
    String versionId,
    File target, {
    int resumeFrom = 0,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    try {
      final response = await _dio.get<ResponseBody>(
        '/v1/bible/${Uri.encodeComponent(versionId)}/download',
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: const Duration(minutes: 5),
          headers: {
            if (resumeFrom > 0) 'Range': 'bytes=$resumeFrom-',
          },
          validateStatus: (status) =>
              status != null && (status == 200 || status == 206),
        ),
      );
      final body = response.data;
      if (body == null) throw const BibleFormatException('Empty download stream');
      final isPartial = response.statusCode == 206 && resumeFrom > 0;
      final contentLen =
          int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
      final total = isPartial ? resumeFrom + contentLen : contentLen;
      if (!target.parent.existsSync()) {
        target.parent.createSync(recursive: true);
      }
      final sink = target.openWrite(
        mode: isPartial ? FileMode.append : FileMode.write,
      );
      var received = isPartial ? resumeFrom : 0;
      try {
        await for (final chunk in body.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      _throwBibleError(e);
    }
  }

  Future<({List<BibleAnnotation> items, int serverTime})> bibleAnnotations({
    int since = 0,
  }) async {
    try {
      final response = await _dio.get<Json>(
        '/v1/bible/annotations',
        queryParameters: {'since': since.toString()},
      );
      final data = response.data;
      if (data == null) {
        throw const BibleFormatException('Empty annotations payload');
      }
      final rawItems = data['items'];
      if (rawItems is! List) {
        throw const BibleFormatException('Invalid annotations items list');
      }
      final items = rawItems
          .map((e) => BibleAnnotation.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(growable: false);
      final serverTime = (data['serverTime'] as num?)?.toInt() ?? since;
      return (items: items, serverTime: serverTime);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<({List<BibleAnnotation> items, int serverTime})> syncBibleAnnotations(
    List<BibleAnnotation> items,
  ) async {
    try {
      final response = await _dio.post<Json>(
        '/v1/bible/annotations/sync',
        data: {'items': [for (final i in items) i.toJson()]},
        options: Options(contentType: Headers.jsonContentType),
      );
      final data = response.data;
      if (data == null) {
        throw const BibleFormatException('Empty annotations sync payload');
      }
      final rawItems = data['items'];
      if (rawItems is! List) {
        throw const BibleFormatException('Invalid annotations sync items list');
      }
      final synced = rawItems
          .map((e) => BibleAnnotation.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(growable: false);
      final serverTime = (data['serverTime'] as num?)?.toInt() ?? 0;
      return (items: synced, serverTime: serverTime);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<BibleReadingState> bibleState() async {
    try {
      final response = await _dio.get<Json>('/v1/bible/state');
      final data = response.data;
      if (data == null) throw const BibleFormatException('Empty state payload');
      return BibleReadingState.fromJson(data);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<void> saveBibleState(BibleReadingState state) async {
    try {
      await _dio.put<void>(
        '/v1/bible/state',
        data: state.toServerJson(),
        options: Options(contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<void> addBibleHistory(String versionId, String book, int chapter) async {
    try {
      await _dio.post<void>(
        '/v1/bible/history',
        data: {'versionId': versionId, 'book': book, 'chapter': chapter},
        options: Options(contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<List<BiblePlan>> biblePlans() async {
    try {
      final response = await _dio.get<Json>('/v1/bible/plans');
      final data = response.data;
      if (data == null || data['plans'] is! List) {
        throw const BibleFormatException('Invalid plans payload');
      }
      return (data['plans'] as List)
          .map((e) => BiblePlan.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(growable: false);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<List<BiblePlanProgress>> biblePlanProgress() async {
    try {
      final response = await _dio.get<Json>('/v1/bible/plans/progress');
      final data = response.data;
      if (data == null || data['progress'] is! List) {
        throw const BibleFormatException('Invalid plan progress payload');
      }
      return (data['progress'] as List)
          .map(
            (e) =>
                BiblePlanProgress.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(growable: false);
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<void> saveBiblePlanProgress(BiblePlanProgress progress) async {
    try {
      await _dio.put<void>(
        '/v1/bible/plans/${Uri.encodeComponent(progress.planId)}/progress',
        data: {
          'startedOn': progress.startedOn,
          'completedDays': progress.completedDays,
        },
        options: Options(contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }

  Future<void> deleteBiblePlanProgress(String planId) async {
    try {
      await _dio.delete<void>(
        '/v1/bible/plans/${Uri.encodeComponent(planId)}/progress',
      );
    } on DioException catch (e) {
      _throwBibleError(e);
    }
  }
}

BibleChapter _parseChapterInIsolate(({String raw, String? etag}) args) =>
    parseChapterJsonString(args.raw, etag: args.etag);

String formatResetTime(DateTime? resetAt, {bool use24Hour = false}) {
  if (resetAt == null) return 'the next reset';
  final local = resetAt.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final targetDay = DateTime(local.year, local.month, local.day);
  final dayDiff = targetDay.difference(today).inDays;
  final timeText = formatLocalTime(local, use24Hour: use24Hour);
  if (dayDiff == 0) return 'today at $timeText';
  if (dayDiff == 1) return 'tomorrow at $timeText';
  return '${formatChatDateSeparator(local, now: now)} at $timeText';
}

String quotaLimitMessage(
  QuotaExceededException error, {
  bool use24Hour = false,
}) {
  final when = formatResetTime(error.resetAt, use24Hour: use24Hour);
  if (error.code == 'credits_exhausted') {
    final credits = error.usage?.credits;
    if (error.limitKind == 'daily_cap') {
      final dailyCap =
          credits?.dailyCapLimit ?? CreditPlanDefaults.plusDailyCapCredits;
      return "You've reached today's limit of $dailyCap credits. More are available $when.";
    }
    if (error.limitKind == 'weekly' || error.plan == 'plus') {
      final weeklyLimit =
          credits?.planLimit ?? CreditPlanDefaults.plusWeeklyCredits;
      return "You've used this week's $weeklyLimit credits. They refill $when.";
    }
    final freeLimit = credits?.planLimit ?? CreditPlanDefaults.freeDailyCredits;
    return "You've used today's $freeLimit free credits. They refill $when.";
  }
  final kind = error.limitKind == 'monthly' ? 'monthly' : 'daily';
  final mode = error.isMedia ? 'voice & photo' : 'text';
  return 'You reached your $kind $mode limit. Resets $when.';
}

class AccountDeleteReauthException implements Exception {
  const AccountDeleteReauthException();

  static const message =
      'Account not deleted. Please sign in again to confirm.';
}

String requestError(Object error) {
  if (error is AccountDeleteReauthException) {
    return AccountDeleteReauthException.message;
  }
  if (error is QuotaExceededException) return quotaLimitMessage(error);
  if (error is PrayerLimitException) return prayerLimitMessage(error);
  if (error is FormatException)
    return 'The reply was interrupted. Please try again.';
  if (error is ChatStreamError) {
    final quota = error.toQuotaExceeded();
    if (quota != null) return quotaLimitMessage(quota);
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

String prayerLimitMessage(PrayerLimitException error) {
  if (error.plan == 'plus') {
    return 'Your Plus journal is full (up to ${error.activeLimit} active prayers). '
        'Mark one answered or remove one, then try again.';
  }
  return 'Your journal is full. Free accounts can keep up to ${error.activeLimit} '
      'active prayers. Mark one answered or remove one, then try again.';
}

/// Journal saves have two extra server-side refusals: the active prayer cap,
/// and a save-key conflict when a retry reuses the key of an earlier attempt with edited content.
String prayerSaveError(Object error) {
  if (error is PrayerLimitException) return prayerLimitMessage(error);
  if (error is DioException) {
    switch (error.response?.statusCode) {
      case 403:
        final typed = PrayerLimitException.maybeFromPayload(
          error.response?.data,
        );
        if (typed != null) return prayerLimitMessage(typed);
        return 'Your journal is full. Free accounts can keep up to 10 active prayers. '
            'Mark one answered or remove one, then try again.';
      case 409:
        return 'This prayer may already be saved from the earlier attempt, '
            'with the original text. Your changes are still here and were not applied.';
    }
  }
  return requestError(error);
}
