import 'dart:async';
import 'dart:io';

import 'package:christian_companion_app/core/bible/bible_models.dart';
import 'package:christian_companion_app/core/chat_suggestions.dart';
import 'package:christian_companion_app/core/subscription.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:dio/dio.dart';

/// In-memory Worker client: same response shapes, no network traffic.
class FakeWorkerApi extends WorkerApi {
  FakeWorkerApi() : super(Dio(), () async => 'test-token');

  static const crisisKeyword = 'crisis';
  static const crisisGuidance =
      'I’m glad you told me. Your life matters. If you’re in immediate danger, '
      'contact local emergency services now if you can do so safely. If you can, '
      'reach out to someone safe who can be with you. A local crisis helpline can '
      'also support you right now.';
  static const normalReply = 'Here is a normal fixture reply.';
  static const voiceReply = 'Fixture voice reply';
  static const voiceTranscript = 'Fixture voice transcript';
  static const photoText =
      'The LORD is my shepherd; I shall not want. Psalm 23:1';
  static const photoReply =
      'This page pictures God as a shepherd who cares for his flock.';
  static const bsbPsalm = 'The LORD is my shepherd; I shall not want.';

  int chatCalls = 0;
  final List<String?> chatTurnIds = [];
  int voiceCalls = 0;
  int visionCalls = 0;
  int prayerSaveCalls = 0;
  int liveCallSessionCalls = 0;
  final List<bool> manualActivityRequests = [];
  final List<String?> requestedVoices = [];
  final List<String?> resumeIds = [];
  String? appliedVoice;
  Object? liveCallSessionFailure;
  final List<String> uploadedVoicePaths = [];
  final List<Json> savedProfiles = [];
  final List<String> prayerSaveKeys = [];
  final List<Json> prayersStore = [];
  Object? chatFailure;
  Object? voiceFailure;
  Object? visionFailure;
  Object? saveFailure;

  /// Thrown after a save is stored: simulates a Worker write whose response was lost.
  Object? saveFailureAfterCommit;
  int _nextPrayerId = 0;

  @override
  Future<LiveCallSessionInfo> createLiveCallSession({
    bool requestManualActivity = false,
    String? voice,
    String? resumeId,
    bool capture = false,
  }) async {
    liveCallSessionCalls++;
    manualActivityRequests.add(requestManualActivity);
    requestedVoices.add(voice);
    resumeIds.add(resumeId);
    if (liveCallSessionFailure != null) throw liveCallSessionFailure!;
    return LiveCallSessionInfo(
      token: 'test-session-token-$liveCallSessionCalls',
      model: 'test-live-model',
      newSessionExpireTime: DateTime.utc(2030),
      expireTime: DateTime.utc(2030, 1, 1, 0, 5),
      voice: appliedVoice,
    );
  }

  @override
  Future<Json> chat(
    String message, {
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    chatCalls++;
    chatTurnIds.add(clientTurnId);
    if (chatFailure != null) throw chatFailure!;
    final crisis = message.toLowerCase().contains(crisisKeyword);
    return {
      'conversationId': 'test-conversation',
      'reply': crisis ? crisisGuidance : normalReply,
      'crisis': crisis,
      'suggestedPrayer': null,
      'citations': <Json>[
        if (!crisis)
          {
            'reference': 'John 1:1',
            'translation': 'BSB',
            'excerpt': 'In the beginning was the Word.',
          },
      ],
    };
  }

  /// Suggestion ids and catalog versions sent with [chatWithSuggestion], in order.
  final List<String> suggestionIds = [];
  final List<String> suggestionCatalogVersions = [];
  final List<String?> suggestionTurnIds = [];

  /// Optional scripted starter response handler for `fetchStarterSuggestions`.
  Future<StarterBatch?> Function()? starterSuggestionsHandler;
  int starterSuggestionCalls = 0;

  @override
  Future<StarterBatch?> fetchStarterSuggestions() async {
    starterSuggestionCalls++;
    final handler = starterSuggestionsHandler;
    if (handler != null) return handler();
    return null;
  }

  /// Simulates a Worker without the suggestion contract (strict schema 400).
  Object? suggestionFailure;

  @override
  Future<Json> chatWithSuggestion(
    String message, {
    required String suggestionId,
    required String catalogVersion,
    String? conversationId,
    String? mood,
    String? language,
    String? clientTurnId,
  }) async {
    suggestionIds.add(suggestionId);
    suggestionCatalogVersions.add(catalogVersion);
    suggestionTurnIds.add(clientTurnId);
    if (suggestionFailure != null) throw suggestionFailure!;
    return chat(
      message,
      conversationId: conversationId,
      mood: mood,
      language: language,
      clientTurnId: clientTurnId,
    );
  }

  @override
  Future<Json> voice(
    String path, {
    String? conversationId,
    String? language,
  }) async {
    voiceCalls++;
    uploadedVoicePaths.add(path);
    if (voiceFailure != null) throw voiceFailure!;
    return {
      'conversationId': 'test-conversation',
      'reply': voiceReply,
      'crisis': false,
      'transcript': voiceTranscript,
      'suggestedPrayer': null,
      'citations': <Json>[],
    };
  }

  @override
  Future<Json> vision(
    List<int> bytes, {
    String? conversationId,
    String? language,
    String? prompt,
  }) async {
    visionCalls++;
    if (visionFailure != null) throw visionFailure!;
    return {
      'conversationId': 'test-conversation',
      'reply': photoReply,
      'crisis': false,
      'extractedText': photoText,
      'passageCandidates': <String>['Psalm 23:1'],
      'suggestedPrayer': null,
      'citations': <Json>[],
    };
  }

  @override
  Future<Json> resolveScripture(String reference) async {
    final normalized = reference.trim();
    if (normalized == 'Psalm 23:1' || normalized == 'Psalm 23:1-6') {
      return {
        'verified': true,
        'translation': 'BSB',
        'reference': normalized,
        'text': bsbPsalm,
        'verses': [
          {'verse': 1, 'text': bsbPsalm},
        ],
      };
    }
    if (normalized == 'John 3:16') {
      return {
        'verified': true,
        'translation': 'BSB',
        'reference': 'John 3:16',
        'text':
            'For God so loved the world that He gave His one and only Son, '
            'that everyone who believes in Him shall not perish but have '
            'eternal life.',
        'verses': [
          {
            'verse': 16,
            'text':
                'For God so loved the world that He gave His one and only '
                'Son, that everyone who believes in Him shall not perish but '
                'have eternal life.',
          },
        ],
      };
    }
    return {
      'verified': false,
      'reference': normalized,
      'reason': 'not_in_local_source',
    };
  }

  @override
  Future<Json> devotional(String language) async => {
    'date': '2026-01-01',
    'language': 'en',
    'verse': {
      'reference': 'Psalm 23:1',
      'excerpt': 'The LORD is my shepherd; I shall not want.',
      'translation': 'BSB',
      'language': 'en',
    },
    'reflection': 'Fixture reflection.',
    'conversationStarter': 'What stood out to you?',
  };

  @override
  Future<Json> profile() async => {
    'displayName': null,
    'preferredLanguage': 'en',
    'denomination': 'general',
    'preferredTranslation': 'BSB',
  };

  @override
  Future<void> saveProfile(Json profile) async => savedProfiles.add(profile);

  @override
  Future<List<Json>> prayers(bool answered, {int offset = 0}) async =>
      prayersStore
          .where((row) => (row['status'] == 'answered') == answered)
          .toList();

  @override
  Future<void> addPrayer(String title, String body, {String? saveKey}) async {
    prayerSaveCalls++;
    prayerSaveKeys.add(saveKey ?? '');
    if (saveFailure != null) throw saveFailure!;
    // Mirror the Worker: the same key resolves to the stored row only while the save content is
    // unchanged. Edited content under a used key is a 409 conflict, never an overwrite or a copy.
    final matches = saveKey == null
        ? const <Json>[]
        : prayersStore.where((row) => row['saveKey'] == saveKey).toList();
    if (matches.isNotEmpty) {
      final stored = matches.first;
      if (stored['title'] == title && stored['body'] == body) return;
      throw DioException(
        requestOptions: RequestOptions(path: '/v1/prayers'),
        type: DioExceptionType.badResponse,
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/v1/prayers'),
          statusCode: 409,
          data: const {
            'error': 'Save key already used for a different prayer',
            'code': 'save_conflict',
          },
        ),
      );
    }
    prayersStore.insert(0, {
      'id': 'prayer-${_nextPrayerId++}',
      'title': title,
      'body': body,
      'status': 'active',
      if (saveKey != null) 'saveKey': saveKey,
    });
    if (saveFailureAfterCommit != null) throw saveFailureAfterCommit!;
  }

  Object? billingStatusFailure;
  Object? refreshBillingFailure;

  @override
  Future<void> updatePrayer(String id, bool answered) async {
    if (prayerUpdateFailure != null) throw prayerUpdateFailure!;
    for (final row in prayersStore) {
      if (row['id'] == id) row['status'] = answered ? 'answered' : 'active';
    }
  }

  Object? prayerUpdateFailure;

  @override
  Future<void> deletePrayer(String id) async =>
      prayersStore.removeWhere((row) => row['id'] == id);

  BillingStatus billingStatusResponse = const BillingStatus(
    sellingEnabled: false,
    pricePhase: 'launch',
    launchPrices: {'INR': 499, 'USD': 15},
    plan: 'free',
    isPro: false,
    status: 'none',
    usage: UsageSnapshot(
      plan: 'free',
      isPro: false,
      dailyTextRemaining: 5,
      dailyTextLimit: 5,
      monthlyTextRemaining: 100,
      monthlyTextLimit: 100,
      dailyMediaRemaining: 1,
      dailyMediaLimit: 1,
      monthlyMediaRemaining: 20,
      monthlyMediaLimit: 20,
      activePrayersCount: 0,
      activePrayersLimit: 10,
    ),
  );
  BillingStatus Function()? refreshBillingHandler;
  Json Function()? syncCreditsHandler;
  Object? syncCreditsFailure;
  int billingStatusCalls = 0;
  int billingRefreshCalls = 0;
  int syncCreditsCalls = 0;
  final List<String> paywallImpressions = [];
  bool deleteAccountCalled = false;

  @override
  Future<BillingStatus> billingStatus({String? storefront}) async {
    billingStatusCalls++;
    if (billingStatusFailure != null) throw billingStatusFailure!;
    return billingStatusResponse;
  }

  @override
  Future<BillingStatus> refreshBilling({
    String? storefront,
    String? currencyCode,
    String? platform,
  }) async {
    billingRefreshCalls++;
    if (refreshBillingFailure != null) throw refreshBillingFailure!;
    if (refreshBillingHandler != null) {
      billingStatusResponse = refreshBillingHandler!();
    }
    return billingStatusResponse;
  }

  @override
  Future<void> recordPaywallImpression({
    required String source,
    String? storefront,
    String? platform,
  }) async {
    paywallImpressions.add(source);
  }

  @override
  Future<Json> syncCredits() async {
    syncCreditsCalls++;
    if (syncCreditsFailure != null) throw syncCreditsFailure!;
    if (syncCreditsHandler != null) return syncCreditsHandler!();
    return const {'usage': null};
  }

  @override
  Future<Json> deleteAccount() async {
    deleteAccountCalled = true;
    return const {'deleted': true};
  }

  @override
  Future<BibleVersionsCatalog> bibleVersions() async =>
      throw const BibleFeatureDisabledException();

  @override
  Future<({List<BibleAnnotation> items, int serverTime})> bibleAnnotations({
    int since = 0,
  }) async => (items: const <BibleAnnotation>[], serverTime: since);

  @override
  Future<({List<BibleAnnotation> items, int serverTime})> syncBibleAnnotations(
    List<BibleAnnotation> items,
  ) async => (items: const <BibleAnnotation>[], serverTime: 0);

  @override
  Future<BibleReadingState> bibleState() async => const BibleReadingState();

  @override
  Future<void> saveBibleState(BibleReadingState state) async {}

  @override
  Future<void> addBibleHistory(String versionId, String book, int chapter) async {}

  @override
  Future<List<BiblePlan>> biblePlans() async => const [];

  @override
  Future<List<BiblePlanProgress>> biblePlanProgress() async => const [];

  @override
  Future<void> saveBiblePlanProgress(BiblePlanProgress progress) async {}

  @override
  Future<void> deleteBiblePlanProgress(String planId) async {}
}

class FakeStoreBillingClient implements StoreBillingClient {
  StoreOfferingProduct? product;
  List<StoreOfferingProduct> creditPacks = const [];
  PurchaseOutcome nextPurchaseOutcome = const PurchaseOutcome.completed();
  Future<PurchaseOutcome> Function(StoreOfferingProduct product)?
  purchaseHandler;
  PurchaseOutcome nextRestoreOutcome = const PurchaseOutcome.completed();
  String? storeManagementUrl;
  final List<String> boundUids = [];
  int unbindCalls = 0;
  int fetchProductCalls = 0;
  int fetchCreditPacksCalls = 0;
  int purchaseCalls = 0;
  int restoreCalls = 0;
  String? currentUid;

  @override
  Future<void> bindUser(String uid) async {
    currentUid = uid;
    boundUids.add(uid);
  }

  @override
  Future<void> unbindUser() async {
    unbindCalls++;
    currentUid = null;
  }

  @override
  Future<StoreOfferingProduct?> fetchMonthlyProduct() async {
    fetchProductCalls++;
    return product;
  }

  @override
  Future<List<StoreOfferingProduct>> fetchCreditPacks() async {
    fetchCreditPacksCalls++;
    return creditPacks;
  }

  @override
  Future<PurchaseOutcome> purchase(StoreOfferingProduct product) async {
    purchaseCalls++;
    if (purchaseHandler != null) return purchaseHandler!(product);
    return nextPurchaseOutcome;
  }

  @override
  Future<PurchaseOutcome> restore() async {
    restoreCalls++;
    return nextRestoreOutcome;
  }

  @override
  Future<String?> managementUrl() async => storeManagementUrl;
}

/// Recorder double. Uses synchronous file writes so it is safe inside
/// `testWidgets`, where awaiting real asynchronous I/O would hang.
class FakeVoiceNoteRecorder implements VoiceNoteRecorder {
  FakeVoiceNoteRecorder({
    this.permitted = true,
    this.startError,
    this.stopError,
  });

  bool permitted;
  Object? startError;
  Object? stopError;
  String? startedPath;
  int startCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;

  @override
  Future<bool> hasPermission() async => permitted;

  @override
  Future<void> start(String path) async {
    if (startError != null) throw startError!;
    startCalls++;
    startedPath = path;
    _touch(path);
  }

  @override
  Future<String?> stop() async {
    stopCalls++;
    if (stopError != null) throw stopError!;
    final path = startedPath;
    if (path == null) return null;
    _touch(path);
    return path;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }

  void _touch(String path) {
    final file = File(path);
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    if (!file.existsSync()) file.writeAsStringSync('fake-audio');
  }
}

/// Drives [VoiceNoteController.tickInterval] callbacks manually.
class ManualTickScheduler {
  final List<_ManualTimer> _timers = [];

  Timer call(Duration interval, void Function() onTick) {
    final timer = _ManualTimer(this, onTick);
    _timers.add(timer);
    return timer;
  }

  void tick([int times = 1]) {
    for (var i = 0; i < times; i++) {
      for (final timer in List<_ManualTimer>.of(_timers)) {
        timer.fire();
      }
    }
  }

  bool get hasActiveTimer => _timers.any((timer) => timer.isActive);

  void _remove(_ManualTimer timer) => _timers.remove(timer);
}

class _ManualTimer implements Timer {
  _ManualTimer(this._owner, this._onTick);

  final ManualTickScheduler _owner;
  final void Function() _onTick;
  bool _active = true;
  int _ticks = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _ticks;

  @override
  void cancel() {
    _active = false;
    _owner._remove(this);
  }

  void fire() {
    if (!_active) return;
    _ticks++;
    _onTick();
  }
}
