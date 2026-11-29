import 'dart:async';
import 'dart:io' show Directory, File;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/credits_intro.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/subscription.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/credit_pack_sheet.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

class _DelayedBillingWorkerApi extends FakeWorkerApi {
  Completer<BillingStatus>? pendingBillingStatus;

  @override
  Future<BillingStatus> billingStatus({String? storefront}) async {
    final pending = pendingBillingStatus;
    if (pending != null) {
      // Intercept: count the call ourselves and return the completer's future.
      billingStatusCalls++;
      pendingBillingStatus = null;
      return pending.future;
    }
    // Non-pending: delegate to super which increments billingStatusCalls.
    return super.billingStatus(storefront: storefront);
  }
}

class _FakeImageCompress extends UnsupportedFlutterImageCompress {
  @override
  Future<Uint8List?> compressWithFile(
    String path, {
    int minWidth = 1920,
    int minHeight = 1080,
    int inSampleSize = 1,
    int quality = 95,
    int rotate = 0,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
    int numberOfRetries = 5,
  }) async => Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
}

class _NoopVoiceNotePlayer implements VoiceNotePlayer {
  @override
  set onComplete(void Function()? callback) {}

  @override
  Future<void> dispose() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> play(String path) async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {}
}

const _smallPackInfo = CreditPackInfo(
  id: 'small',
  productId: 'credits_pack_small',
  freeCredits: 60,
  plusCredits: 100,
);

const _largePackInfo = CreditPackInfo(
  id: 'large',
  productId: 'credits_pack_large',
  freeCredits: 180,
  plusCredits: 300,
);

const _smallStoreProduct = StoreOfferingProduct(
  productId: 'credits_pack_small',
  price: 149,
  priceString: '₹149.00',
  currencyCode: 'INR',
  subscriptionPeriod: null,
  packageIdentifier: 'small',
);

const _largeStoreProduct = StoreOfferingProduct(
  productId: 'credits_pack_large',
  price: 399,
  priceString: '₹399.00',
  currencyCode: 'INR',
  subscriptionPeriod: null,
  packageIdentifier: 'large',
);

BillingStatus _creditStatus({
  bool sellingEnabled = true,
  bool creditsEnabled = true,
  String plan = 'free',
  bool isPro = false,
  bool safetySuppressed = false,
  bool offerEligible = true,
  List<CreditPackInfo> creditPacks = const [_smallPackInfo, _largePackInfo],
  UsageSnapshot? usage,
  CreditBalance? credits,
}) => BillingStatus(
  sellingEnabled: sellingEnabled,
  pricePhase: 'launch',
  launchPrices: const {'INR': 499, 'USD': 15},
  plan: plan,
  isPro: isPro,
  status: isPro ? 'active' : 'none',
  safetySuppressed: safetySuppressed,
  offerEligible: offerEligible && !isPro && !safetySuppressed && sellingEnabled,
  creditsEnabled: creditsEnabled,
  creditPacks: creditPacks,
  usage:
      usage ??
      UsageSnapshot(
        plan: plan,
        isPro: isPro,
        dailyTextRemaining: isPro ? 25 : 5,
        dailyTextLimit: isPro ? 25 : 5,
        monthlyTextRemaining: isPro ? 500 : 100,
        monthlyTextLimit: isPro ? 500 : 100,
        dailyMediaRemaining: isPro ? 5 : 1,
        dailyMediaLimit: isPro ? 5 : 1,
        monthlyMediaRemaining: isPro ? 100 : 20,
        monthlyMediaLimit: isPro ? 100 : 20,
        activePrayersCount: 2,
        activePrayersLimit: isPro ? 100 : 10,
        dailyResetAt: DateTime.utc(2026, 11, 28, 0, 0),
        monthlyResetAt: DateTime.utc(2026, 12, 1, 0, 0),
        credits: credits,
      ),
);

void main() {
  Future<void> pumpApp(
    WidgetTester tester, {
    required FakeWorkerApi api,
    required FakeStoreBillingClient store,
    Directory? tempDir,
    ManualTickScheduler? ticks,
    CreditsIntroStore? creditsIntroStore,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          currentUidProvider.overrideWith((ref) => 'uid-credits'),
          workerApiProvider.overrideWith((ref) => api),
          storeBillingClientProvider.overrideWith((ref) => store),
          launchPriceStoreProvider.overrideWith(
            (ref) => InMemoryLaunchPriceStore(),
          ),
          deviceTimezoneProvider.overrideWith((ref) => () async => 'UTC'),
          onboardingStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingStore(completed: true),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
          creditsIntroStoreProvider.overrideWith(
            (ref) => creditsIntroStore ?? InMemoryCreditsIntroStore(seen: true),
          ),
          if (tempDir != null && ticks != null)
            voiceNoteControllerFactoryProvider.overrideWith(
              (ref) => () => VoiceNoteController(
                recorder: FakeVoiceNoteRecorder(),
                recordingDirectory: () async => tempDir,
                fileSize: (_) async => 128,
                scheduler: ticks.call,
                player: _NoopVoiceNotePlayer(),
              ),
            ),
        ],
        child: const CompanionApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('Parsing', () {
    test('parses UsageSnapshot with and without credits', () {
      final withoutCredits = UsageSnapshot.fromJson({
        'plan': 'free',
        'dailyTextRemaining': 4,
        'dailyTextLimit': 5,
      });
      expect(withoutCredits.credits, isNull);
      expect(withoutCredits.dailyTextRemaining, 4);

      final withCredits = UsageSnapshot.fromJson({
        'plan': 'plus',
        'isPro': true,
        'credits': {
          'totalAvailable': 190,
          'planRemaining': 90,
          'planLimit': 140,
          'dailyCapRemaining': 32,
          'dailyCapLimit': 40,
          'bonusRemaining': 100,
          'planResetAt': '2026-12-07T00:00:00Z',
          'dailyCapResetAt': '2026-12-01T00:00:00Z',
        },
      });
      final c = withCredits.credits!;
      expect(c.totalAvailable, 190);
      expect(c.planRemaining, 90);
      expect(c.planLimit, 140);
      expect(c.dailyCapRemaining, 32);
      expect(c.dailyCapLimit, 40);
      expect(c.bonusRemaining, 100);
      expect(c.planResetAt?.toUtc(), DateTime.utc(2026, 12, 7));
      expect(c.dailyCapResetAt?.toUtc(), DateTime.utc(2026, 12, 1));
    });

    test('parses BillingStatus creditsEnabled and creditPacks with safe defaults', () {
      final legacy = BillingStatus.fromJson({
        'sellingEnabled': true,
        'plan': 'free',
        'isPro': false,
        'status': 'none',
      });
      expect(legacy.creditsEnabled, isFalse);
      expect(legacy.creditPacks, isEmpty);

      final enabled = BillingStatus.fromJson({
        'sellingEnabled': true,
        'plan': 'free',
        'isPro': false,
        'status': 'none',
        'creditsEnabled': true,
        'creditPacks': [
          {
            'id': 'small',
            'productId': 'credits_pack_small',
            'freeCredits': 60,
            'plusCredits': 100,
          },
          {
            'id': 'large',
            'productId': 'credits_pack_large',
            'freeCredits': 180,
            'plusCredits': 300,
          },
        ],
      });
      expect(enabled.creditsEnabled, isTrue);
      expect(enabled.creditPacks.length, 2);
      expect(enabled.creditPacks[0].productId, 'credits_pack_small');
      expect(enabled.creditPacks[0].freeCredits, 60);
      expect(enabled.creditPacks[0].plusCredits, 100);
      expect(enabled.creditPacks[1].productId, 'credits_pack_large');
      expect(enabled.creditPacks[1].freeCredits, 180);
      expect(enabled.creditPacks[1].plusCredits, 300);
    });

    test('parses daily, weekly, daily_cap, and monthly limitKinds in HTTP and SSE errors', () async {
      for (final kind in const ['daily', 'weekly', 'daily_cap', 'monthly']) {
        final exc = QuotaExceededException.maybeFromPayload({
          'code': 'credits_exhausted',
          'limitKind': kind,
          'plan': kind == 'daily' ? 'free' : 'plus',
          'offerEligible': kind == 'daily',
          'packsAvailable': true,
          'resetAt': '2026-12-01T00:00:00Z',
        }, isMedia: false)!;
        expect(exc.limitKind, kind);
        expect(exc.code, 'credits_exhausted');
        expect(exc.packsAvailable, isTrue);

        final streamErr = ChatStreamError(
          429,
          code: 'credits_exhausted',
          limitKind: kind,
          plan: kind == 'daily' ? 'free' : 'plus',
          offerEligible: kind == 'daily',
          packsAvailable: true,
          resetAt: DateTime.utc(2026, 12, 1),
        );
        final converted = streamErr.toQuotaExceeded()!;
        expect(converted.limitKind, kind);
        expect(converted.code, 'credits_exhausted');
        expect(converted.packsAvailable, isTrue);
      }

      // Verify SSE _readChatStream parses packsAvailable + daily_cap.
      final dio = WorkerApi.createClient();
      final api = WorkerApi(dio, () async => 'test-token');
      const ssePayload =
          'event: status\ndata: {"stage":"preparing"}\n\n'
          'event: error\ndata: {"status":429,"code":"credits_exhausted","limitKind":"daily_cap","plan":"plus","packsAvailable":true,"resetAt":"2026-12-01T00:00:00Z"}\n\n';
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            const headers = {
              'content-type': ['text/event-stream'],
            };
            handler.resolve(
              Response<ResponseBody>(
                requestOptions: request,
                statusCode: 200,
                headers: Headers.fromMap(headers),
                data: ResponseBody.fromString(ssePayload, 200, headers: headers),
              ),
            );
          },
        ),
      );
      try {
        await api.streamChat(
          'Hi',
          cancelToken: CancelToken(),
          onStage: (_) {},
        );
        fail('Expected ChatStreamError');
      } on ChatStreamError catch (err) {
        final quota = err.toQuotaExceeded()!;
        expect(quota.code, 'credits_exhausted');
        expect(quota.limitKind, 'daily_cap');
        expect(quota.plan, 'plus');
        expect(quota.packsAvailable, isTrue);
      }
    });
  });

  group('Messages', () {
    test('formats credits_exhausted messages and preserves legacy quota messages', () {
      final resetAt = DateTime.now().add(const Duration(days: 10));
      final when = formatResetTime(resetAt);

      final freeDaily = QuotaExceededException(
        code: 'credits_exhausted',
        limitKind: 'daily',
        plan: 'free',
        offerEligible: true,
        packsAvailable: true,
        isMedia: false,
        resetAt: resetAt,
        usage: const UsageSnapshot(
          plan: 'free',
          isPro: false,
          dailyTextRemaining: 0,
          dailyTextLimit: 5,
          monthlyTextRemaining: 0,
          monthlyTextLimit: 100,
          dailyMediaRemaining: 0,
          dailyMediaLimit: 1,
          monthlyMediaRemaining: 0,
          monthlyMediaLimit: 20,
          credits: CreditBalance(
            totalAvailable: 0,
            planRemaining: 0,
            planLimit: 3,
          ),
        ),
      );
      expect(
        quotaLimitMessage(freeDaily),
        "You've used today's 3 free credits. They refill $when.",
      );

      final plusDailyCap = QuotaExceededException(
        code: 'credits_exhausted',
        limitKind: 'daily_cap',
        plan: 'plus',
        offerEligible: false,
        packsAvailable: true,
        isMedia: true,
        resetAt: resetAt,
        usage: const UsageSnapshot(
          plan: 'plus',
          isPro: true,
          dailyTextRemaining: 0,
          dailyTextLimit: 25,
          monthlyTextRemaining: 0,
          monthlyTextLimit: 500,
          dailyMediaRemaining: 0,
          dailyMediaLimit: 5,
          monthlyMediaRemaining: 0,
          monthlyMediaLimit: 100,
          credits: CreditBalance(
            totalAvailable: 100,
            planRemaining: 100,
            planLimit: 140,
            dailyCapRemaining: 0,
            dailyCapLimit: 40,
          ),
        ),
      );
      expect(
        quotaLimitMessage(plusDailyCap),
        "You've reached today's limit of 40 credits. More are available $when.",
      );

      final plusWeekly = QuotaExceededException(
        code: 'credits_exhausted',
        limitKind: 'weekly',
        plan: 'plus',
        offerEligible: false,
        packsAvailable: true,
        isMedia: false,
        resetAt: resetAt,
        usage: const UsageSnapshot(
          plan: 'plus',
          isPro: true,
          dailyTextRemaining: 0,
          dailyTextLimit: 25,
          monthlyTextRemaining: 0,
          monthlyTextLimit: 500,
          dailyMediaRemaining: 0,
          dailyMediaLimit: 5,
          monthlyMediaRemaining: 0,
          monthlyMediaLimit: 100,
          credits: CreditBalance(
            totalAvailable: 0,
            planRemaining: 0,
            planLimit: 140,
            dailyCapRemaining: 40,
            dailyCapLimit: 40,
          ),
        ),
      );
      expect(
        quotaLimitMessage(plusWeekly),
        "You've used this week's 140 credits. They refill $when.",
      );

      final legacy = QuotaExceededException(
        code: 'quota_exceeded',
        limitKind: 'daily',
        plan: 'free',
        offerEligible: true,
        isMedia: false,
        resetAt: resetAt,
      );
      expect(
        quotaLimitMessage(legacy),
        'You reached your daily text limit. Resets $when.',
      );
    });
  });

  group('Profile & Paywall', () {
    testWidgets('Profile shows legacy rows when credits are null', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: false,
          credits: null,
        );
      await pumpApp(tester, api: api, store: FakeStoreBillingClient());
      await openProfile(tester);

      expect(find.textContaining('Text replies remaining:'), findsOneWidget);
      expect(find.textContaining('Voice & photo remaining:'), findsOneWidget);
      expect(find.byKey(const Key('profile-credits-available')), findsNothing);
      expect(find.byKey(const Key('profile-get-more-credits')), findsNothing);
    });

    testWidgets('Profile shows Free credits and Get more credits row', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          credits: CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
            bonusRemaining: 0,
            planResetAt: DateTime.utc(2026, 12, 1, 0, 0),
          ),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);
      await openProfile(tester);

      expect(find.text('Credits: 3 available'), findsOneWidget);
      expect(find.text('3 of 3 today'), findsOneWidget);
      expect(find.textContaining('bought credits'), findsNothing);
      expect(find.byKey(const Key('profile-credits-reset')), findsOneWidget);
      expect(find.byKey(const Key('profile-get-more-credits')), findsOneWidget);
      expect(find.textContaining('Text replies remaining:'), findsNothing);
    });

    testWidgets('Profile shows Plus credits with bonus credits', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'plus',
          isPro: true,
          credits: CreditBalance(
            totalAvailable: 140,
            planRemaining: 40,
            planLimit: 140,
            dailyCapRemaining: 40,
            dailyCapLimit: 40,
            bonusRemaining: 100,
            planResetAt: DateTime.utc(2026, 12, 7, 0, 0),
            dailyCapResetAt: DateTime.utc(2026, 12, 1, 0, 0),
          ),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);
      await openProfile(tester);

      expect(find.text('Credits: 140 available'), findsOneWidget);
      expect(
        find.text('40 of 140 this week · 40 left today · + 100 bought credits'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('profile-get-more-credits')), findsOneWidget);
    });

    testWidgets('Paywall switches bullets when creditsEnabled is true', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        );
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 499,
          priceString: '₹499.00',
          currencyCode: 'INR',
        );

      await pumpApp(tester, api: api, store: store);
      await openProfile(tester);
      await tester.tap(find.byKey(const Key('profile-upgrade')));
      await tester.pumpAndSettle();

      expect(find.text('140 credits every week'), findsOneWidget);
      expect(
        find.text('Up to 40 a day · voice and photos use 2'),
        findsOneWidget,
      );
      expect(find.textContaining('text replies per day'), findsNothing);
    });
  });

  group('CreditPackSheet', () {
    testWidgets('Free sees Plus card first then packs with Free amounts (60/180)', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);
      await openProfile(tester);

      await tester.ensureVisible(
        find.byKey(const Key('profile-get-more-credits')),
      );
      await tester.tap(find.byKey(const Key('profile-get-more-credits')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('credit-pack-sheet')), findsOneWidget);
      expect(find.text('Get more credits'), findsWidgets);
      final plusFinder = find.byKey(const Key('credit-pack-plus-card'));
      final smallFinder = find.byKey(const Key('credit-pack-row-small'));
      expect(plusFinder, findsOneWidget);
      expect(
        find.text('Companion Plus: 140 credits every week'),
        findsOneWidget,
      );
      expect(find.text('60 credits'), findsOneWidget);
      expect(find.text('180 credits'), findsOneWidget);
      expect(find.text('₹149.00'), findsOneWidget);
      expect(find.text('₹399.00'), findsOneWidget);
      expect(
        tester.getTopLeft(plusFinder).dy < tester.getTopLeft(smallFinder).dy,
        isTrue,
      );
    });

    testWidgets('Plus sees packs with Plus amounts (100/300) and no Plus card', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'plus',
          isPro: true,
          credits: const CreditBalance(
            totalAvailable: 140,
            planRemaining: 140,
            planLimit: 140,
            dailyCapRemaining: 40,
            dailyCapLimit: 40,
          ),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);
      await openProfile(tester);

      await tester.ensureVisible(
        find.byKey(const Key('profile-get-more-credits')),
      );
      await tester.tap(find.byKey(const Key('profile-get-more-credits')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('credit-pack-sheet')), findsOneWidget);
      expect(find.byKey(const Key('credit-pack-plus-card')), findsNothing);
      expect(find.text('100 credits'), findsOneWidget);
      expect(find.text('300 credits'), findsOneWidget);
    });

    testWidgets('CreditPackSheet is hidden when creditsEnabled is false or safetySuppressed is true', (tester) async {
      Future<void> pumpSheetWithStatus(BillingStatus status) async {
        final api = FakeWorkerApi()..billingStatusResponse = status;
        final store = FakeStoreBillingClient()
          ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentUidProvider.overrideWith((ref) => 'uid-sheet'),
              workerApiProvider.overrideWith((ref) => api),
              storeBillingClientProvider.overrideWith((ref) => store),
              launchPriceStoreProvider.overrideWith(
                (ref) => InMemoryLaunchPriceStore(),
              ),
              deviceTimezoneProvider.overrideWith((ref) => () async => 'UTC'),
              onboardingStoreProvider.overrideWith(
                (ref) => InMemoryOnboardingStore(completed: true),
              ),
              onboardingPreferencesStoreProvider.overrideWith(
                (ref) => InMemoryOnboardingPreferencesStore(),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: CreditPackSheet(source: 'test')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpSheetWithStatus(_creditStatus(creditsEnabled: false));
      expect(find.byKey(const Key('credit-pack-sheet')), findsNothing);
      expect(find.byKey(const Key('credit-pack-sheet-hidden')), findsOneWidget);

      await pumpSheetWithStatus(
        _creditStatus(creditsEnabled: true, safetySuppressed: true),
      );
      expect(find.byKey(const Key('credit-pack-sheet')), findsNothing);
      expect(find.byKey(const Key('credit-pack-sheet-hidden')), findsOneWidget);
    });
  });

  group('Purchase flow', () {
    SubscriptionController makeController({
      required FakeWorkerApi api,
      required FakeStoreBillingClient store,
    }) => SubscriptionController(
      api: api,
      uid: 'uid-buy',
      storeClient: store,
      launchPriceStore: InMemoryLaunchPriceStore(),
      onboardingStore: InMemoryOnboardingStore(completed: true),
      readTimezone: () async => 'UTC',
    );

    test('success calls syncCredits and updates usage', () async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        )
        ..syncCreditsHandler = () => {
          'usage': {
            'plan': 'free',
            'isPro': false,
            'credits': {
              'totalAvailable': 63,
              'planRemaining': 3,
              'planLimit': 3,
              'bonusRemaining': 60,
            },
          },
        };
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct]
        ..nextPurchaseOutcome = const PurchaseOutcome.completed();
      final sub = makeController(api: api, store: store);
      await sub.initialize();

      final ok = await sub.buyCreditPack(_smallStoreProduct);
      expect(ok, isTrue);
      expect(api.syncCreditsCalls, 1);
      expect(sub.status?.usage?.credits?.totalAvailable, 63);
      expect(sub.status?.usage?.credits?.bonusRemaining, 60);
      expect(sub.message, isNull);
    });

    test('sync failure shows shortly message and retries sync once on next refresh', () async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(creditsEnabled: true)
        ..syncCreditsFailure = StateError('temporary');
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct]
        ..nextPurchaseOutcome = const PurchaseOutcome.completed();
      final sub = makeController(api: api, store: store);
      await sub.initialize();

      final ok = await sub.buyCreditPack(_smallStoreProduct);
      expect(ok, isFalse);
      expect(api.syncCreditsCalls, 1);
      expect(
        sub.message,
        'Purchase received. Your credits will appear shortly.',
      );

      // Next refresh retries sync once and applies updated usage.
      api.syncCreditsFailure = null;
      api.syncCreditsHandler = () => {
        'usage': {
          'plan': 'free',
          'isPro': false,
          'credits': {
            'totalAvailable': 63,
            'planRemaining': 3,
            'planLimit': 3,
            'bonusRemaining': 60,
          },
        },
      };
      await sub.refreshStatus();
      expect(api.syncCreditsCalls, 2);
      expect(sub.status?.usage?.credits?.bonusRemaining, 60);

      // A subsequent refresh does not retry again.
      await sub.refreshStatus();
      expect(api.syncCreditsCalls, 2);
    });

    test('cancelled purchase shows nothing and double tap does not start two purchases', () async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(creditsEnabled: true);
      final completer = Completer<PurchaseOutcome>();
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct]
        ..purchaseHandler = (_) => completer.future;
      final sub = makeController(api: api, store: store);
      await sub.initialize();

      final first = sub.buyCreditPack(_smallStoreProduct);
      final second = await sub.buyCreditPack(_smallStoreProduct);
      expect(second, isFalse);
      expect(store.purchaseCalls, 1);

      completer.complete(const PurchaseOutcome.cancelled());
      expect(await first, isFalse);
      expect(sub.message, isNull);
      expect(api.syncCreditsCalls, 0);
    });
  });

  group('Chat out-of-credits notice', () {
    testWidgets('Free credits_exhausted shows both Upgrade to Companion Plus and Buy credits', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('cc_credits_notice_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final ticks = ManualTickScheduler();
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          offerEligible: true,
        )
        ..chatFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          packsAvailable: true,
          isMedia: false,
          resetAt: DateTime.utc(2026, 12, 1),
        )
        ..voiceFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          packsAvailable: true,
          isMedia: true,
          resetAt: DateTime.utc(2026, 12, 1),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(
        tester,
        api: api,
        store: store,
        tempDir: tempDir,
        ticks: ticks,
      );

      // Text credits exhausted notice.
      await tester.enterText(find.byType(TextField).first, 'Need prayer');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();

      expect(find.textContaining("You've used today's 3 free credits."), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-upgrade')), findsOneWidget);
      expect(find.text('Upgrade to Companion Plus'), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-buy-credits')), findsOneWidget);
      expect(find.text('Buy credits'), findsOneWidget);

      // Voice media credits exhausted notice.
      await tester.tap(find.byTooltip('Record voice note'));
      await tester.pump();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('media-limit-upgrade')), findsOneWidget);
      expect(find.byKey(const Key('media-limit-buy-credits')), findsOneWidget);
    });

    testWidgets('Plus credits_exhausted shows only Buy credits', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'plus',
          isPro: true,
          offerEligible: false,
        )
        ..chatFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily_cap',
          plan: 'plus',
          offerEligible: false,
          packsAvailable: true,
          isMedia: false,
          resetAt: DateTime.utc(2026, 12, 1),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);

      await tester.enterText(find.byType(TextField).first, 'Hello');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining("You've reached today's limit of 40 credits."),
        findsOneWidget,
      );
      expect(find.byKey(const Key('chat-limit-upgrade')), findsNothing);
      expect(find.text('Upgrade to Companion Plus'), findsNothing);
      expect(find.byKey(const Key('chat-limit-buy-credits')), findsOneWidget);
    });

    testWidgets('low-balance hint shows once per session and stays hidden during safety suppression', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          credits: const CreditBalance(
            totalAvailable: 2,
            planRemaining: 2,
            planLimit: 3,
          ),
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: api, store: store);

      expect(find.byKey(const Key('low-balance-credits-hint')), findsOneWidget);
      expect(find.text('2 credits left'), findsOneWidget);

      await tester.tap(find.byKey(const Key('low-balance-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('low-balance-credits-hint')), findsNothing);

      // Navigating away and back does not show the hint again in the same session.
      await openProfile(tester);
      await openHome(tester);
      expect(find.byKey(const Key('low-balance-credits-hint')), findsNothing);

      // Safety suppression never shows the hint.
      final suppressedApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          safetySuppressed: true,
          credits: const CreditBalance(
            totalAvailable: 1,
            planRemaining: 1,
            planLimit: 3,
          ),
        );
      await pumpApp(tester, api: suppressedApi, store: store);
      expect(find.byKey(const Key('low-balance-credits-hint')), findsNothing);
    });
  });

  group('Credits sync fixes', () {
    testWidgets('429 from text and voice updates controller usage right away', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('cc_credits_429_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final ticks = ManualTickScheduler();
      const zeroUsage = UsageSnapshot(
        plan: 'free',
        isPro: false,
        dailyTextRemaining: 0,
        dailyTextLimit: 5,
        monthlyTextRemaining: 0,
        monthlyTextLimit: 100,
        dailyMediaRemaining: 0,
        dailyMediaLimit: 1,
        monthlyMediaRemaining: 0,
        monthlyMediaLimit: 20,
        credits: CreditBalance(
          totalAvailable: 0,
          planRemaining: 0,
          planLimit: 3,
        ),
      );
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          offerEligible: true,
          credits: const CreditBalance(
            totalAvailable: 1,
            planRemaining: 1,
            planLimit: 3,
          ),
        )
        ..chatFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          packsAvailable: true,
          isMedia: false,
          resetAt: DateTime.utc(2026, 12, 1),
          usage: zeroUsage,
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(
        tester,
        api: api,
        store: store,
        tempDir: tempDir,
        ticks: ticks,
      );

      // Text chat 429 clears low-balance hint and updates Profile to 0.
      expect(find.byKey(const Key('low-balance-credits-hint')), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Hello');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('low-balance-credits-hint')), findsNothing);
      await openProfile(tester);
      expect(find.text('Credits: 0 available'), findsOneWidget);
      await openHome(tester);

      // Voice 429 also updates controller usage immediately.
      final voiceApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          offerEligible: true,
          credits: const CreditBalance(
            totalAvailable: 1,
            planRemaining: 1,
            planLimit: 3,
          ),
        )
        ..voiceFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          packsAvailable: true,
          isMedia: true,
          resetAt: DateTime.utc(2026, 12, 1),
          usage: zeroUsage,
        );
      await pumpApp(
        tester,
        api: voiceApi,
        store: store,
        tempDir: tempDir,
        ticks: ticks,
      );
      await tester.tap(find.byTooltip('Record voice note'));
      await tester.pump();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      await openProfile(tester);
      expect(find.text('Credits: 0 available'), findsOneWidget);
    });

    testWidgets('photo 429 updates controller usage right away', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('cc_credits_photo_');
      final photoFile = File('${tempDir.path}/sample.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);
      final prevCompress = FlutterImageCompressPlatform.instance;
      FlutterImageCompressPlatform.instance = _FakeImageCompress();
      const pickerChannel = MethodChannel('plugins.flutter.io/image_picker');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pickerChannel, (call) async {
            return photoFile.path;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pickerChannel, null);
        FlutterImageCompressPlatform.instance = prevCompress;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      const zeroUsage = UsageSnapshot(
        plan: 'free',
        isPro: false,
        dailyTextRemaining: 0,
        dailyTextLimit: 5,
        monthlyTextRemaining: 0,
        monthlyTextLimit: 100,
        dailyMediaRemaining: 0,
        dailyMediaLimit: 1,
        monthlyMediaRemaining: 0,
        monthlyMediaLimit: 20,
        credits: CreditBalance(
          totalAvailable: 0,
          planRemaining: 0,
          planLimit: 3,
        ),
      );
      final photoApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          offerEligible: true,
          credits: const CreditBalance(
            totalAvailable: 1,
            planRemaining: 1,
            planLimit: 3,
          ),
        )
        ..visionFailure = QuotaExceededException(
          code: 'credits_exhausted',
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          packsAvailable: true,
          isMedia: true,
          resetAt: DateTime.utc(2026, 12, 1),
          usage: zeroUsage,
        );
      final store = FakeStoreBillingClient()
        ..creditPacks = const [_smallStoreProduct, _largeStoreProduct];
      await pumpApp(tester, api: photoApi, store: store);

      expect(find.byKey(const Key('low-balance-credits-hint')), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Help me study Psalm 23');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Study a Bible photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose a photo'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('media-limit-card')), findsOneWidget);
      expect(find.byKey(const Key('low-balance-credits-hint')), findsNothing);
      await openProfile(tester);
      expect(find.text('Credits: 0 available'), findsOneWidget);
    });

    test('resume during in-flight refresh does not start a second billingStatus call or consume cooldown', () async {
      final completer = Completer<BillingStatus>();
      final api = _DelayedBillingWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        )
        ..pendingBillingStatus = completer;
      // Use matching timezone so initialize() only runs one refreshStatus().
      api.billingStatusResponse = BillingStatus(
        sellingEnabled: true,
        pricePhase: 'launch',
        launchPrices: const {'INR': 499, 'USD': 15},
        plan: 'free',
        isPro: false,
        status: 'none',
        timezone: 'UTC',
        creditsEnabled: true,
        usage: api.billingStatusResponse.usage,
      );
      final sub = SubscriptionController(
        api: api,
        uid: 'uid-inflight',
        storeClient: FakeStoreBillingClient(),
        launchPriceStore: InMemoryLaunchPriceStore(),
        onboardingStore: InMemoryOnboardingStore(completed: true),
        readTimezone: () async => 'UTC',
      );

      final initFuture = sub.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(sub.loadingStatus, isTrue);
      expect(api.billingStatusCalls, 1);

      // Resume while refreshStatus() is in flight: must be ignored and not set _lastResumeRefresh.
      sub.handleAppResumed();
      await Future<void>.delayed(Duration.zero);
      expect(api.billingStatusCalls, 1);

      completer.complete(api.billingStatusResponse);
      await initFuture;
      expect(sub.loadingStatus, isFalse);

      // Now that the in-flight refresh finished, a resume triggers one refresh immediately.
      sub.handleAppResumed();
      await Future<void>.delayed(Duration.zero);
      expect(api.billingStatusCalls, 2);
      sub.dispose();
    });

    testWidgets('app resume triggers one refresh and throttles a second resume within 60s', (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        );
      await pumpApp(tester, api: api, store: FakeStoreBillingClient());
      final initialCalls = api.billingStatusCalls;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.billingStatusCalls, initialCalls + 1);
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.billingStatusCalls, initialCalls + 1);
    });

    test('reset timer fires refreshStatus 5s after earliest reset within 24h', () {
      fakeAsync((async) {
        final start = DateTime.utc(2026, 11, 30, 12, 0, 0);
        final clock = async.getClock(start);
        final api = FakeWorkerApi()
          ..billingStatusResponse = BillingStatus(
            sellingEnabled: true,
            pricePhase: 'launch',
            launchPrices: const {'INR': 499, 'USD': 15},
            plan: 'plus',
            isPro: true,
            status: 'active',
            timezone: 'UTC',
            creditsEnabled: true,
            usage: UsageSnapshot(
              plan: 'plus',
              isPro: true,
              dailyTextRemaining: 25,
              dailyTextLimit: 25,
              monthlyTextRemaining: 500,
              monthlyTextLimit: 500,
              dailyMediaRemaining: 5,
              dailyMediaLimit: 5,
              monthlyMediaRemaining: 100,
              monthlyMediaLimit: 100,
              credits: CreditBalance(
                totalAvailable: 40,
                planRemaining: 140,
                planLimit: 140,
                dailyCapRemaining: 0,
                dailyCapLimit: 40,
                planResetAt: start.add(const Duration(minutes: 20)),
                dailyCapResetAt: start.add(const Duration(minutes: 5)),
              ),
            ),
          );
        final sub = SubscriptionController(
          api: api,
          uid: 'uid-timer',
          storeClient: FakeStoreBillingClient(),
          launchPriceStore: InMemoryLaunchPriceStore(),
          onboardingStore: InMemoryOnboardingStore(completed: true),
          readTimezone: () async => 'UTC',
          now: clock.now,
        );

        sub.initialize();
        async.flushMicrotasks();
        expect(api.billingStatusCalls, 1);

        // Update server response so the scheduled refresh gets post-reset credits.
        api.billingStatusResponse = BillingStatus(
          sellingEnabled: true,
          pricePhase: 'launch',
          launchPrices: const {'INR': 499, 'USD': 15},
          plan: 'plus',
          isPro: true,
          status: 'active',
          timezone: 'UTC',
          creditsEnabled: true,
          usage: UsageSnapshot(
            plan: 'plus',
            isPro: true,
            dailyTextRemaining: 25,
            dailyTextLimit: 25,
            monthlyTextRemaining: 500,
            monthlyTextLimit: 500,
            dailyMediaRemaining: 5,
            dailyMediaLimit: 5,
            monthlyMediaRemaining: 100,
            monthlyMediaLimit: 100,
            credits: CreditBalance(
              totalAvailable: 40,
              planRemaining: 100,
              planLimit: 140,
              dailyCapRemaining: 40,
              dailyCapLimit: 40,
              planResetAt: start.add(const Duration(days: 5)),
              dailyCapResetAt: start.add(const Duration(days: 1, hours: 1)),
            ),
          ),
        );

        // 5m + 4s: has not fired yet.
        async.elapse(const Duration(minutes: 5, seconds: 4));
        expect(api.billingStatusCalls, 1);

        // 5m + 5s: fires refreshStatus once.
        async.elapse(const Duration(seconds: 1));
        expect(api.billingStatusCalls, 2);
        expect(sub.status?.usage?.credits?.dailyCapRemaining, 40);

        // Resume throttling respects 60s window with fake clock too.
        sub.handleAppResumed();
        async.flushMicrotasks();
        expect(api.billingStatusCalls, 3);
        async.elapse(const Duration(seconds: 30));
        sub.handleAppResumed();
        async.flushMicrotasks();
        expect(api.billingStatusCalls, 3);
        async.elapse(const Duration(seconds: 31));
        sub.handleAppResumed();
        async.flushMicrotasks();
        expect(api.billingStatusCalls, 4);

        // Replacing timer and cancelling on dispose prevents late refreshes.
        sub.updateUsageSnapshot(
          UsageSnapshot(
            plan: 'free',
            isPro: false,
            dailyTextRemaining: 0,
            dailyTextLimit: 5,
            monthlyTextRemaining: 0,
            monthlyTextLimit: 100,
            dailyMediaRemaining: 0,
            dailyMediaLimit: 1,
            monthlyMediaRemaining: 0,
            monthlyMediaLimit: 20,
            credits: CreditBalance(
              totalAvailable: 0,
              planRemaining: 0,
              planLimit: 3,
              planResetAt: clock.now().add(const Duration(minutes: 2)),
            ),
          ),
        );
        sub.dispose();
        async.elapse(const Duration(minutes: 3));
        expect(api.billingStatusCalls, 4);
      });
    });

    testWidgets('intro card shows once for Free and Plus, hides after dismiss, during safety suppression, crisis, and when credits are null', (tester) async {
      // 1. Free user sees Free copy once and dismiss persists.
      final freeStore = InMemoryCreditsIntroStore(seen: false);
      final freeApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'free',
          isPro: false,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        );
      await pumpApp(
        tester,
        api: freeApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: freeStore,
      );
      expect(find.byKey(const Key('credits-intro-card')), findsOneWidget);
      expect(
        find.text(
          'You get 3 free credits every day. A message uses 1, a voice note or photo uses 2.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('credits-intro-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('credits-intro-card')), findsNothing);
      expect(await freeStore.seen(), isTrue);

      // Re-pumping with the same seen store keeps the card hidden.
      await pumpApp(
        tester,
        api: freeApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: freeStore,
      );
      expect(find.byKey(const Key('credits-intro-card')), findsNothing);

      // 2. Plus user sees Plus copy (and uses real numbers from usage.credits).
      final plusStore = InMemoryCreditsIntroStore(seen: false);
      final plusApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'plus',
          isPro: true,
          credits: const CreditBalance(
            totalAvailable: 140,
            planRemaining: 140,
            planLimit: 140,
            dailyCapRemaining: 40,
            dailyCapLimit: 40,
          ),
        );
      await pumpApp(
        tester,
        api: plusApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: plusStore,
      );
      expect(find.byKey(const Key('credits-intro-card')), findsOneWidget);
      expect(
        find.text(
          'Companion Plus gives you 140 credits every week (up to 40 a day). A message uses 1, a voice note or photo uses 2.',
        ),
        findsOneWidget,
      );

      // 2b. Uses real numbers from usage.credits when present.
      final customUsage = UsageSnapshot.fromJson({
        'plan': 'plus',
        'isPro': true,
        'credits': {
          'totalAvailable': 200,
          'planRemaining': 200,
          'planLimit': 200,
          'dailyCapRemaining': 50,
          'dailyCapLimit': 50,
          'costText': 2,
          'costMedia': 3,
        },
      });
      final customApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          plan: 'plus',
          isPro: true,
          usage: customUsage,
        );
      await pumpApp(
        tester,
        api: customApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: InMemoryCreditsIntroStore(seen: false),
      );
      expect(
        find.text(
          'Companion Plus gives you 200 credits every week (up to 50 a day). A message uses 2, a voice note or photo uses 3.',
        ),
        findsOneWidget,
      );

      // 3. Hidden when safetySuppressed is true.
      final suppressedApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: true,
          safetySuppressed: true,
          credits: const CreditBalance(
            totalAvailable: 3,
            planRemaining: 3,
            planLimit: 3,
          ),
        );
      await pumpApp(
        tester,
        api: suppressedApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: InMemoryCreditsIntroStore(seen: false),
      );
      expect(find.byKey(const Key('credits-intro-card')), findsNothing);

      // 4. Hidden when credits are null.
      final nullCreditsApi = FakeWorkerApi()
        ..billingStatusResponse = _creditStatus(
          creditsEnabled: false,
          credits: null,
        );
      await pumpApp(
        tester,
        api: nullCreditsApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: InMemoryCreditsIntroStore(seen: false),
      );
      expect(find.byKey(const Key('credits-intro-card')), findsNothing);

      // 5. Hidden while a crisis reply is on screen.
      await pumpApp(
        tester,
        api: freeApi,
        store: FakeStoreBillingClient(),
        creditsIntroStore: InMemoryCreditsIntroStore(seen: false),
      );
      expect(find.byKey(const Key('credits-intro-card')), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'crisis');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('credits-intro-card')), findsNothing);
    });
  });
}
